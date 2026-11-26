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
    private enum Step { case finished, wait, reconnect }
    /// `folderMissing`: the share is there but the job's frames folder isn't (after the work is done).
    private enum Pass { case done, pending, unreachable, folderMissing }

    private let executor: FlamencoRenderExecutor
    private let client: any FlamencoAPI
    private let control: RemoteRunControl
    private let request: RenderExecutionRequest
    private let remoteId: String
    private let attempt: Int
    private let localDir: URL
    private let remoteFolder: URL
    private let shareRoot: URL
    private let log: JobLogFile
    private let onOutputLine: @Sendable (String) -> Void
    private let work = ShareWork()

    private var announced: Set<String>
    /// The file names of the frames this job renders; nothing else in the folder is copied.
    private let expectedNames: Set<String>
    private var removedStaleCopies = false
    private var lastSizes: [String: Int64] = [:]
    static let maxSeenLogLines = 400
    private var seenLogLines = RecentLineWindow(capacity: RemoteFollow.maxSeenLogLines)
    private var recentLogLines: [String] = []
    private var scriptError: String?
    private var stage: String??
    /// Re-listings done after the job completed with frames still missing (smbfs caches listings).
    private var missingRechecks = 0
    static let maxMissingRechecks = 10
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
        self.shareRoot = URL(fileURLWithPath: request.settings.renderPC.sharePath, isDirectory: true)
        self.remoteFolder = shareRoot
            .appendingPathComponent("shotreview", isDirectory: true)
            .appendingPathComponent(FlamencoRenderExecutor.folderName(request: request, attempt: attempt), isDirectory: true)
        self.announced = announced
        self.expectedNames = Set(FlamencoRenderExecutor.shotFrames(request.config).map(FlamencoRenderExecutor.frameFileName))
        self.log = log
        self.onOutputLine = onOutputLine
    }

    func run() async throws {
        var backoff = executor.reconnectDelay
        while true {
            switch control.stop {
            case .detach: throw CancellationError()
            case .terminate:
                await stopRemote()
                throw CancellationError()
            case nil: break
            }
            // The frames folder lives on the film's drive: while it can't be made, wait (never a failure).
            guard ensureLocalDir() else {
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
            switch try await pollOnce() {
            case .finished:
                return
            case .wait:
                backoff = executor.reconnectDelay
                await control.nap(executor.pollInterval)
            case .reconnect:
                setStage("Reconnecting…")
                await control.nap(backoff)
                backoff = min(backoff * 2, executor.maxReconnectDelay)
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
            throw RenderQueueError.remoteCancelled
        case .failure, .timedOut:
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
            let present: Set<Int>
            switch await copyPass(taskDone: true) {
            case .unreachable: return .reconnect
            case .pending:
                setStage("Copying frames")
                return .wait
            case .folderMissing:
                // The share is mounted but the job never made its folder (the script stopped before
                // rendering). Look again a few times (listings lag), then it's a failure, not "Reconnecting…".
                if missingRechecks < Self.maxMissingRechecks {
                    missingRechecks += 1
                    setStage("Copying frames")
                    return .wait
                }
                present = FlamencoRenderExecutor.localFrames(in: localDir)
                let missing = FlamencoRenderExecutor.shotFrames(request.config).filter { !present.contains($0) }.count
                log.append("[shotreview] The render PC finished without writing any frames.")
                await tidy(removeFrames: false)
                throw RenderQueueError.remoteFramesMissing(missing)
            case .done:
                present = FlamencoRenderExecutor.localFrames(in: localDir)
            }
            let missing = FlamencoRenderExecutor.shotFrames(request.config).filter { !present.contains($0) }.count
            if missing == 0 {
                await tidy()
                return .finished
            }
            // A listing can lag behind the share: look again before deciding.
            if missingRechecks < Self.maxMissingRechecks {
                missingRechecks += 1
                setStage("Copying frames")
                return .wait
            }
            // Keep the PC's frames: they are the only copy of what did render.
            log.append("[shotreview] \(missing) frames never arrived; the frames folder on the render PC is kept.")
            await tidy(removeFrames: false)
            throw RenderQueueError.remoteFramesMissing(missing)
        default:
            guard case .value(let tasks) = await fetchTasks() else { return .reconnect }
            setStage(tasks.contains { $0.status == "active" } ? nil : "Waiting in line on the render PC")
            await readLogs(of: tasks)
            let tasksDone = !tasks.isEmpty && tasks.allSatisfy { $0.status == "completed" }
            // A missing folder while the job isn't marked completed yet: wait for the job's verdict.
            return await copyPass(taskDone: tasksDone) == .unreachable ? .reconnect : .wait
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

    /// Forwards new log-tail lines (without the `pid=N > ` prefix and without the PC's own `Saved:` lines).
    private func ingestLog(_ text: String) {
        var lines = text.split(whereSeparator: \.isNewline).map(String.init)
        // The tail is cut at 2048 bytes, so its first line is usually a fragment.
        if text.utf8.count >= 2048, !lines.isEmpty { lines.removeFirst() }
        for raw in lines {
            let line = Self.stripPID(raw).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("Saved:"), seenLogLines.insert(line) else { continue }
            recentLogLines.append(line)
            if recentLogLines.count > 25 { recentLogLines.removeFirst() }
            if let range = line.range(of: "[shotreview] error:") {
                scriptError = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            }
            log.append(line)
            onOutputLine(line)
        }
    }

    private static func stripPID(_ line: String) -> String {
        guard line.hasPrefix("pid="), let marker = line.range(of: " > ") else { return line }
        let pid = line[line.index(line.startIndex, offsetBy: 4)..<marker.lowerBound]
        return pid.allSatisfy(\.isNumber) ? String(line[marker.upperBound...]) : line
    }

    private func failureDetail() -> String {
        scriptError ?? recentLogLines.suffix(6).joined(separator: " | ")
    }

    // MARK: Frames

    /// Copies frames that are ready: non-empty and the same size as at the previous look, or any
    /// non-empty one once the work is done. One copy runs at a time; a slow one is picked up later.
    /// A copy that isn't a whole PNG is dropped and tried again later. An `interruptible` pass stops at a stop request.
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
        case .value(let value?): files = value
        case .value(nil):
            // No folder yet: nothing rendered so far. Once the work is done it must be there.
            // (`listPNGs` throws `ShareMissing` when the share itself isn't mounted.)
            if taskDone { return .folderMissing }
            files = [:]
        case .failure(let error):
            if error is FileShareAccess.ShareMissing { await remount() }
            return .unreachable
        case .timedOut:
            return .unreachable
        }

        let previous = lastSizes
        lastSizes = files
        let ready = files
            .filter { name, size in
                size > 0 && !announced.contains(name) && expectedNames.contains(name)
                    && (taskDone || previous[name] == size)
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
            case .value: continue
            case .timedOut: return .pending
            case .failure(let error) where error is PNGCheck.Truncated:
                log.append("[shotreview] \(name) wasn't complete on the share yet; trying again.")
                continue
            case .failure: return .unreachable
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
    }

    private func setStage(_ text: String?) {
        guard stage != .some(text) else { return }
        stage = .some(text)
        request.onStage?(text)
    }
}
