import Foundation
import os

// MARK: - Share access

/// Lists and copies frames on the render PC's share. Blocking calls: the executor runs them on a GCD
/// thread with a time-out, because SMB can hang when the network drops.
public protocol RenderPCShareAccess: Sendable {
    /// Non-hidden `*.png` files in `folder` with their sizes; nil when the folder doesn't exist (yet).
    /// Throws `FileShareAccess.ShareMissing` when the share itself isn't mounted.
    func listPNGs(in folder: URL, shareRoot: URL) throws -> [String: Int64]?
    func copy(_ source: URL, to destination: URL) throws
}

public struct FileShareAccess: RenderPCShareAccess {
    public struct ShareMissing: Error {}

    private let requireMountPoint: Bool

    /// `requireMountPoint`: an unmounted `/Volumes/Renders` can be a plain folder; it must not look empty.
    public init(requireMountPoint: Bool = true) {
        self.requireMountPoint = requireMountPoint
    }

    public func listPNGs(in folder: URL, shareRoot: URL) throws -> [String: Int64]? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: shareRoot.path),
              !requireMountPoint || NetFSShareMounter.isMountPoint(shareRoot.path) else { throw ShareMissing() }
        guard fm.fileExists(atPath: folder.path) else { return nil }
        let items = try fm.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]
        )
        var sizes: [String: Int64] = [:]
        for url in items where url.pathExtension.lowercased() == "png" {
            sizes[url.lastPathComponent] = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return sizes
    }

    public func copy(_ source: URL, to destination: URL) throws {
        try FileManager.default.copyItem(at: source, to: destination)
    }
}

// MARK: - Executor

/// Renders a job on the render PC: packs the scene into a Shaman checkout, submits a `shotreview-render`
/// Flamenco job, copies finished frames from the share into the local frames folder, then tidies the PC.
/// Network trouble after submitting never fails a job: it shows "Reconnecting…" and keeps trying.
public struct FlamencoRenderExecutor: RenderExecutor {
    public static let jobScriptVersion = 1
    static let renderJobType = "shotreview-render"
    static let cleanupJobType = "shotreview-cleanup"
    static let submitter = "shot-review"
    static let flamencoPriority = 80
    static let stopReason = "Stopped in Shot Review"
    static let liveStatuses: Set<String> = ["queued", "active", "requeueing", "paused", "pause-requested", "under-construction"]

    /// Kept for the pinned initializer; clients come from `checker` so both use the same address rules.
    let makeClient: @Sendable (URL) -> any FlamencoAPI
    let packer: any RenderPCPacking
    let checker: RenderPCChecker
    let pollInterval: Duration
    let listTimeout: Duration
    let reconnectDelay: Duration
    let maxReconnectDelay: Duration
    let share: any RenderPCShareAccess
    let blenderVersion: @Sendable (String) -> String?
    let pendingCancels: PendingCancelStore
    private let logger: RotatingLogger

    public init(
        makeClient: @escaping @Sendable (URL) -> any FlamencoAPI,
        packer: any RenderPCPacking,
        checker: RenderPCChecker,
        pollInterval: Duration = .seconds(2),
        listTimeout: Duration = .seconds(5),
        reconnectDelay: Duration = .seconds(2),
        maxReconnectDelay: Duration = .seconds(30),
        share: any RenderPCShareAccess = FileShareAccess(),
        blenderVersion: @escaping @Sendable (String) -> String? = BlenderVersionProbe.version(blenderPath:),
        paths: AppPaths = .default
    ) {
        self.makeClient = makeClient
        self.packer = packer
        self.checker = checker
        self.pollInterval = pollInterval
        self.listTimeout = listTimeout
        self.reconnectDelay = reconnectDelay
        self.maxReconnectDelay = maxReconnectDelay
        self.share = share
        self.blenderVersion = blenderVersion
        self.pendingCancels = PendingCancelStore(paths: paths)
        self.logger = RotatingLogger(logsDir: paths.logsDir)
    }

    // MARK: RenderExecutor

    public func availability(kind: RenderJobKind, settings: AppSettings) async -> RenderAvailability {
        let status = await checker.status(settings: settings.renderPC)
        if status.state != .unreachable, let client = checker.client(for: settings.renderPC) {
            await pendingCancels.drain(client: client, timeout: listTimeout)
        }
        return Self.availability(for: status, kind: kind)
    }

    static func availability(for status: RenderPCStatus, kind: RenderJobKind) -> RenderAvailability {
        switch status.state {
        case .ready:
            return .available
        case .busy:
            // A final waits in line at priority 80; a preview renders here rather than wait.
            return kind == .final
                ? .available
                : .unavailable(notice: "Render PC is busy with another render. Rendering on this Mac.")
        default:
            return .unavailable(notice: "\(status.detail) Rendering on this Mac.")
        }
    }

    public func cancelRemoteJob(id: String, settings: AppSettings) async {
        guard let client = checker.client(for: settings.renderPC) else { return }
        let cancel = await RenderPCAsync.race(timeout: listTimeout) {
            try await client.setStatus(jobId: id, status: "cancel-requested", reason: Self.stopReason)
        }
        if case .value = cancel {} else { logger.log("Couldn't cancel render PC job \(id): \(cancel)", category: "render") }
        let delete = await RenderPCAsync.race(timeout: listTimeout) { try await client.deleteJob(id: id) }
        if case .value = delete {} else { logger.log("Couldn't delete render PC job \(id): \(delete)", category: "render") }
    }

    public func execute(
        request: RenderExecutionRequest,
        onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
        onOutputLine: @escaping @Sendable (String) -> Void
    ) async throws {
        let control = RemoteRunControl()
        // An app quit cancels this task together with `detach()`: both mean "let go, touch nothing".
        try await withTaskCancellationHandler {
            try await run(request: request, control: control, onStarted: onStarted, onOutputLine: onOutputLine)
        } onCancel: {
            control.detach()
        }
    }

    private func run(
        request: RenderExecutionRequest,
        control: RemoteRunControl,
        onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
        onOutputLine: @escaping @Sendable (String) -> Void
    ) async throws {
        let localDir = URL(fileURLWithPath: request.config.outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        let log = JobLogFile(url: request.logURL)
        let present = Self.localFrames(in: localDir)

        var frames: [Int] = []
        if request.job.remoteJobId == nil {
            let shotFrames = Self.shotFrames(request.config)
            frames = request.job.kind == .final ? shotFrames.filter { !present.contains($0) } : shotFrames
            guard !frames.isEmpty else {
                log.append("[shotreview] Every frame is already on this Mac.")
                return
            }
        }
        onStarted(control)
        guard let client = checker.client(for: request.settings.renderPC) else {
            throw FlamencoError.unreachable("Render PC not reachable.")
        }
        // Stops this run couldn't send earlier go out first (they never hold up the render).
        await pendingCancels.drain(client: client, timeout: listTimeout)

        let remote: (id: String, attempt: Int)
        if let existing = request.job.remoteJobId {
            remote = (existing, request.job.remoteAttempt)
            log.append("[shotreview] Re-attaching to render PC job \(existing).")
        } else {
            remote = try await startFresh(request: request, frames: frames, client: client, control: control, log: log)
        }

        let follow = RemoteFollow(
            executor: self, client: client, control: control, request: request,
            remoteId: remote.id, attempt: remote.attempt, localDir: localDir,
            // Finals keep their earlier frames (the queue already counts them); previews take every frame.
            announced: request.job.kind == .final ? Set(present.map(Self.frameFileName)) : [],
            log: log, onOutputLine: onOutputLine
        )
        do {
            try await follow.run()
        } catch {
            // Contract with the queue: a failure that isn't a stop leaves no live job on the PC.
            if !(error is CancellationError), !follow.settled {
                await follow.stopRemote()
            }
            throw error
        }
    }

    // MARK: Pack, adopt or submit

    /// Packs the scene, then either adopts a live Flamenco job this Shot Review job already has (a submit
    /// whose answer was lost, or an id lost at quit) or submits a new attempt. Returns the job to follow.
    private func startFresh(
        request: RenderExecutionRequest,
        frames: [Int],
        client: any FlamencoAPI,
        control: RemoteRunControl,
        log: JobLogFile
    ) async throws -> (id: String, attempt: Int) {
        guard let address = RenderPCSettings.normalizedAddress(request.settings.renderPC.address) else {
            throw FlamencoError.unreachable("Render PC not reachable.")
        }
        var notices: [String] = []
        func notice(_ text: String) {
            notices.append(text)
            request.onNotice?(notices.joined(separator: " "))
        }
        if request.film.renderWithUserAddons {
            notice("Uses your add-ons: the render PC needs the same ones.")
        }

        var config = request.config
        config.expectBlender = blenderVersion(request.blenderPath)
        let configURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("shotreview-pc-config-\(request.job.id.uuidString).json")
        try AtomicStore.encodeAndWriteAtomic(config, to: configURL)
        defer { try? FileManager.default.removeItem(at: configURL) }

        let pack = PackRequest(
            blendPath: request.blendPath,
            projectFolder: request.film.folder,
            managerURL: address,
            checkoutName: "shotreview/\(Self.jobUUID(request))",
            extras: [
                (local: request.scriptURL, inCheckout: "_shotreview/render_shot.py"),
                (local: configURL, inCheckout: "_shotreview/config.json"),
            ],
            blenderPath: request.blenderPath,
            logURL: request.logURL
        )
        let lastPercent = OSAllocatedUnfairLock(initialState: -1)
        let onStage = request.onStage
        if control.stop != nil { throw CancellationError() }
        onStage?("Sending scene 0%")
        let packed = try await packer.pack(
            pack,
            onStarted: { control.packStarted($0) },
            onProgress: { done, total in
                let percent = total > 0 ? Int(min(100, max(0, done * 100 / total))) : 0
                let changed = lastPercent.withLock { last in
                    defer { last = percent }
                    return last != percent
                }
                if changed { onStage?("Sending scene \(percent)%") }
            }
        )
        control.packEnded()
        if control.stop != nil { throw CancellationError() }

        if !packed.missingFiles.isEmpty {
            let names = packed.missingFiles.prefix(2).map { URL(fileURLWithPath: $0).lastPathComponent }
            let count = packed.missingFiles.count
            let more = count > 2 ? "…" : ""
            notice(count == 1
                ? "1 file is missing on this Mac: \(names[0])."
                : "\(count) files are missing on this Mac: \(names.joined(separator: ", "))\(more)")
        }

        // What does the PC already have for this Shot Review job?
        guard let earlier = await ourRenderJobs(request: request, client: client) else {
            throw RenderQueueError.uploadInterrupted
        }
        if let live = earlier.first(where: { Self.liveStatuses.contains($0.status) }) {
            return adopt(live, request: request, log: log)
        }
        var highest = request.job.remoteAttempt
        for job in earlier {
            let jobAttempt = Self.attempt(of: job)
            highest = max(highest, jobAttempt ?? 0)
            _ = await RenderPCAsync.race(timeout: listTimeout) { try await client.deleteJob(id: job.id) }
            if let jobAttempt {
                let cleanup = Self.cleanupSubmission(
                    folder: Self.folderName(request: request, attempt: jobAttempt),
                    rendersRoot: Self.rendersRoot(request.settings.renderPC),
                    metadata: Self.metadata(request, attempt: jobAttempt)
                )
                _ = await RenderPCAsync.race(timeout: listTimeout) { try await client.submit(cleanup) }
            }
            log.append("[shotreview] Removed earlier render PC job \(job.id) (\(job.status)).")
        }

        let attempt = highest + 1
        // Saved before submitting: a retry never reuses this attempt's folder, even if the answer is lost.
        request.onRemoteJob?(nil, attempt)

        let checkout = packed.checkoutPath
        let folder = Self.folderName(request: request, attempt: attempt)
        let submission = FlamencoSubmission(
            name: "Shot Review · \(request.film.name) · \(request.shot.name) · \(request.job.kind.rawValue) r\(request.job.revision)",
            type: Self.renderJobType,
            priority: Self.flamencoPriority,
            settings: [
                "blendfile": .string("{jobs}/\(checkout)/\(packed.blendInCheckout)"),
                "script": .string("{jobs}/\(checkout)/_shotreview/render_shot.py"),
                "config": .string("{jobs}/\(checkout)/_shotreview/config.json"),
                "output_dir": .string("\(Self.rendersRoot(request.settings.renderPC))/shotreview/\(folder)"),
                "frames": .string(Self.compactFrames(frames)),
                "factory_startup": .bool(!request.film.renderWithUserAddons),
                "script_version": .int(Self.jobScriptVersion),
            ],
            metadata: Self.metadata(request, attempt: attempt),
            shamanCheckoutId: checkout
        )
        let submitted = await RenderPCAsync.race(timeout: listTimeout) { try await client.submit(submission) }
        if case .value(let job) = submitted {
            log.append("[shotreview] Submitted render PC job \(job.id) for frames \(Self.compactFrames(frames)).")
            request.onRemoteJob?(job.id, attempt)
            return (job.id, attempt)
        }
        // An app quit: touch nothing. A relaunch adopts the job by its Shot Review id if it was accepted.
        if control.stop == .detach { throw CancellationError() }
        if case .failure(FlamencoError.server(let status, let message)) = submitted, (400..<500).contains(status) {
            // A clear refusal: nothing was created.
            throw FlamencoError.server(status: status, message: message)
        }
        // The answer was lost: the Manager may have accepted the job anyway.
        guard let after = await ourRenderJobs(request: request, client: client) else {
            pendingCancels.add(PendingCancel(
                jobId: nil, shotreviewJob: Self.jobUUID(request), attempt: attempt,
                rendersRoot: Self.rendersRoot(request.settings.renderPC)
            ))
            log.append("[shotreview] Lost the render PC while submitting; a job it may have accepted will be cancelled.")
            throw RenderQueueError.uploadInterrupted
        }
        if let live = after.first(where: { Self.attempt(of: $0) == attempt && Self.liveStatuses.contains($0.status) }) {
            return adopt(live, request: request, log: log)
        }
        throw RenderQueueError.uploadInterrupted
    }

    private func adopt(_ job: FlamencoJob, request: RenderExecutionRequest, log: JobLogFile) -> (id: String, attempt: Int) {
        let attempt = Self.attempt(of: job) ?? request.job.remoteAttempt
        log.append("[shotreview] Following render PC job \(job.id) (attempt \(attempt)) that was already submitted.")
        request.onRemoteJob?(job.id, attempt)
        return (job.id, attempt)
    }

    /// This Shot Review job's render jobs on the PC; nil when the Manager can't be reached.
    private func ourRenderJobs(request: RenderExecutionRequest, client: any FlamencoAPI) async -> [FlamencoJob]? {
        guard case .value(let jobs) = await RenderPCAsync.race(timeout: listTimeout, { try await client.jobs() }) else {
            return nil
        }
        let uuid = Self.jobUUID(request)
        return jobs.filter {
            $0.type == Self.renderJobType && $0.metadata?["submitter"] == Self.submitter
                && $0.metadata?["shotreview_job"] == uuid
        }
    }

    // MARK: Helpers

    static func isUnreachable<T>(_ outcome: RenderPCAsync.Outcome<T>) -> Bool {
        switch outcome {
        case .timedOut, .failure(FlamencoError.unreachable): return true
        default: return false
        }
    }

    static func jobUUID(_ request: RenderExecutionRequest) -> String {
        request.job.id.uuidString.lowercased()
    }

    static func metadata(_ request: RenderExecutionRequest, attempt: Int) -> [String: String] {
        [
            "submitter": submitter,
            "film": request.film.name,
            "shot": request.shot.name,
            "kind": request.job.kind.rawValue,
            "revision": String(request.job.revision),
            "shotreview_job": jobUUID(request),
            "attempt": String(attempt),
        ]
    }

    static func attempt(of job: FlamencoJob) -> Int? {
        job.metadata?["attempt"].flatMap { Int($0) }
    }

    static func folderName(request: RenderExecutionRequest, attempt: Int) -> String {
        "\(jobUUID(request))-\(attempt)"
    }

    static func rendersRoot(_ settings: RenderPCSettings) -> String {
        var root = settings.rendersRoot.replacingOccurrences(of: "\\", with: "/")
        while root.hasSuffix("/") { root.removeLast() }
        return root
    }

    static func cleanupSubmission(folder: String, rendersRoot: String, metadata: [String: String]) -> FlamencoSubmission {
        FlamencoSubmission(
            name: "Shot Review · cleanup · \(folder)",
            type: cleanupJobType,
            priority: flamencoPriority,
            settings: ["renders_root": .string(rendersRoot), "folder": .string(folder)],
            metadata: metadata,
            shamanCheckoutId: nil
        )
    }

    static func isFinishedCleanupOfOurs(_ job: FlamencoJob) -> Bool {
        job.type == cleanupJobType && job.status == "completed" && job.metadata?["submitter"] == submitter
    }

    static func shotFrames(_ config: RenderExecutionConfig) -> [Int] {
        Array(config.frameStart...max(config.frameStart, config.frameEnd))
    }

    /// `[1,2,3,5,6,9]` → `"1-3,5-6,9"`.
    static func compactFrames(_ frames: [Int]) -> String {
        let sorted = Array(Set(frames)).sorted()
        var parts: [String] = []
        var index = 0
        while index < sorted.count {
            var end = index
            while end + 1 < sorted.count, sorted[end + 1] == sorted[end] + 1 { end += 1 }
            parts.append(end == index ? "\(sorted[index])" : "\(sorted[index])-\(sorted[end])")
            index = end + 1
        }
        return parts.joined(separator: ",")
    }

    static func frameFileName(_ frame: Int) -> String {
        String(format: "%04d.png", frame)
    }

    static func frameNumber(_ fileName: String) -> Int? {
        guard fileName.lowercased().hasSuffix(".png") else { return nil }
        return Int(fileName.dropLast(4))
    }

    /// Frames that have a non-empty PNG in `directory`.
    static func localFrames(in directory: URL) -> Set<Int> {
        Set(RenderQueue.completedPNGURLs(in: directory).compactMap { frameNumber($0.lastPathComponent) })
    }
}

// MARK: - Following a remote job

private final class RemoteFollow {
    private enum Step { case finished, wait, reconnect }
    private enum Pass { case done, pending, unreachable }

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
    private var lastSizes: [String: Int64] = [:]
    private var seenLogLines: Set<String> = []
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
            await endRemotely()
            throw RenderQueueError.remoteCancelled
        case .failure, .timedOut:
            return .reconnect
        }
        // A quit never sends anything, whatever the job is doing.
        if control.stop == .detach { throw CancellationError() }

        switch status {
        case "canceled", "cancel-requested":
            await endRemotely()
            throw RenderQueueError.remoteCancelled
        case "failed":
            if case .value(let tasks) = await fetchTasks() { await readLogs(of: tasks) }
            await endRemotely()
            throw RenderQueueError.blenderExited(code: 1, detail: failureDetail())
        case "completed":
            switch await copyPass(taskDone: true) {
            case .unreachable: return .reconnect
            case .pending:
                setStage("Copying frames")
                return .wait
            case .done: break
            }
            let present = FlamencoRenderExecutor.localFrames(in: localDir)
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
            return await copyPass(taskDone: tasksDone) == .unreachable ? .reconnect : .wait
        }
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
            await endRemotely()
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
            await endRemotely()
        }
    }

    /// The remote job is over: copy what's ready, then tidy.
    private func endRemotely() async {
        _ = await copyPass(taskDone: false, interruptible: false)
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
        let delete = await RenderPCAsync.race(timeout: timeout) { try await client.deleteJob(id: remoteId) }
        if case .value = delete {} else { log.append("[shotreview] Couldn't delete render PC job \(remoteId): \(delete)") }

        guard removeFrames else { return }
        let folder = FlamencoRenderExecutor.folderName(request: request, attempt: attempt)
        let cleanup = FlamencoRenderExecutor.cleanupSubmission(
            folder: folder,
            rendersRoot: FlamencoRenderExecutor.rendersRoot(request.settings.renderPC),
            metadata: FlamencoRenderExecutor.metadata(request, attempt: attempt)
        )
        let submit = await RenderPCAsync.race(timeout: timeout) { try await client.submit(cleanup) }
        if case .value = submit {} else { log.append("[shotreview] Couldn't clean up \(folder) on the render PC: \(submit)") }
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
            guard !line.isEmpty, !line.hasPrefix("Saved:"), seenLogLines.insert(line).inserted else { continue }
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
            if taskDone { return .unreachable }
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
                size > 0 && !announced.contains(name) && FlamencoRenderExecutor.frameNumber(name) != nil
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

/// Share work that may outlive the wait for it: at most one listing and one copy at a time, and
/// copies that finish late are still announced.
private final class ShareWork: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var listing = false
    private var copying: String?
    private var finished: [String] = []

    func beginListing() -> Bool {
        lock.withLock {
            guard !listing else { return false }
            listing = true
            return true
        }
    }

    func endListing() { lock.withLock { listing = false } }

    func beginCopy(_ name: String) -> Bool {
        lock.withLock {
            guard copying == nil else { return false }
            copying = name
            return true
        }
    }

    func endCopy(_ name: String, copied: Bool) {
        lock.withLock {
            if copying == name { copying = nil }
            if copied { finished.append(name) }
        }
    }

    var copyInFlight: Bool { lock.withLock { copying != nil } }

    func takeFinished() -> [String] {
        lock.withLock {
            defer { finished.removeAll() }
            return finished
        }
    }
}

// MARK: - Run control

/// The handle the queue holds: `terminate()` stops the job (cancels it on the PC), `detach()` lets go.
final class RemoteRunControl: RenderRunningProcess, @unchecked Sendable {
    enum Stop { case terminate, detach }

    private let lock = OSAllocatedUnfairLock()
    private var stopRequest: Stop?
    private var packProcess: (any RenderRunningProcess)?
    private var napper: (token: Int, continuation: CheckedContinuation<Void, Never>)?
    private var nextToken = 0

    var stop: Stop? { lock.withLock { stopRequest } }

    func terminate() { request(.terminate) }
    func detach() { request(.detach) }

    private func request(_ stop: Stop) {
        let (pack, sleeper) = lock.withLock { () -> ((any RenderRunningProcess)?, CheckedContinuation<Void, Never>?) in
            if stopRequest == nil { stopRequest = stop }
            defer { packProcess = nil; napper = nil }
            return (packProcess, napper?.continuation)
        }
        // The pack helper is a local process: letting go of it means stopping it.
        pack?.terminate()
        sleeper?.resume()
    }

    func packStarted(_ process: any RenderRunningProcess) {
        let stopNow = lock.withLock {
            if stopRequest != nil { return true }
            packProcess = process
            return false
        }
        if stopNow { process.terminate() }
    }

    func packEnded() { lock.withLock { packProcess = nil } }

    /// Sleeps for `duration`, or less when the job is stopped meanwhile.
    func nap(_ duration: Duration) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let token: Int? = lock.withLock {
                guard stopRequest == nil else { return nil }
                nextToken += 1
                napper = (nextToken, continuation)
                return nextToken
            }
            guard let token else {
                continuation.resume()
                return
            }
            Task.detached { [weak self] in
                try? await Task.sleep(for: duration)
                self?.wake(token)
            }
        }
    }

    private func wake(_ token: Int) {
        let sleeper: CheckedContinuation<Void, Never>? = lock.withLock {
            guard let napper, napper.token == token else { return nil }
            self.napper = nil
            return napper.continuation
        }
        sleeper?.resume()
    }
}

// MARK: - Blender version

/// The Mac's Blender version for `expectBlender`, probed once per Blender path while the app runs.
public enum BlenderVersionProbe {
    private static let cache = OSAllocatedUnfairLock<[String: String?]>(initialState: [:])

    public static func version(blenderPath: String) -> String? {
        if let cached = cache.withLock({ $0[blenderPath] }) { return cached }
        let full = ClaudeSetup(env: .live(blenderPath: blenderPath)).detectBlenderVersionInfo()?.full
        let version = full.flatMap { ClaudeSetup.extractMajorMinor(from: $0) != nil ? $0 : nil }
        cache.withLock { $0[blenderPath] = .some(version) }
        return version
    }
}

/// A copied frame counts only when it is a whole PNG: the signature at the start, the IEND chunk at the end.
enum PNGCheck {
    struct Truncated: Error {}

    static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    static let iend: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82]

    static func isComplete(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size >= UInt64(signature.count + iend.count) else { return false }
        try? handle.seek(toOffset: 0)
        guard let head = try? handle.read(upToCount: signature.count), Array(head) == signature else { return false }
        try? handle.seek(toOffset: size - UInt64(iend.count))
        guard let tail = try? handle.read(upToCount: iend.count) else { return false }
        return Array(tail) == iend
    }
}
