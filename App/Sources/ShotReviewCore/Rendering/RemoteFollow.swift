import Foundation
import os

// MARK: - Recent log lines

/// The last `capacity` distinct lines, to drop repeats of the log tail (which overlaps from poll to poll)
/// without remembering every line of a long render.
struct RecentLineWindow {
    let capacity: Int
    private var order: [String] = []
    private var members: Set<String> = []

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    var count: Int { order.count }

    /// False when `line` is among the recent lines; otherwise remembers it (forgetting the oldest).
    mutating func insert(_ line: String) -> Bool {
        guard members.insert(line).inserted else { return false }
        order.append(line)
        if order.count > capacity {
            members.remove(order.removeFirst())
        }
        return true
    }
}

// MARK: - Following a remote job

final class RemoteFollow {
    /// `reconnectShare`: the Manager answered but the share wasn't usable; retried soon (the share usually is
    /// back within seconds), not with the growing back-off.
    private enum Step { case finished, wait, reconnect, reconnectShare }
    static let reconnectingStage = "Reconnecting…"
    private enum Pass { case done, pending, unreachable }

    private let executor: FlamencoRenderExecutor
    private let client: any FlamencoAPI
    private let control: RemoteRunControl
    private let request: RenderExecutionRequest
    private let remoteId: String
    private let attempt: Int
    private let localDir: URL
    /// Where the share is mounted: the configured path, or another mount of the same server share
    /// (`/Volumes/Renders-1` after a remount). Looked up again after every remount.
    private var shareRoot: URL
    private var remoteFolder: URL {
        shareRoot
            .appendingPathComponent("shotreview", isDirectory: true)
            .appendingPathComponent(FlamencoRenderExecutor.folderName(request: request, attempt: attempt), isDirectory: true)
    }
    private let log: JobLogFile
    private let onOutputLine: @Sendable (String) -> Void
    private let work = ShareWork()

    private var announced: Set<String>
    /// The file names of the frames this job renders; nothing else in the folder is copied.
    private let expectedNames: Set<String>
    /// The job's frames folder was seen in a listing.
    private var folderSeen = false
    /// Listed names whose copy failed ("No such file" or another read error): left alone until then. macOS's
    /// SMB client renews a "no such file" answer each time the name is asked for, so it isn't asked every poll.
    private var notReadyUntil: [String: ContinuousClock.Instant] = [:]
    private var loggedNotReady: Set<String> = []
    /// A kernel watch on the job folder (asks the SMB client for change notifications); started once the
    /// folder has shown up in a listing, closed when the follow ends.
    private let folderWatch = FolderWatchBox()
    private var removedStaleCopies = false
    private var lastSizes: [String: Int64] = [:]
    static let maxSeenLogLines = 400
    private var seenLogLines = RecentLineWindow(capacity: RemoteFollow.maxSeenLogLines)
    private var recentLogLines: [String] = []
    private var scriptError: String?
    private var stage: String??
    /// After `completed`, frames the listing hasn't shown yet (it can be a minute stale) are waited for during
    /// `executor.missingFramesGrace` of usable time: only the time between passes in which the Manager answered
    /// and the share was mounted and listed counts. Time spent "Reconnecting…" (the Mac asleep or on another
    /// network, the share away) never uses it up, so a lost network never fails a job.
    private var usableTimeAfterCompleted: Duration = .zero
    /// The previous usable pass after `completed`; nil after a pass that was "Reconnecting…".
    private var lastUsablePass: ContinuousClock.Instant?
    /// The previous pass after `completed`, usable or not (a usable pass after a "Reconnecting…" one is credited
    /// at most one poll interval, so strictly alternating passes still use up the grace).
    private var lastPassAt: ContinuousClock.Instant?
    private var completedSeen = false
    private var loggedTruncated: Set<String> = []
    private var lastPassStart: ContinuousClock.Instant?
    /// The remote job is finished or cancelled and the PC has been tidied.
    private(set) var settled = false

    init(
        executor: FlamencoRenderExecutor, client: any FlamencoAPI, control: RemoteRunControl,
        request: RenderExecutionRequest, remoteId: String, attempt: Int, localDir: URL,
        announced: Set<String>, log: JobLogFile, onOutputLine: @escaping @Sendable (String) -> Void
    ) {
        self.executor = executor
        self.client = client
        self.control = control
        self.request = request
        self.remoteId = remoteId
        self.attempt = attempt
        self.localDir = localDir
        self.shareRoot = Self.shareRoot(executor: executor, settings: request.settings.renderPC)
        self.announced = announced
        self.expectedNames = Set(FlamencoRenderExecutor.shotFrames(request.config).map(FlamencoRenderExecutor.frameFileName))
        self.log = log
        self.onOutputLine = onOutputLine
    }

    private static func shareRoot(executor: FlamencoRenderExecutor, settings: RenderPCSettings) -> URL {
        let path = executor.checker.mounter.mountPoint(sharePath: settings.sharePath, shareURL: settings.shareURL)
        return URL(fileURLWithPath: path ?? settings.sharePath, isDirectory: true)
    }

    func run() async throws {
        executor.event("Following render PC job \(remoteId) (attempt \(attempt)), frames folder \(remoteFolder.path)")
        defer { folderWatch.close() }
        var backoff = executor.reconnectDelay
        while true {
            // Passes at most every half poll interval, however often the folder watch nudges (the PC is shared).
            if let lastPassStart {
                let gap = executor.pollInterval / 2
                let since = lastPassStart.duration(to: .now)
                if since < gap { await control.nap(gap - since, nudgeable: false) }
            }
            switch control.stop {
            case .detach: throw CancellationError()
            case .terminate:
                await stopRemote()
                throw CancellationError()
            case nil: break
            }
            // The frames folder lives on the film's drive: while it can't be made, wait (never a failure).
            guard ensureLocalDir() else {
                // Not usable time: a drive away for long must not use up the grace after "completed".
                lastUsablePass = nil
                lastPassAt = nil
                setStage(RenderQueue.waitingForDriveStage)
                await control.nap(backoff)
                backoff = min(backoff * 2, executor.maxReconnectDelay)
                continue
            }
            if stage == .some(RenderQueue.waitingForDriveStage) { setStage(nil) }
            if !removedStaleCopies {
                removedStaleCopies = true
                removeStaleCopies()
            }
            control.clearNudge()
            lastPassStart = .now
            switch try await pollOnce() {
            case .finished:
                return
            case .wait:
                backoff = executor.reconnectDelay
                await control.nap(executor.pollInterval)
            case .reconnect:
                setStage(Self.reconnectingStage)
                await control.nap(backoff)
                backoff = min(backoff * 2, executor.maxReconnectDelay)
            case .reconnectShare:
                setStage(Self.reconnectingStage)
                let cap = executor.pollInterval * 2
                await control.nap(min(backoff, cap))
                backoff = min(backoff * 2, cap)
            }
        }
    }

    private func pollOnce() async throws -> Step {
        let client = self.client
        let remoteId = self.remoteId
        let status: String
        switch await RenderPCAsync.race(timeout: executor.listTimeout, { try await client.job(id: remoteId) }) {
        case .value(let job): status = job.status
        case .failure(FlamencoError.notFound):
            if control.stop == .detach { throw CancellationError() }
            try await endRemotely()
            // Gone with every frame here: it finished and was tidied before a quit (or by another Mac).
            if missingFrameCount() == 0 { return .finished }
            throw RenderQueueError.remoteCancelled
        case .failure, .timedOut:
            lastUsablePass = nil
            if completedSeen { lastPassAt = .now }
            return .reconnect
        }
        // A quit never sends anything, whatever the job is doing.
        if control.stop == .detach { throw CancellationError() }

        switch status {
        case "canceled", "cancel-requested":
            try await endRemotely()
            throw RenderQueueError.remoteCancelled
        case "failed":
            if case .value(let tasks) = await fetchTasks() { await readLogs(of: tasks) }
            try await endRemotely()
            throw RenderQueueError.blenderExited(code: 1, detail: failureDetail())
        case "completed":
            let pass = await copyPass(taskDone: true)
            // A quit or a stop during the last copies: never tidy or fail here, the run loop handles it.
            if control.stop == .detach { throw CancellationError() }
            if control.stop != nil { return .wait }
            let missing = missingFrameCount()
            if !completedSeen {
                completedSeen = true
                executor.event(missing == 0
                    ? "Job completed on the render PC; every frame is on this Mac."
                    : "Job completed on the render PC; \(missing) frames still to copy, waiting up to \(executor.missingFramesGrace) of usable time.")
            }
            if missing == 0 {
                if usableTimeAfterCompleted > .zero || lastPassAt != nil {
                    executor.event("Every frame arrived after \(usableTimeAfterCompleted) of usable time.")
                }
                await tidy()
                return .finished
            }
            let now = ContinuousClock.now
            if pass == .unreachable {
                lastUsablePass = nil
                lastPassAt = now
                return .reconnectShare
            }
            // A usable pass: a listing that stays stale or a name that won't open ends here once the grace
            // of usable time has passed.
            if let lastUsablePass {
                usableTimeAfterCompleted += lastUsablePass.duration(to: now)
            } else if let lastPassAt {
                usableTimeAfterCompleted += min(lastPassAt.duration(to: now), executor.pollInterval)
            }
            lastUsablePass = now
            lastPassAt = now
            if usableTimeAfterCompleted >= executor.missingFramesGrace {
                executor.event("Gave up after \(usableTimeAfterCompleted) of usable time: \(missing) frames missing.")
                try await failForMissingFrames()
            }
            setStage("Copying frames")
            return .wait
        default:
            guard case .value(let tasks) = await fetchTasks() else { return .reconnect }
            let render = tasks.first { $0.name == "render" } ?? (tasks.count == 1 ? tasks.first : nil)
            var taskStage: String??
            if tasks.contains(where: { $0.status == "active" }) {
                taskStage = .some(nil)
            } else if render?.status == "queued" {
                taskStage = .some(await anotherJobIsAhead() ? Self.waitingInLineStage : Self.startingStage)
            }
            await readLogs(of: tasks)
            let tasksDone = !tasks.isEmpty && tasks.allSatisfy { $0.status == "completed" }
            // A missing folder while the job isn't marked completed yet: wait for the job's verdict.
            // The stage changes only once the share's answer is known: "Reconnecting…" stays until a usable pass.
            if await copyPass(taskDone: tasksDone) == .unreachable { return .reconnectShare }
            if let taskStage {
                setStage(taskStage)
            } else if stage == .some(Self.reconnectingStage) {
                setStage(nil)
            }
            return .wait
        }
    }

    private func missingFrameCount() -> Int {
        let present = FlamencoRenderExecutor.localFrames(in: localDir)
        return FlamencoRenderExecutor.shotFrames(request.config).filter { !present.contains($0) }.count
    }

    /// Keeps the PC's frames (they are the only copy of what did render), says where they are, and fails the job.
    private func failForMissingFrames() async throws -> Never {
        let missing = missingFrameCount()
        log.append(folderSeen
            ? "[shotreview] \(missing) frames never arrived; the frames folder on the render PC is kept."
            : "[shotreview] The render PC finished without writing any frames.")
        let folder = FlamencoRenderExecutor.folderName(request: request, attempt: attempt)
        log.append("[shotreview] Frames on the render PC: \(FlamencoRenderExecutor.rendersRoot(request.settings.renderPC))/shotreview/\(folder)")
        await tidy(removeFrames: false)
        throw RenderQueueError.remoteFramesMissing(missing)
    }

    static let waitingInLineStage = "Waiting in line on the render PC"
    static let startingStage = "Starting on the render PC"

    /// While our task waits: is the PC busy with another job (rendering or queued)? The worker takes a
    /// few seconds to pick up a job on an idle PC, which is "Starting", not "Waiting in line". Unknown is "Starting".
    private func anotherJobIsAhead() async -> Bool {
        let client = self.client
        let remoteId = self.remoteId
        guard case .value(let jobs) = await RenderPCAsync.race(timeout: executor.listTimeout, { try await client.jobs() })
        else { return false }
        return jobs.contains { job in
            job.id != remoteId && (job.status == "active" || job.status == "queued")
                // Shot Review's own cleanup jobs are quick and not "a render ahead of ours".
                && !(job.type == FlamencoRenderExecutor.cleanupJobType
                    && job.metadata?["submitter"] == FlamencoRenderExecutor.submitter)
        }
    }

    /// Half-copied frames (`*.part`) left in this job's frames folder by a quit in the middle of a copy.
    private func removeStaleCopies() {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: localDir.path) else { return }
        for name in names where name.hasSuffix(".part") {
            try? fm.removeItem(at: localDir.appendingPathComponent(name))
        }
    }

    private func ensureLocalDir() -> Bool {
        (try? FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)) != nil
    }

    // MARK: Ends

    /// The user stopped the job: cancel it on the PC, keep what's already rendered, tidy.
    func stopRemote() async {
        let client = self.client
        let remoteId = self.remoteId
        let outcome = await RenderPCAsync.race(timeout: executor.listTimeout) {
            try await client.setStatus(jobId: remoteId, status: "cancel-requested", reason: FlamencoRenderExecutor.stopReason)
        }
        switch outcome {
        case .value:
            try? await endRemotely()
        case .timedOut, .failure(FlamencoError.unreachable):
            // Offline: don't wait (the user may be moving this render to the Mac). The stop is saved and
            // sent the next time the PC answers.
            settled = true
            executor.pendingCancels.add(PendingCancel(
                jobId: remoteId,
                shotreviewJob: FlamencoRenderExecutor.jobUUID(request),
                attempt: attempt,
                rendersRoot: FlamencoRenderExecutor.rendersRoot(request.settings.renderPC)
            ))
            log.append("[shotreview] Couldn't reach the render PC to cancel job \(remoteId); it will be cancelled when the PC is back.")
        case .failure(let error):
            log.append("[shotreview] Couldn't cancel render PC job \(remoteId): \(error.localizedDescription)")
            try? await endRemotely()
        }
    }

    /// The remote job is over: copy what's ready, then tidy. A quit during the copy touches nothing more.
    private func endRemotely() async throws {
        _ = await copyPass(taskDone: false, interruptible: false)
        if control.stop == .detach { throw CancellationError() }
        await tidy()
    }

    /// Deletes the job (and its checkout), asks the PC to delete the frames folder (unless
    /// `removeFrames` is false), and removes our finished cleanup jobs from earlier. Errors are logged, never thrown.
    private func tidy(removeFrames: Bool = true) async {
        settled = true
        let client = self.client
        let timeout = executor.listTimeout
        if case .value(let jobs) = await RenderPCAsync.race(timeout: timeout, { try await client.jobs() }) {
            for job in jobs where FlamencoRenderExecutor.isFinishedCleanupOfOurs(job) {
                _ = await RenderPCAsync.race(timeout: timeout) { try await client.deleteJob(id: job.id) }
            }
        }
        let remoteId = self.remoteId
        // Nothing may be left on the shared PC for good: what got no answer is saved and sent later.
        var unanswered = false
        let delete = await RenderPCAsync.race(timeout: timeout) { try await client.deleteJob(id: remoteId) }
        if case .value = delete {} else {
            log.append("[shotreview] Couldn't delete render PC job \(remoteId): \(delete)")
            unanswered = FlamencoRenderExecutor.isUnreachable(delete)
        }

        let folder = FlamencoRenderExecutor.folderName(request: request, attempt: attempt)
        let rendersRoot = FlamencoRenderExecutor.rendersRoot(request.settings.renderPC)
        if removeFrames, let cleanup = FlamencoRenderExecutor.cleanupSubmission(
            folder: folder,
            rendersRoot: rendersRoot,
            metadata: FlamencoRenderExecutor.metadata(request, attempt: attempt)
        ) {
            let submit = await RenderPCAsync.race(timeout: timeout) { try await client.submit(cleanup) }
            if case .value = submit {} else {
                log.append("[shotreview] Couldn't clean up \(folder) on the render PC: \(submit)")
                unanswered = unanswered || FlamencoRenderExecutor.isUnreachable(submit)
            }
        }
        if removeFrames, !RenderPCSettings.isValidRendersRoot(rendersRoot) {
            log.append("[shotreview] The renders folder setting isn't a plain drive path, so \(folder) wasn't removed from the render PC.")
        }
        if unanswered {
            executor.pendingCancels.add(PendingCancel(
                jobId: remoteId, shotreviewJob: FlamencoRenderExecutor.jobUUID(request), attempt: attempt,
                rendersRoot: rendersRoot, cleanFolder: removeFrames
            ))
            log.append("[shotreview] The render PC didn't answer; job \(remoteId) will be tidied when it is back.")
        }
    }

    // MARK: Tasks and logs

    private func fetchTasks() async -> RenderPCAsync.Outcome<[FlamencoTask]> {
        let client = self.client
        let remoteId = self.remoteId
        return await RenderPCAsync.race(timeout: executor.listTimeout) { try await client.tasks(jobId: remoteId) }
    }

    private func readLogs(of tasks: [FlamencoTask]) async {
        let client = self.client
        for task in tasks where task.status != "queued" {
            let taskId = task.id
            if case .value(let text) = await RenderPCAsync.race(timeout: executor.listTimeout, {
                try await client.logTail(taskId: taskId)
            }) {
                ingestLog(text)
            }
        }
    }

    /// Writes new log-tail lines (without the `pid=N > ` prefix) to the job log, marked `[render-pc] `, and
    /// forwards them, except the PC's own `Saved:` lines: progress counts only frames that reached this Mac.
    private func ingestLog(_ text: String) {
        var lines = text.split(whereSeparator: \.isNewline).map(String.init)
        // The tail is cut at 2048 bytes, so its first line is usually a fragment.
        if text.utf8.count >= 2048, !lines.isEmpty { lines.removeFirst() }
        for raw in lines {
            let line = Self.stripPID(raw).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, seenLogLines.insert(line) else { continue }
            log.append(Self.pcLogPrefix + line)
            if line.contains("Saved:") { continue }
            recentLogLines.append(line)
            if recentLogLines.count > 25 { recentLogLines.removeFirst() }
            if let range = line.range(of: "[shotreview] error:") {
                scriptError = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            }
            onOutputLine(line)
        }
    }

    static let pcLogPrefix = "[render-pc] "

    private static func stripPID(_ line: String) -> String {
        guard line.hasPrefix("pid="), let marker = line.range(of: " > ") else { return line }
        let pid = line[line.index(line.startIndex, offsetBy: 4)..<marker.lowerBound]
        return pid.allSatisfy(\.isNumber) ? String(line[marker.upperBound...]) : line
    }

    private func failureDetail() -> String {
        scriptError ?? recentLogLines.suffix(6).joined(separator: " | ")
    }

    // MARK: Frames

    /// Copies frames that are ready: names in this pass's listing that are non-empty and the same size as at
    /// the previous look (any non-empty one once the work is done). A frame name is never opened unless this
    /// pass's listing shows it. One copy runs at a time; a slow one is picked up later. A copy that isn't a whole
    /// PNG is dropped and tried next pass; a listed name that can't be opened or read is left alone for
    /// `executor.failedNameBackoff`. An `interruptible` pass stops at a stop request.
    private func copyPass(taskDone: Bool, interruptible: Bool = true) async -> Pass {
        announce(work.takeFinished())
        guard work.beginListing() else { return .unreachable }
        let share = executor.share
        let work = self.work
        let folder = remoteFolder
        let root = shareRoot
        let listing = await RenderPCAsync.blocking(timeout: executor.listTimeout) {
            defer { work.endListing() }
            return try share.listPNGs(in: folder, shareRoot: root)
        }
        let files: [String: Int64]
        switch listing {
        case .value(let value?):
            files = value
            if !folderSeen { executor.event("The frames folder is listed: \(folder.path)") }
            folderSeen = true
            folderWatch.start(share: share, folder: folder, control: control, event: executor.event)
        case .value(nil):
            // No folder in the (parent's) listing yet: nothing to copy this pass.
            // (`listPNGs` throws `ShareMissing` when the share itself isn't mounted.)
            files = [:]
        case .failure(let error):
            if error is FileShareAccess.ShareMissing { await remount() }
            return .unreachable
        case .timedOut:
            return .unreachable
        }

        let previous = lastSizes
        lastSizes = files
        let now = ContinuousClock.now
        let ready = files
            .filter { name, size in
                size > 0 && !announced.contains(name) && expectedNames.contains(name)
                    && (taskDone || previous[name] == size)
                    && notReadyUntil[name].map { $0 <= now } ?? true
            }
            .keys.sorted()

        for name in ready where !announced.contains(name) {
            if let stop = control.stop, interruptible || stop == .detach { return .pending }
            guard work.beginCopy(name) else { return .pending }
            let source = folder.appendingPathComponent(name)
            let destination = localDir.appendingPathComponent(name)
            let part = localDir.appendingPathComponent("\(name).\(UUID().uuidString).part")
            let outcome = await RenderPCAsync.blocking(timeout: executor.listTimeout * 12) {
                do {
                    try share.copy(source, to: part)
                    guard PNGCheck.isComplete(part) else { throw PNGCheck.Truncated() }
                    if rename(part.path, destination.path) != 0 { throw CocoaError(.fileWriteUnknown) }
                    work.endCopy(name, copied: true)
                } catch {
                    try? FileManager.default.removeItem(at: part)
                    work.endCopy(name, copied: false)
                    throw error
                }
            }
            announce(work.takeFinished())
            switch outcome {
            case .value:
                notReadyUntil[name] = nil
            case .timedOut:
                return .pending
            case .failure(let error) where error is PNGCheck.Truncated:
                // Re-copying a bad frame every pass is wasted traffic: a short pause first.
                notReadyUntil[name] = .now + executor.truncatedNameBackoff
                if loggedTruncated.insert(name).inserted {
                    log.append("[shotreview] \(name) wasn't complete on the share yet; trying again.")
                    executor.event("\(name) copied incomplete; trying again in \(executor.truncatedNameBackoff).")
                }
            case .failure:
                // Listed but not readable yet ("No such file" from a cached answer, or a read error): not
                // "Reconnecting". Asking again every poll would keep a cached "no such file" alive.
                notReadyUntil[name] = .now + executor.failedNameBackoff
                if loggedNotReady.insert(name).inserted {
                    log.append("[shotreview] \(name) is listed on the share but couldn't be read yet; trying again later.")
                    executor.event("\(name) is listed but couldn't be read; trying again in \(executor.failedNameBackoff).")
                }
            }
        }
        return work.copyInFlight ? .pending : .done
    }

    private func announce(_ names: [String]) {
        for name in names where announced.insert(name).inserted {
            let line = "Saved: '\(localDir.appendingPathComponent(name).path)'"
            log.append(line)
            onOutputLine(line)
        }
    }

    private func remount() async {
        let mounter = executor.checker.mounter
        let settings = request.settings.renderPC
        _ = await RenderPCAsync.race(timeout: executor.listTimeout) {
            await mounter.ensureMounted(sharePath: settings.sharePath, shareURL: settings.shareURL)
        }
        // The share may have come back somewhere else (`/Volumes/Renders-1`).
        let root = Self.shareRoot(executor: executor, settings: settings)
        if root != shareRoot {
            log.append("[shotreview] The Renders share is mounted at \(root.path) now.")
            shareRoot = root
            folderWatch.close(reopenable: true)
        }
    }

    private func setStage(_ text: String?) {
        guard stage != .some(text) else { return }
        stage = .some(text)
        executor.event("Stage: \(text ?? "none")")
        request.onStage?(text)
    }
}

// MARK: - Folder watch

/// The job folder's kernel watch. It is opened off the follow loop (opening a folder on SMB can hang) and
/// closed when the follow ends, also when the open finishes only after that.
final class FolderWatchBox: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var started = false
    private var closed = false
    private var watch: (any ShareWatch)?
    private var event: (@Sendable (String) -> Void)?

    /// Opens the watch once (after `close(reopenable: true)`, once more). Each change nudges the follow loop.
    func start(
        share: any RenderPCShareAccess, folder: URL, control: RemoteRunControl, event: @escaping @Sendable (String) -> Void
    ) {
        let go: Bool = lock.withLock {
            guard !started, !closed else { return false }
            started = true
            return true
        }
        guard go else { return }
        DispatchQueue.global(qos: .utility).async {
            let opened = share.watch(folder: folder) { control.nudge() }
            let keep: Bool = self.lock.withLock {
                guard !self.closed, self.watch == nil else { return false }
                self.watch = opened
                self.event = event
                return true
            }
            if !keep { opened?.cancel() }
            if keep, opened != nil { event("Watching the frames folder for changes: \(folder.path)") }
        }
    }

    func close(reopenable: Bool = false) {
        let (old, event): ((any ShareWatch)?, (@Sendable (String) -> Void)?) = lock.withLock {
            defer { watch = nil }
            if reopenable { started = false } else { closed = true }
            return (watch, self.event)
        }
        if let old {
            old.cancel()
            event?("Stopped watching the frames folder.")
        }
    }
}
