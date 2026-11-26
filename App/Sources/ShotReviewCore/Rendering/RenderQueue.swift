import Foundation
import os

// MARK: - Render Execution Protocols & Models

public struct RenderExecutionConfig: Codable, Equatable, Sendable {
    public let mode: String
    public let scene: String
    public let camera: String?
    public let frameStart: Int
    public let frameEnd: Int
    public let outputDir: String
    public let engine: String
    public let percent: Int
    public let samples: Int
    public let overrideSamples: Int?
    /// The Mac's Blender version (`5.3.0`), sent to the render PC so it refuses a different major.minor.
    /// Only the render PC executor sets it; omitted from the JSON when nil.
    public var expectBlender: String?

    public init(
        mode: RenderJobKind,
        scene: String,
        camera: String?,
        frameStart: Int,
        frameEnd: Int,
        outputDir: String,
        engine: PreviewEngine,
        percent: Int,
        samples: Int,
        overrideSamples: Int? = nil,
        expectBlender: String? = nil
    ) {
        self.mode = mode.rawValue
        self.scene = scene
        self.camera = camera
        self.frameStart = frameStart
        self.frameEnd = frameEnd
        self.outputDir = outputDir
        self.engine = engine.rawValue
        self.percent = percent
        self.samples = samples
        self.overrideSamples = overrideSamples
        self.expectBlender = expectBlender
    }
}

public struct RenderExecutionRequest: Sendable {
    public let job: RenderJob
    public let film: Film
    public let shot: Shot
    public let blendPath: String
    public let blenderPath: String
    public let scriptURL: URL
    public let useFactoryStartup: Bool
    public let priority: RenderPriority
    public let config: RenderExecutionConfig
    public let logURL: URL
    /// The app settings the queue resolved for this run (the render PC executor reads its address from them).
    public let settings: AppSettings
    /// Short status for the Renders list ("Sending scene 45%", "Reconnecting…"); nil clears it.
    public let onStage: (@Sendable (String?) -> Void)?
    /// The Flamenco job this run is attached to (saved in `jobs.json`); a nil id clears it.
    public let onRemoteJob: (@Sendable (_ id: String?, _ attempt: Int) -> Void)?
    /// Something the user should know about this job, shown on its row.
    public let onNotice: (@Sendable (String) -> Void)?

    public init(
        job: RenderJob,
        film: Film,
        shot: Shot,
        blendPath: String,
        blenderPath: String,
        scriptURL: URL,
        useFactoryStartup: Bool,
        priority: RenderPriority,
        config: RenderExecutionConfig,
        logURL: URL,
        settings: AppSettings = AppSettings(),
        onStage: (@Sendable (String?) -> Void)? = nil,
        onRemoteJob: (@Sendable (_ id: String?, _ attempt: Int) -> Void)? = nil,
        onNotice: (@Sendable (String) -> Void)? = nil
    ) {
        self.job = job
        self.film = film
        self.shot = shot
        self.blendPath = blendPath
        self.blenderPath = blenderPath
        self.scriptURL = scriptURL
        self.useFactoryStartup = useFactoryStartup
        self.priority = priority
        self.config = config
        self.logURL = logURL
        self.settings = settings
        self.onStage = onStage
        self.onRemoteJob = onRemoteJob
        self.onNotice = onNotice
    }
}

public protocol RenderRunningProcess: Sendable {
    func terminate()
    /// Lets go of the render without stopping it (app quit with a render PC job running).
    func detach()
}

extension RenderRunningProcess {
    /// A local process can't outlive its owner, so letting go means stopping it.
    public func detach() {
        terminate()
    }
}

/// Whether an executor can take a job right now.
public enum RenderAvailability: Sendable, Equatable {
    case available
    /// Not usable; the job renders on this Mac and shows `notice` on its row.
    case unavailable(notice: String)
}

public protocol RenderExecutor: Sendable {
    func execute(
        request: RenderExecutionRequest,
        onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
        onOutputLine: @escaping @Sendable (String) -> Void
    ) async throws

    /// Asked right before a render PC job starts (never for a job that already has a remote job id).
    func availability(kind: RenderJobKind, settings: AppSettings) async -> RenderAvailability

    /// The same question for a particular job (the render PC executor leaves that job's saved stops alone).
    func availability(job: RenderJob, settings: AppSettings) async -> RenderAvailability

    /// Cancels a remote job no lane is running (e.g. a job waiting to re-attach after a relaunch that the
    /// user pauses, cancels or moves to this Mac). Errors are the executor's to swallow.
    func cancelRemoteJob(id: String, settings: AppSettings) async

    /// The same, knowing the Shot Review job it belonged to (the render PC executor also cleans its frames
    /// folder, and saves the stop when the PC can't be reached).
    func cancelRemoteJob(id: String, job: RenderJob, settings: AppSettings) async

    /// Background upkeep the executor wants now and then (the render PC executor sends saved stops).
    /// Called at launch and after a render PC check that found the PC; never awaited by the caller.
    func housekeeping(settings: AppSettings) async
}

extension RenderExecutor {
    public func availability(kind: RenderJobKind, settings: AppSettings) async -> RenderAvailability {
        .available
    }

    public func availability(job: RenderJob, settings: AppSettings) async -> RenderAvailability {
        await availability(kind: job.kind, settings: settings)
    }

    public func cancelRemoteJob(id: String, settings: AppSettings) async {}

    public func cancelRemoteJob(id: String, job: RenderJob, settings: AppSettings) async {
        await cancelRemoteJob(id: id, settings: settings)
    }

    public func housekeeping(settings: AppSettings) async {}
}

/// Optional hook for obtaining a live snapshot copy from the Blender Bridge (M5/M6).
public protocol SnapshotProviding: Sendable {
    func snapshotIfOpen(film: Film, blendPath: String, revision: Int) async throws -> String?
}

public enum RenderQueueError: Error, LocalizedError, Sendable {
    case jobNotFound(UUID)
    case noRunningFinalToPause
    case jobCannotResume(UUID, RenderJobStatus)
    case blenderNotFound(String)
    case renderScriptNotFound
    case blendFileNotFound(String)
    case noFramesProduced(String)
    case blenderExited(code: Int32, detail: String)
    case remoteCancelled
    case remoteFramesMissing(Int)
    case uploadInterrupted
    /// A queue without a render PC lane (the MCP's in-process hub while the app is closed) can't stop,
    /// start or move a render PC job: only the app can reach the PC.
    case renderPCNeedsApp
    /// The render failed on the render PC. `logExcerpt` is text from the PC's log: it goes into the job's
    /// `renderPCLogExcerpt`, never into its error message.
    case renderPCFailed(logExcerpt: String)

    public var errorDescription: String? {
        switch self {
        case .jobNotFound(let id):
            "Render job not found: \(id.uuidString)"
        case .noRunningFinalToPause:
            "No running final render to pause."
        case .jobCannotResume(let id, let status):
            "Render job \(id.uuidString) cannot be resumed from status '\(status.rawValue)'."
        case .blenderNotFound(let path):
            "Blender binary not found at \(path)."
        case .renderScriptNotFound:
            "render_shot.py could not be located in app resources or Tools/."
        case .blendFileNotFound(let path):
            "Blend file not found: \(path)."
        case .noFramesProduced(let dir):
            "Blender finished without writing any PNG frames in \(dir)."
        case .blenderExited(let code, let detail):
            detail.isEmpty
                ? "Blender render exited with status \(code)."
                : "Blender render exited with status \(code): \(detail)"
        case .remoteCancelled:
            "This render was stopped on the render PC. Press Retry to start it again."
        case .remoteFramesMissing(let count):
            "The render PC finished, but \(count == 1 ? "1 frame" : "\(count) frames") didn't reach this Mac. Frames that arrived are kept. Press Retry to render the missing ones again."
        case .uploadInterrupted:
            "Lost the connection to the render PC while sending the scene. Press Retry to send it again."
        case .renderPCNeedsApp:
            "Open Shot Review to stop a render PC job."
        case .renderPCFailed:
            "The render failed on the render PC. Details are in the job log."
        }
    }
}

// MARK: - Live Blender Render Executor

private final class ProcessHandle: RenderRunningProcess, @unchecked Sendable {
    private let process: Process
    private let lock = OSAllocatedUnfairLock()
    private var terminated = false

    init(_ process: Process) {
        self.process = process
    }

    func terminate() {
        lock.withLock {
            guard !terminated else { return }
            terminated = true
            if process.isRunning {
                process.terminate()
            }
        }
    }
}

private final class LogLineAccumulator: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var buffer = Data()
    private var tailLines: [String] = []
    private let logURL: URL
    private let onLine: @Sendable (String) -> Void
    private let maxTailLines = 25

    init(logURL: URL, onLine: @escaping @Sendable (String) -> Void) {
        self.logURL = logURL
        self.onLine = onLine
        let fm = FileManager.default
        try? fm.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: logURL.path) {
            fm.createFile(atPath: logURL.path, contents: nil)
        }
    }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        let linesToEmit: [String] = lock.withLock {
            var collected: [String] = []
            appendRawToLogFileLocked(chunk)
            buffer.append(chunk)
            while let newlineIdx = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                let lineData = buffer[buffer.startIndex..<newlineIdx]
                buffer.removeSubrange(buffer.startIndex...newlineIdx)
                if let str = String(data: lineData, encoding: .utf8), !str.isEmpty {
                    recordLineLocked(str)
                    collected.append(str)
                }
            }
            return collected
        }
        for line in linesToEmit {
            onLine(line)
        }
    }

    func flushRemaining() {
        let remaining: String? = lock.withLock {
            guard !buffer.isEmpty else { return nil }
            let str = String(data: buffer, encoding: .utf8)
            buffer.removeAll()
            if let str, !str.isEmpty {
                recordLineLocked(str)
                return str
            }
            return nil
        }
        if let remaining {
            onLine(remaining)
        }
    }

    func recentDetail() -> String {
        lock.withLock {
            tailLines.suffix(6).joined(separator: " | ")
        }
    }

    private func recordLineLocked(_ line: String) {
        tailLines.append(line)
        if tailLines.count > maxTailLines {
            tailLines.removeFirst(tailLines.count - maxTailLines)
        }
    }

    private func appendRawToLogFileLocked(_ data: Data) {
        if let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
    }
}

public struct BlenderLaunchCommand: Equatable, Sendable {
    public let executablePath: String
    public let arguments: [String]
}

public struct BlenderRenderExecutor: RenderExecutor, Sendable {
    /// Where `taskpolicy` may live: `/usr/sbin` on current macOS, `/usr/bin` on older ones.
    static let taskpolicyCandidates = ["/usr/sbin/taskpolicy", "/usr/bin/taskpolicy"]
    static let noTaskpolicyLine = "Couldn't find taskpolicy; rendering at normal priority."

    private let findTaskpolicy: @Sendable () -> String?

    public init(findTaskpolicy: @escaping @Sendable () -> String? = { BlenderRenderExecutor.findTaskpolicy() }) {
        self.findTaskpolicy = findTaskpolicy
    }

    /// The first `taskpolicy` that is an executable file on this Mac; nil when there is none.
    public static func findTaskpolicy(
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String? {
        taskpolicyCandidates.first(where: isExecutable)
    }

    /// `taskpolicyPath` is the tool for Background priority; nil runs Blender directly (normal priority).
    public static func buildLaunchCommand(
        request: RenderExecutionRequest,
        configURL: URL,
        taskpolicyPath: String? = findTaskpolicy()
    ) -> BlenderLaunchCommand {
        var blenderArgs = ["-b"]
        if request.useFactoryStartup {
            blenderArgs.append("--factory-startup")
        }
        blenderArgs.append(contentsOf: [
            request.blendPath,
            "--python",
            request.scriptURL.path,
            "--",
            "--config",
            configURL.path,
        ])

        if request.priority == .background, let taskpolicyPath {
            return BlenderLaunchCommand(
                executablePath: taskpolicyPath,
                arguments: ["-b", request.blenderPath] + blenderArgs
            )
        }
        return BlenderLaunchCommand(
            executablePath: request.blenderPath,
            arguments: blenderArgs
        )
    }

    public func execute(
        request: RenderExecutionRequest,
        onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
        onOutputLine: @escaping @Sendable (String) -> Void
    ) async throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: request.blendPath) else {
            throw RenderQueueError.blendFileNotFound(request.blendPath)
        }
        guard fm.isExecutableFile(atPath: request.blenderPath) else {
            throw RenderQueueError.blenderNotFound(request.blenderPath)
        }

        let outputDirURL = URL(fileURLWithPath: request.config.outputDir, isDirectory: true)
        try fm.createDirectory(at: outputDirURL, withIntermediateDirectories: true)

        let configURL = fm.temporaryDirectory.appendingPathComponent(
            "shotreview-render-config-\(request.job.id.uuidString).json"
        )
        try AtomicStore.encodeAndWriteAtomic(request.config, to: configURL)
        defer { try? fm.removeItem(at: configURL) }

        let taskpolicy = request.priority == .background ? findTaskpolicy() : nil
        let command = Self.buildLaunchCommand(request: request, configURL: configURL, taskpolicyPath: taskpolicy)
        let accumulator = LogLineAccumulator(logURL: request.logURL, onLine: onOutputLine)
        if request.priority == .background, taskpolicy == nil {
            accumulator.append(Data("[shotreview] \(Self.noTaskpolicyLine)\n".utf8))
        }
        let headerLine = "[shotreview] Launching: \(command.executablePath) \(command.arguments.joined(separator: " "))\n"
        accumulator.append(Data(headerLine.utf8))

        let exitCode: Int32 = try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: command.executablePath)
            process.arguments = command.arguments

            process.environment = ProcessRunner.blenderEnvironment()

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            let readHandle = pipe.fileHandleForReading
            readHandle.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    accumulator.append(data)
                }
            }

            let resumed = OSAllocatedUnfairLock(initialState: false)
            process.terminationHandler = { proc in
                readHandle.readabilityHandler = nil
                let remaining = readHandle.readDataToEndOfFile()
                if !remaining.isEmpty {
                    accumulator.append(remaining)
                }
                accumulator.flushRemaining()

                let alreadyResumed = resumed.withLock { flag -> Bool in
                    if flag { return true }
                    flag = true
                    return false
                }
                guard !alreadyResumed else { return }
                continuation.resume(returning: proc.terminationStatus)
            }

            do {
                try process.run()
                onStarted(ProcessHandle(process))
            } catch {
                readHandle.readabilityHandler = nil
                let alreadyResumed = resumed.withLock { flag -> Bool in
                    if flag { return true }
                    flag = true
                    return false
                }
                if !alreadyResumed {
                    continuation.resume(throwing: error)
                }
            }
        }

        if exitCode != 0 {
            throw RenderQueueError.blenderExited(code: exitCode, detail: accumulator.recentDetail())
        }
    }
}

// MARK: - Render Queue Actor

public struct ShotRenderedEvent: Sendable {
    public let filmId: UUID
    public let shotId: UUID
    public let kind: RenderJobKind
    public let revision: Int
    public let outputMovPath: String
    public let finalExportPath: String?
    public let hasOtherPendingFinals: Bool
    /// When the job was queued (its scene snapshot is taken right before), so a render
    /// only counts as showing a fix that was made before it was queued.
    public let jobCreatedAt: Date

    public init(
        filmId: UUID,
        shotId: UUID,
        kind: RenderJobKind,
        revision: Int,
        outputMovPath: String,
        finalExportPath: String? = nil,
        hasOtherPendingFinals: Bool = false,
        jobCreatedAt: Date = .distantPast
    ) {
        self.filmId = filmId
        self.shotId = shotId
        self.kind = kind
        self.revision = revision
        self.outputMovPath = outputMovPath
        self.finalExportPath = finalExportPath
        self.hasOtherPendingFinals = hasOtherPendingFinals
        self.jobCreatedAt = jobCreatedAt
    }
}

public struct RenderQueueCallbacks: Sendable {
    public let resolveFilm: @Sendable (UUID) async -> Film?
    public let resolveSettings: @Sendable () async -> AppSettings
    public let onJobsUpdated: @Sendable ([RenderJob], String?) async -> Void
    public let onShotRendered: @Sendable (ShotRenderedEvent) async -> Void

    public init(
        resolveFilm: @escaping @Sendable (UUID) async -> Film?,
        resolveSettings: @escaping @Sendable () async -> AppSettings,
        onJobsUpdated: @escaping @Sendable ([RenderJob], String?) async -> Void,
        onShotRendered: @escaping @Sendable (ShotRenderedEvent) async -> Void
    ) {
        self.resolveFilm = resolveFilm
        self.resolveSettings = resolveSettings
        self.onJobsUpdated = onJobsUpdated
        self.onShotRendered = onShotRendered
    }
}

public actor RenderQueue {
    private enum StopIntent: Sendable {
        case pause
        case cancel
        /// App quit with a render PC job running: let go of it and leave it rendering on the PC.
        case detach
    }

    /// What a lane keeps about the one job it is running.
    private struct Lane {
        var runningJobId: UUID?
        var runningProcess: (any RenderRunningProcess)?
        var stopIntent: StopIntent?
        var activeParser: BlenderProgressParser?
        var lastProgressBroadcastAt: Date = .distantPast
        var isProcessing = false
        var processingTask: Task<Void, Never>?
    }

    public let paths: AppPaths
    private let store: FilmStore
    private let executor: any RenderExecutor
    private let remoteExecutor: (any RenderExecutor)?
    private let snapshotProvider: (any SnapshotProviding)?
    private let scriptURLOverride: URL?
    private let logger: RotatingLogger
    private var callbacks: RenderQueueCallbacks?

    private var jobs: [RenderJob] = []
    /// One running job per lane: This Mac and, with a remote executor, Render PC.
    private var lanes: [RenderTarget: Lane] = [.thisMac: Lane(), .renderPC: Lane()]
    private var isStopped = false
    private var snapshotCache: [String: String] = [:]
    /// Jobs whose `onShotRendered` is being delivered; they no longer count as pending finals.
    private var deliveringJobIds: Set<UUID> = []
    /// Render PC jobs waiting for something on this Mac (their film's drive): not picked until then.
    private var heldUntil: [UUID: ContinuousClock.Instant] = [:]
    /// Held jobs whose hold was logged; the end of the hold is logged once too.
    private var holdLogged: Set<UUID> = []
    private let remoteHoldInterval: Duration

    public init(
        paths: AppPaths = .default,
        executor: any RenderExecutor = BlenderRenderExecutor(),
        snapshotProvider: (any SnapshotProviding)? = nil,
        scriptURLOverride: URL? = nil,
        callbacks: RenderQueueCallbacks? = nil,
        remoteExecutor: (any RenderExecutor)? = nil,
        remoteHoldInterval: Duration = .seconds(15)
    ) {
        self.remoteHoldInterval = remoteHoldInterval
        self.paths = paths
        self.store = FilmStore(paths: paths)
        self.executor = executor
        self.remoteExecutor = remoteExecutor
        self.snapshotProvider = snapshotProvider
        self.scriptURLOverride = scriptURLOverride
        self.logger = RotatingLogger(logsDir: paths.logsDir)
        self.callbacks = callbacks
    }

    public func setCallbacks(_ callbacks: RenderQueueCallbacks) {
        self.callbacks = callbacks
    }

    public var hasRemoteExecutor: Bool {
        remoteExecutor != nil
    }

    private var activeLanes: [RenderTarget] {
        remoteExecutor == nil ? [.thisMac] : [.thisMac, .renderPC]
    }

    // MARK: - Startup & Shutdown

    /// Loads persisted `jobs.json` and resets any `.running` job from a prior crash/quit back to `.queued`
    /// so it resumes cleanly (skipping already completed PNGs). A render PC job keeps its `remoteJobId`
    /// so it re-attaches to the job still running on the PC.
    ///
    /// Without a remote executor (the MCP's in-process hub, used while the app isn't running) render PC
    /// jobs are left exactly as they are, in memory and on disk: no lane here picks them, and the app
    /// re-attaches to them on its next launch.
    @discardableResult
    public func loadPersistedJobs(startProcessing: Bool = true) -> [RenderJob] {
        var loaded = store.loadJobs()
        var mutated = false
        for i in loaded.indices {
            if remoteExecutor == nil, loaded[i].target == .renderPC { continue }
            if loaded[i].status == .running {
                loaded[i].status = .queued
                loaded[i].startedAt = nil
                loaded[i].etaSeconds = nil
                loaded[i].stage = nil
                mutated = true
            }
        }
        jobs = loaded
        if mutated {
            persistJobs()
        }
        isStopped = false
        notifyJobsUpdated()
        if startProcessing {
            ensureProcessingLoops()
        }
        return jobs
    }

    public func start() {
        isStopped = false
        ensureProcessingLoops()
    }

    /// App quit: a Mac render pauses (it resumes from its frames on disk); a render PC job is let go
    /// and stays `.running` in `jobs.json` with its `remoteJobId`, still rendering on the PC.
    public func stop() {
        isStopped = true
        for lane in [RenderTarget.thisMac, .renderPC] {
            guard var state = lanes[lane] else { continue }
            if state.runningJobId != nil {
                if lane == .renderPC {
                    // A pause or cancel already under way finishes as asked.
                    if state.stopIntent == nil {
                        state.stopIntent = .detach
                        state.runningProcess?.detach()
                    }
                } else {
                    state.stopIntent = .pause
                    state.runningProcess?.terminate()
                }
            }
            state.processingTask?.cancel()
            state.processingTask = nil
            lanes[lane] = state
        }
    }

    // MARK: - Queries

    public func getJobs() -> [RenderJob] {
        jobs
    }

    public func getJob(id: UUID) -> RenderJob? {
        jobs.first { $0.id == id }
    }

    public func queueSummary() -> QueueSummary {
        QueueSummary(
            queued: jobs.filter { $0.status == .queued }.count,
            running: jobs.filter { $0.status == .running }.count,
            completed: jobs.filter { $0.status == .completed }.count,
            failed: jobs.filter { $0.status == .failed }.count
        )
    }

    /// Returns a clear user-facing banner message when a preview is queued behind a running final
    /// in the same lane.
    public var waitingOnFinalDescription: String? {
        for lane in activeLanes {
            guard let running = jobs.first(where: { $0.status == .running && $0.kind == .final && $0.target == lane }),
                  jobs.contains(where: { $0.status == .queued && $0.kind == .preview && $0.target == lane })
            else {
                continue
            }

            if let eta = running.etaSeconds, eta > 0 {
                let formatted = BlenderProgressParser.formatETAProse(eta)
                return "Preview waits for the final render of \(running.shotName) (\(formatted))"
            }
            return "Preview waits for the final render of \(running.shotName)"
        }
        return nil
    }

    /// The job a lane is running right now (tests use it to know a lane has let go of a job).
    func runningJobId(in lane: RenderTarget) -> UUID? {
        lanes[lane]?.runningJobId
    }

    // MARK: - Enqueue & Controls

    @discardableResult
    public func enqueue(_ newJobs: [RenderJob], autoStart: Bool = true) -> [RenderJob] {
        var result: [RenderJob] = []

        for var candidate in newJobs {
            // Without a remote executor everything renders on this Mac.
            if remoteExecutor == nil && candidate.target == .renderPC {
                candidate.target = .thisMac
            }

            // Avoid duplicate queued jobs for the exact same (filmId, shotId, kind). Without a remote
            // executor a saved render PC job is never merged into: it is left exactly as it is (the app
            // re-attaches to it), and the request becomes a new This Mac job.
            if let existingIdx = jobs.firstIndex(where: {
                $0.filmId == candidate.filmId &&
                $0.shotId == candidate.shotId &&
                $0.kind == candidate.kind &&
                $0.status == .queued &&
                !(remoteExecutor == nil && $0.target == .renderPC)
            }) {
                // A remote job renders the scene it was sent: a newer revision or snapshot can't use it.
                if jobs[existingIdx].remoteJobId != nil,
                   jobs[existingIdx].revision != candidate.revision
                    || jobs[existingIdx].snapshotPath != candidate.snapshotPath {
                    logger.log("\(jobs[existingIdx].shotName): newer scene queued; dropping its render PC job", category: "render")
                    dropRemoteJob(at: existingIdx)
                }
                var updated = jobs[existingIdx]
                updated.revision = candidate.revision
                updated.shotName = candidate.shotName
                updated.totalFrames = candidate.totalFrames
                updated.priority = candidate.priority
                updated.snapshotPath = candidate.snapshotPath
                // A job already submitted to the PC stays attached to it.
                if updated.remoteJobId == nil && updated.target != candidate.target {
                    updated.target = candidate.target
                    updated.notice = nil
                }
                jobs[existingIdx] = updated
                result.append(updated)
            } else {
                var inserted = candidate
                if inserted.logPath == nil {
                    inserted.logPath = paths.jobLogURL(jobId: inserted.id).path
                }
                jobs.append(inserted)
                result.append(inserted)
            }
        }

        persistJobs()
        notifyJobsUpdated()
        if autoStart && !isStopped {
            ensureProcessingLoops()
        }
        return result
    }

    /// Terminates a running final render cleanly, sets it to `.paused` (keeping completed PNGs for resume),
    /// and immediately lets queued previews in its lane run. The final paused is the one a preview waits
    /// behind (the lane `waitingOnFinalDescription` names); with no preview waiting, This Mac first.
    @discardableResult
    public func pauseRunningFinal() throws -> RenderJob {
        let waitingLanes = activeLanes.filter { lane in
            jobs.contains { $0.status == .queued && $0.kind == .preview && $0.target == lane }
        }
        for lane in waitingLanes + activeLanes {
            guard let runId = lanes[lane]?.runningJobId,
                  let idx = jobs.firstIndex(where: { $0.id == runId }),
                  jobs[idx].kind == .final,
                  jobs[idx].status == .running
            else {
                continue
            }
            return pauseRunning(idx: idx, lane: lane)
        }
        throw RenderQueueError.noRunningFinalToPause
    }

    /// The job's index, unless it can't be controlled here: a render PC job in a queue without a render
    /// PC lane is left exactly as it is (the app takes it over on its next launch).
    private func controllableIndex(id: UUID) throws -> Int {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else {
            throw RenderQueueError.jobNotFound(id)
        }
        if remoteExecutor == nil, jobs[idx].target == .renderPC {
            throw RenderQueueError.renderPCNeedsApp
        }
        return idx
    }

    /// Pauses a specific job (if it is running, pauses it cleanly in its lane; if queued, marks it paused).
    @discardableResult
    public func pauseJob(id: UUID) throws -> RenderJob {
        let idx = try controllableIndex(id: id)

        if jobs[idx].status == .running {
            guard let lane = lane(runningJobId: id) else {
                // Let go of at quit; it is re-attached on the next launch.
                return jobs[idx]
            }
            return pauseRunning(idx: idx, lane: lane)
        }

        if jobs[idx].status == .queued {
            jobs[idx].status = .paused
            jobs[idx].stage = nil
            dropRemoteJob(at: idx)
            let paused = jobs[idx]
            persistJobs()
            notifyJobsUpdated()
            return paused
        }

        return jobs[idx]
    }

    private func pauseRunning(idx: Int, lane: RenderTarget) -> RenderJob {
        lanes[lane, default: Lane()].stopIntent = .pause
        jobs[idx].status = .paused
        jobs[idx].etaSeconds = nil
        dropRemoteJob(at: idx)
        let pausedJob = jobs[idx]
        persistJobs()
        notifyJobsUpdated()

        lanes[lane]?.runningProcess?.terminate()
        logger.log("Paused \(pausedJob.kind.rawValue) render \(pausedJob.shotName) (\(pausedJob.id.uuidString))", category: "render")
        return pausedJob
    }

    @discardableResult
    public func resumeJob(id: UUID) throws -> RenderJob {
        let idx = try controllableIndex(id: id)
        let status = jobs[idx].status
        guard status == .paused || status == .failed || status == .cancelled else {
            throw RenderQueueError.jobCannotResume(id, status)
        }

        jobs[idx].status = .queued
        jobs[idx].errorMessage = nil
        jobs[idx].renderPCLogExcerpt = nil
        jobs[idx].notice = nil
        jobs[idx].stage = nil
        jobs[idx].finishedAt = nil
        jobs[idx].etaSeconds = nil
        let resumed = jobs[idx]
        persistJobs()
        notifyJobsUpdated()

        if !isStopped {
            ensureProcessingLoops()
        }
        logger.log("Resumed job \(resumed.shotName) (\(resumed.id.uuidString))", category: "render")
        return resumed
    }

    @discardableResult
    public func cancelJob(id: UUID) throws -> RenderJob {
        let idx = try controllableIndex(id: id)

        switch jobs[idx].status {
        case .running:
            let lane = lane(runningJobId: id)
            if let lane {
                lanes[lane, default: Lane()].stopIntent = .cancel
            }
            jobs[idx].status = .cancelled
            jobs[idx].etaSeconds = nil
            jobs[idx].stage = nil
            jobs[idx].finishedAt = Date()
            dropRemoteJob(at: idx)
            let cancelled = jobs[idx]
            persistJobs()
            notifyJobsUpdated()
            if let lane {
                lanes[lane]?.runningProcess?.terminate()
            }
            logger.log("Cancelled running job \(cancelled.shotName) (\(cancelled.id.uuidString))", category: "render")
            return cancelled

        case .queued, .paused:
            jobs[idx].status = .cancelled
            jobs[idx].etaSeconds = nil
            jobs[idx].stage = nil
            jobs[idx].finishedAt = Date()
            dropRemoteJob(at: idx)
            let cancelled = jobs[idx]
            persistJobs()
            notifyJobsUpdated()
            logger.log("Cancelled queued job \(cancelled.shotName) (\(cancelled.id.uuidString))", category: "render")
            return cancelled

        case .completed, .failed, .cancelled:
            return jobs[idx]
        }
    }

    /// "Render on this Mac instead": a render PC job that is queued, running, paused or failed is
    /// re-queued on this Mac. A running one is stopped first (the remote job is cancelled). Frames
    /// already on disk stay, so a final resumes from them.
    @discardableResult
    public func moveToThisMac(id: UUID) throws -> RenderJob {
        let idx = try controllableIndex(id: id)
        guard jobs[idx].target == .renderPC else {
            return jobs[idx]
        }
        let status = jobs[idx].status
        guard status == .queued || status == .running || status == .paused || status == .failed else {
            throw RenderQueueError.jobCannotResume(id, status)
        }

        let lane = lane(runningJobId: id)
        if let lane {
            lanes[lane, default: Lane()].stopIntent = .cancel
        }
        jobs[idx].status = .queued
        jobs[idx].target = .thisMac
        dropRemoteJob(at: idx)
        jobs[idx].stage = nil
        jobs[idx].notice = "Moved to this Mac."
        jobs[idx].errorMessage = nil
        jobs[idx].renderPCLogExcerpt = nil
        jobs[idx].startedAt = nil
        jobs[idx].finishedAt = nil
        jobs[idx].etaSeconds = nil
        let moved = jobs[idx]
        persistJobs()
        notifyJobsUpdated()

        if let lane {
            lanes[lane]?.runningProcess?.terminate()
        }
        logger.log("Moved \(moved.shotName) (\(moved.id.uuidString)) to this Mac", category: "render")
        if !isStopped {
            // A job still being stopped in the PC lane is picked up once that lane lets go of it.
            ensureProcessingLoop(.thisMac)
        }
        return moved
    }

    /// A PC job that ends by pause, cancel, failure or a move to this Mac forgets its Flamenco job, so
    /// Resume submits a new one for the missing frames (`remoteAttempt` is kept for the next attempt
    /// number). A lane running the job stops it through `terminate()`; for a job no lane runs, the remote
    /// executor is asked to cancel it. Only an app quit (`.detach`) keeps the id.
    private func dropRemoteJob(at idx: Int) {
        guard let remoteJobId = jobs[idx].remoteJobId else { return }
        let job = jobs[idx]
        jobs[idx].remoteJobId = nil
        heldUntil[job.id] = nil
        holdLogged.remove(job.id)
        guard lane(runningJobId: job.id) == nil else { return }
        cancelRemoteInBackground(id: remoteJobId, job: job)
    }

    /// Asks the remote executor (in the background) to cancel a render PC job no lane is following.
    private func cancelRemoteInBackground(id: String, job: RenderJob) {
        guard let remoteExecutor else { return }
        let callbacks = self.callbacks
        Task {
            let settings = await callbacks?.resolveSettings() ?? AppSettings()
            await remoteExecutor.cancelRemoteJob(id: id, job: job, settings: settings)
        }
    }

    // MARK: - Processing Loops (One Running Job per Lane)

    private func lane(runningJobId id: UUID) -> RenderTarget? {
        [RenderTarget.thisMac, .renderPC].first { lanes[$0]?.runningJobId == id }
    }

    private func ensureProcessingLoops() {
        for lane in activeLanes {
            ensureProcessingLoop(lane)
        }
    }

    private func ensureProcessingLoop(_ lane: RenderTarget) {
        guard !isStopped, lanes[lane]?.isProcessing != true else { return }
        guard pickNextQueuedJobId(in: lane) != nil else { return }

        lanes[lane, default: Lane()].isProcessing = true
        lanes[lane, default: Lane()].processingTask = Task { [weak self] in
            await self?.runProcessingLoop(lane)
        }
    }

    private func runProcessingLoop(_ lane: RenderTarget) async {
        while !Task.isCancelled && !isStopped {
            guard let nextId = pickNextQueuedJobId(in: lane) else {
                break
            }
            await executeJob(id: nextId, lane: lane)
            // A job may have changed lanes meanwhile (fallback, Render on this Mac instead).
            ensureProcessingLoops()
        }

        lanes[lane]?.isProcessing = false
        lanes[lane]?.processingTask = nil

        // Guard against a job being enqueued right as the loop exits.
        if !isStopped && !Task.isCancelled && pickNextQueuedJobId(in: lane) != nil {
            ensureProcessingLoop(lane)
        }
    }

    /// Scheduling policy (SPEC §9), per lane: queued previews always jump ahead of queued finals,
    /// without interrupting a currently running final. A job another lane is still holding is skipped,
    /// and so is a render PC job waiting for something on this Mac (`holdRemoteJob`).
    private func pickNextQueuedJobId(in lane: RenderTarget) -> UUID? {
        let held = Set(lanes.values.compactMap(\.runningJobId))
        let now = ContinuousClock.now
        let candidates = jobs.filter {
            $0.status == .queued && $0.target == lane && !held.contains($0.id) && !isHeld($0, now: now)
        }
        return (candidates.first { $0.kind == .preview } ?? candidates.first { $0.kind == .final })?.id
    }

    private func isHeld(_ job: RenderJob, now: ContinuousClock.Instant) -> Bool {
        guard job.remoteJobId != nil, let until = heldUntil[job.id] else { return false }
        return until > now
    }

    /// A local precondition failed (film or shot out of reach, no render script). A job that already has
    /// a job on the render PC must never be failed or cancelled for a local reason: it stays queued with
    /// its remote job, is held for a while, and is tried again. Any other job fails as before.
    /// A job that was paused, cancelled or moved meanwhile (during `await resolveFilm`) is left as it is.
    private func failOrHold(id: UUID, message: String, stage: String?) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }), jobs[idx].status == .queued else { return }
        guard jobs[idx].target == .renderPC, jobs[idx].remoteJobId != nil else {
            markFailed(id: id, message: message)
            return
        }
        heldUntil[id] = ContinuousClock.now + remoteHoldInterval
        if jobs[idx].stage != stage {
            jobs[idx].stage = stage
            notifyJobsUpdated()
        }
        if holdLogged.insert(id).inserted {
            logger.log("\(jobs[idx].shotName): \(message) Keeping its render PC job and trying again.", category: "render")
        }
        let interval = remoteHoldInterval
        Task { [weak self] in
            try? await Task.sleep(for: interval)
            await self?.holdEnded()
        }
    }

    private func holdEnded() {
        let now = ContinuousClock.now
        heldUntil = heldUntil.filter { $0.value > now }
        if !isStopped {
            ensureProcessingLoops()
        }
    }

    /// The render PC can't take the job: it renders on this Mac instead, unless it was cancelled,
    /// paused or moved while the PC was being checked.
    private func fallBackToThisMac(id: UUID, notice: String) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }),
              jobs[idx].status == .queued,
              jobs[idx].target == .renderPC,
              lane(runningJobId: id) == nil
        else {
            return
        }
        jobs[idx].target = .thisMac
        jobs[idx].notice = notice
        jobs[idx].stage = nil
        if jobs[idx].logPath == nil {
            jobs[idx].logPath = paths.jobLogURL(jobId: id).path
        }
        persistJobs()
        notifyJobsUpdated()
        logger.log("\(jobs[idx].shotName): \(notice)", category: "render")
        // The job's own log says it too (the Renders list's "Show Log").
        JobLogFile(url: jobs[idx].logPath.map { URL(fileURLWithPath: $0) }).append("[shotreview] \(notice)")
        ensureProcessingLoop(.thisMac)
    }

    private func executeJob(id: UUID, lane: RenderTarget) async {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        guard jobs[idx].status == .queued else { return }

        guard let callbacks else {
            failOrHold(id: id, message: "Render queue callbacks not configured.", stage: nil)
            return
        }

        var job = jobs[idx]
        guard let film = await callbacks.resolveFilm(job.filmId) else {
            failOrHold(id: id, message: "Film not found for job.", stage: RenderStage.waitingForDrive)
            return
        }
        guard let shot = film.shots.first(where: { $0.id == job.shotId }) else {
            failOrHold(id: id, message: "Shot '\(job.shotName)' not found in film.", stage: RenderStage.waitingForDrive)
            return
        }
        guard let scriptURL = scriptURLOverride ?? AppPaths.scriptURL(named: "render_shot.py") else {
            failOrHold(id: id, message: RenderQueueError.renderScriptNotFound.localizedDescription, stage: nil)
            return
        }
        if holdLogged.remove(id) != nil {
            logger.log("\(job.shotName): within reach again; its render PC job carries on.", category: "render")
        }

        let settings = await callbacks.resolveSettings()

        // Is the PC usable? Asked right before a PC job starts; never once it has been submitted.
        if lane == .renderPC,
           let remoteExecutor,
           jobs.first(where: { $0.id == id })?.remoteJobId == nil {
            let availability = await remoteExecutor.availability(job: job, settings: settings)
            if case .unavailable(let notice) = availability {
                fallBackToThisMac(id: id, notice: notice)
                return
            }
        }

        // Re-read: during the awaits `enqueue` may have merged a newer request (revision, snapshot)
        // into this queued job. Everything below is computed from this copy.
        guard let latest = jobs.first(where: { $0.id == id }), latest.status == .queued else { return }
        job = latest

        let outputDir = AppPaths.shotFramesDir(
            forMainBlendPath: film.mainBlendPath,
            shotId: shot.id,
            kind: job.kind,
            revision: job.revision
        )
        let logURL = job.logPath.map { URL(fileURLWithPath: $0) } ?? paths.jobLogURL(jobId: job.id)

        // Resolve source blend path: reuse batch snapshot if attached and present on disk,
        // else obtain one live Bridge snapshot per (film, blendPath, revision), else saved file on disk.
        let diskBlendPath = FilmStore.absoluteBlendPath(shot.blendFile, inFolder: film.folder)
        let snapshotCacheKey = "\(film.id.uuidString)|\(diskBlendPath)|\(job.revision)"
        var effectiveBlendPath = diskBlendPath
        var sourceSnapshotPath = job.snapshotPath

        if let precomputed = job.snapshotPath,
           !precomputed.isEmpty,
           FileManager.default.fileExists(atPath: precomputed) {
            effectiveBlendPath = precomputed
            snapshotCache[snapshotCacheKey] = precomputed
        } else if let cached = snapshotCache[snapshotCacheKey],
                  FileManager.default.fileExists(atPath: cached) {
            effectiveBlendPath = cached
        } else if let snapshotProvider {
            do {
                if let snapshotPath = try await snapshotProvider.snapshotIfOpen(
                    film: film,
                    blendPath: diskBlendPath,
                    revision: job.revision
                ) {
                    effectiveBlendPath = snapshotPath
                    snapshotCache[snapshotCacheKey] = snapshotPath
                    if let currentIdx = jobs.firstIndex(where: { $0.id == id }),
                       jobs[currentIdx].revision == job.revision,
                       jobs[currentIdx].snapshotPath == job.snapshotPath {
                        jobs[currentIdx].snapshotPath = snapshotPath
                        sourceSnapshotPath = snapshotPath
                    }
                }
            } catch {
                logger.log("Snapshot fallback to disk for \(shot.name): \(error.localizedDescription)", category: "render")
            }
        }

        // The awaits above let the user pause, cancel or move the job, or quit: only start it if it
        // is still queued for this lane and no other lane holds it. A newer request merged in during
        // the snapshot await leaves it queued; the loop picks it again with the new revision.
        guard let currentIdx = jobs.firstIndex(where: { $0.id == id }),
              jobs[currentIdx].status == .queued,
              jobs[currentIdx].target == lane,
              jobs[currentIdx].revision == job.revision,
              jobs[currentIdx].snapshotPath == sourceSnapshotPath,
              self.lane(runningJobId: id) == nil,
              !isStopped
        else {
            return
        }

        if job.kind == .final {
            let removedPlaceholders = Self.removeZeroBytePlaceholderPNGs(in: outputDir)
            if removedPlaceholders > 0 {
                logger.log(
                    "Removed \(removedPlaceholders) zero-byte placeholder PNG(s) before resuming \(shot.name)",
                    category: "render"
                )
            }
        }

        let existingPNGCount = job.kind == .final ? Self.completedPNGURLs(in: outputDir).count : 0
        let now = Date()

        lanes[lane, default: Lane()].runningJobId = id
        lanes[lane, default: Lane()].runningProcess = nil
        lanes[lane, default: Lane()].stopIntent = nil
        lanes[lane, default: Lane()].activeParser = BlenderProgressParser(
            totalFrames: shot.frameCount,
            initiallyCompletedFrames: existingPNGCount,
            startedAt: now
        )
        lanes[lane, default: Lane()].lastProgressBroadcastAt = .distantPast

        heldUntil[id] = nil
        jobs[currentIdx].status = .running
        jobs[currentIdx].stage = nil
        jobs[currentIdx].startedAt = now
        jobs[currentIdx].finishedAt = nil
        jobs[currentIdx].errorMessage = nil
        jobs[currentIdx].renderPCLogExcerpt = nil
        jobs[currentIdx].totalFrames = shot.frameCount
        jobs[currentIdx].completedFrames = existingPNGCount
        jobs[currentIdx].logPath = logURL.path
        persistJobs()
        notifyJobsUpdated()

        let config = RenderExecutionConfig(
            mode: job.kind,
            scene: shot.scene,
            camera: shot.camera,
            frameStart: shot.frameStart,
            frameEnd: shot.frameEnd,
            outputDir: outputDir.path,
            engine: film.previewSettings.engine,
            percent: film.previewSettings.percent,
            samples: film.previewSettings.samples,
            overrideSamples: nil
        )

        // The remote job the executor reported last (`.some(nil)`: it ended it); `nil` while it reported none.
        let reportedRemote = OSAllocatedUnfairLock<String??>(initialState: nil)
        let request = RenderExecutionRequest(
            job: jobs[currentIdx],
            film: film,
            shot: shot,
            blendPath: effectiveBlendPath,
            blenderPath: settings.blenderPath,
            scriptURL: scriptURL,
            useFactoryStartup: !film.renderWithUserAddons,
            priority: job.priority,
            config: config,
            logURL: logURL,
            settings: settings,
            onStage: { [weak self] stage in
                Task { await self?.applyStage(jobId: id, lane: lane, stage: stage) }
            },
            onRemoteJob: { [weak self] remoteJobId, attempt in
                // Recorded before the hop to the actor: a failure that arrives right after an "ended"
                // report must see it (see the catch below).
                reportedRemote.withLock { $0 = .some(remoteJobId) }
                Task { await self?.applyRemoteJob(jobId: id, lane: lane, remoteJobId: remoteJobId, attempt: attempt) }
            },
            onNotice: { [weak self] notice in
                Task { await self?.applyNotice(jobId: id, lane: lane, notice: notice) }
            }
        )
        let laneExecutor: any RenderExecutor = lane == .renderPC ? (remoteExecutor ?? executor) : executor

        logger.log("Starting \(job.kind.rawValue) render for \(shot.name) (rev \(job.revision)) on \(lane.displayName)", category: "render")

        do {
            try await laneExecutor.execute(
                request: request,
                onStarted: { [weak self] proc in
                    Task { await self?.registerRunningProcess(jobId: id, lane: lane, process: proc) }
                },
                onOutputLine: { [weak self] line in
                    Task { await self?.ingestOutputLine(jobId: id, lane: lane, line: line) }
                }
            )

            // If user paused, cancelled or moved the job, or quit, while the executor was finishing, honor that.
            if let intent = lanes[lane]?.stopIntent {
                finishStoppedJob(id: id, lane: lane, intent: intent)
                return
            }

            // Encode PNG sequence into `shot.mov` right beside the PNGs.
            let pngURLs = Self.completedPNGURLs(in: outputDir)
            guard !pngURLs.isEmpty else {
                throw RenderQueueError.noFramesProduced(outputDir.path)
            }

            let movURL = AppPaths.shotMovieURL(
                forMainBlendPath: film.mainBlendPath,
                shotId: shot.id,
                kind: job.kind,
                revision: job.revision
            )
            let codec: VideoCodec = job.kind == .final ? .proRes422HQ : .h264
            try await VideoEncoder.encodePNGSequence(
                pngURLs: pngURLs,
                outputURL: movURL,
                frameRate: film.frameRate,
                codec: codec
            )

            if let intent = lanes[lane]?.stopIntent {
                finishStoppedJob(id: id, lane: lane, intent: intent)
                return
            }

            var finalExportPath: String?
            if job.kind == .final {
                let latestFilm = await callbacks.resolveFilm(job.filmId) ?? film
                let latestShotName = latestFilm.shots.first(where: { $0.id == shot.id })?.name ?? shot.name
                let rendersDir = AppPaths.rendersDir(for: latestFilm)
                try FileManager.default.createDirectory(at: rendersDir, withIntermediateDirectories: true)
                let filmStem = AppPaths.filmFilenameStem(for: latestFilm)
                let safeShotName = AppPaths.sanitizedFilenameComponent(latestShotName)
                let deliveryURL = AppPaths.nextDeliveryURL(in: rendersDir, prefix: "\(filmStem)_\(safeShotName)")
                try FileManager.default.copyItem(at: movURL, to: deliveryURL)
                finalExportPath = deliveryURL.path
                logger.log("Delivered final shot \(latestShotName) -> \(deliveryURL.lastPathComponent)", category: "render")
            }

            // With two lanes, two finals of one film can finish together: the one that reports second
            // must not count the first (still `.running` while it reports) as pending.
            deliveringJobIds.insert(id)
            let hasOtherPendingFinals = jobs.contains { other in
                other.id != id &&
                other.filmId == film.id &&
                other.kind == .final &&
                !deliveringJobIds.contains(other.id) &&
                (other.status == .queued || other.status == .running || other.status == .paused)
            }

            await callbacks.onShotRendered(
                ShotRenderedEvent(
                    filmId: film.id,
                    shotId: shot.id,
                    kind: job.kind,
                    revision: job.revision,
                    outputMovPath: movURL.path,
                    finalExportPath: finalExportPath,
                    hasOtherPendingFinals: hasOtherPendingFinals,
                    jobCreatedAt: job.createdAt
                )
            )
            deliveringJobIds.remove(id)

            if let currentIdx = jobs.firstIndex(where: { $0.id == id }) {
                jobs[currentIdx].status = .completed
                jobs[currentIdx].completedFrames = max(jobs[currentIdx].totalFrames, pngURLs.count)
                jobs[currentIdx].etaSeconds = 0
                jobs[currentIdx].stage = nil
                jobs[currentIdx].finishedAt = Date()
                jobs[currentIdx].outputMovPath = movURL.path
                if let finalExportPath {
                    jobs[currentIdx].finalExportPath = finalExportPath
                }
            }

            clearRunningState(lane: lane)
            persistJobs()
            notifyJobsUpdated()

            logger.log("Completed \(job.kind.rawValue) render for \(shot.name) -> \(movURL.lastPathComponent)", category: "render")
        } catch {
            if let intent = lanes[lane]?.stopIntent {
                finishStoppedJob(id: id, lane: lane, intent: intent)
                return
            }
            // A failure must not leave a live job on the PC. The executor ends the remote job itself when
            // it fails after following it (it reports a nil id, or throws one of the errors it raises only
            // after ending it); otherwise the queue cancels whatever remote job the run still had.
            let lastReported = reportedRemote.withLock { $0 }
            let stillRemote: String? = switch lastReported {
            case .some(let reported): reported
            case .none: jobs.first(where: { $0.id == id })?.remoteJobId
            }
            let endedByExecutor: Bool = switch error {
            case RenderQueueError.remoteCancelled, RenderQueueError.remoteFramesMissing, RenderQueueError.renderPCFailed: true
            default: false
            }
            var logExcerpt: String?
            if case RenderQueueError.renderPCFailed(let excerpt) = error {
                logExcerpt = RenderJob.renderPCLogExcerpt(from: excerpt)
            }
            let jobBeforeFailure = jobs.first(where: { $0.id == id })
            markFailed(id: id, message: error.localizedDescription, renderPCLogExcerpt: logExcerpt)
            clearRunningState(lane: lane)
            if lane == .renderPC, !endedByExecutor, let stillRemote, let jobBeforeFailure, remoteExecutor != nil {
                logger.log("Cancelling render PC job \(stillRemote) left by a failed run", category: "render")
                cancelRemoteInBackground(id: stillRemote, job: jobBeforeFailure)
            }
        }
    }

    private func registerRunningProcess(jobId: UUID, lane: RenderTarget, process: any RenderRunningProcess) {
        guard lanes[lane]?.runningJobId == jobId else {
            // The lane already let go of this job. After a quit a render PC job keeps rendering.
            if lane == .renderPC && isStopped {
                process.detach()
            } else {
                process.terminate()
            }
            return
        }
        lanes[lane]?.runningProcess = process
        switch lanes[lane]?.stopIntent {
        case .detach:
            process.detach()
        case .pause, .cancel:
            process.terminate()
        case nil:
            break
        }
    }

    private func ingestOutputLine(jobId: UUID, lane: RenderTarget, line: String) {
        guard let state = lanes[lane], state.runningJobId == jobId, var parser = state.activeParser else { return }
        let update = parser.ingest(line: line)
        lanes[lane]?.activeParser = parser

        guard update.didChangeProgress,
              let idx = jobs.firstIndex(where: { $0.id == jobId }),
              jobs[idx].status == .running
        else {
            return
        }

        jobs[idx].completedFrames = update.snapshot.completedFrames
        jobs[idx].currentFrame = update.snapshot.currentFrame
        jobs[idx].etaSeconds = update.snapshot.etaSeconds

        // Progress ticks are only broadcast; `jobs.json` is written on status changes (P3). A job
        // that was running when the app quit is resumed from the frames already on disk, so the
        // frame counters don't need to be saved on every tick.
        let now = Date()
        if update.savedPath != nil || now.timeIntervalSince(state.lastProgressBroadcastAt) >= 0.25 {
            lanes[lane]?.lastProgressBroadcastAt = now
            notifyJobsUpdated()
        }
    }

    private func applyStage(jobId: UUID, lane: RenderTarget, stage: String?) {
        guard lanes[lane]?.runningJobId == jobId,
              let idx = jobs.firstIndex(where: { $0.id == jobId }),
              jobs[idx].status == .running,
              jobs[idx].stage != stage
        else {
            return
        }
        jobs[idx].stage = stage
        notifyJobsUpdated()
    }

    /// Saved right away so a job left running on the PC at quit re-attaches on the next launch.
    private func applyRemoteJob(jobId: UUID, lane: RenderTarget, remoteJobId: String?, attempt: Int) {
        guard lanes[lane]?.runningJobId == jobId,
              let idx = jobs.firstIndex(where: { $0.id == jobId }),
              jobs[idx].target == .renderPC
        else {
            return
        }
        // A job being paused or cancelled has dropped its remote job; a late report must not bring it back.
        if remoteJobId != nil, let intent = lanes[lane]?.stopIntent, intent != .detach {
            return
        }
        jobs[idx].remoteJobId = remoteJobId
        jobs[idx].remoteAttempt = attempt
        persistJobs()
        notifyJobsUpdated()
    }

    private func applyNotice(jobId: UUID, lane: RenderTarget, notice: String) {
        guard lanes[lane]?.runningJobId == jobId,
              let idx = jobs.firstIndex(where: { $0.id == jobId })
        else {
            return
        }
        jobs[idx].notice = notice
        notifyJobsUpdated()
    }

    private func finishStoppedJob(id: UUID, lane: RenderTarget, intent: StopIntent) {
        if let idx = jobs.firstIndex(where: { $0.id == id }) {
            switch intent {
            case .pause:
                if jobs[idx].status == .running || jobs[idx].status == .paused {
                    jobs[idx].status = .paused
                }
                jobs[idx].etaSeconds = nil
                jobs[idx].stage = nil
                dropRemoteJob(at: idx)
            case .cancel:
                if jobs[idx].status == .running || jobs[idx].status == .cancelled {
                    jobs[idx].status = .cancelled
                    jobs[idx].finishedAt = jobs[idx].finishedAt ?? Date()
                }
                jobs[idx].etaSeconds = nil
                jobs[idx].stage = nil
                dropRemoteJob(at: idx)
            case .detach:
                // Stays `.running` with its `remoteJobId`; `loadPersistedJobs` re-queues it to re-attach.
                break
            }
        }
        clearRunningState(lane: lane)
        persistJobs()
        notifyJobsUpdated()
    }

    private func markFailed(id: UUID, message: String, renderPCLogExcerpt: String? = nil) {
        if let idx = jobs.firstIndex(where: { $0.id == id }) {
            jobs[idx].status = .failed
            jobs[idx].etaSeconds = nil
            jobs[idx].stage = nil
            jobs[idx].finishedAt = Date()
            jobs[idx].errorMessage = message
            jobs[idx].renderPCLogExcerpt = renderPCLogExcerpt
            dropRemoteJob(at: idx)
            logger.log("Render job \(jobs[idx].shotName) failed: \(message)", category: "render")
        }
        persistJobs()
        notifyJobsUpdated()
    }

    private func clearRunningState(lane: RenderTarget) {
        lanes[lane]?.runningJobId = nil
        lanes[lane]?.runningProcess = nil
        lanes[lane]?.stopIntent = nil
        lanes[lane]?.activeParser = nil
    }

    /// How many times `jobs.json` was written (tests check it isn't written on progress ticks).
    private(set) var jobsSaveCount = 0

    private func persistJobs() {
        jobsSaveCount += 1
        try? store.saveJobs(jobs)
    }

    private func notifyJobsUpdated() {
        guard let callbacks else { return }
        let snapshotJobs = jobs
        let waiting = waitingOnFinalDescription
        Task {
            await callbacks.onJobsUpdated(snapshotJobs, waiting)
        }
    }

    /// Removes any 0-byte Blender placeholder PNGs left behind by an interrupted render so resumed
    /// renders re-render interrupted frames cleanly while preserving all completed frames.
    @discardableResult
    public static func removeZeroBytePlaceholderPNGs(in directory: URL) -> Int {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var removedCount = 0
        for url in items where url.pathExtension.lowercased() == "png" {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size == 0 {
                if (try? fm.removeItem(at: url)) != nil {
                    removedCount += 1
                }
            }
        }
        return removedCount
    }

    /// Returns all non-empty PNG files in `directory` sorted naturally by filename (`0001.png` ...).
    public static func completedPNGURLs(in directory: URL) -> [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return items
            .filter { url in
                guard url.pathExtension.lowercased() == "png" else { return false }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return size > 0
            }
            .sorted { lhs, rhs in
                lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
            }
    }
}
