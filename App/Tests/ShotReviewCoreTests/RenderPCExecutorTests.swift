import Foundation
import os
@testable import ShotReviewCore
import Testing

// The render PC executor: pack, submit, copy frames back, stop, re-attach, reconnect (Task 7).

// MARK: - Test doubles

/// A Flamenco Manager with scripted answers and a call log. Configure it before handing it out.
final class FakeFlamenco: FlamencoAPI, @unchecked Sendable {
    struct StatusChange: Equatable { let jobId, status, reason: String }

    // Checker answers.
    var versionError: (any Error)?
    /// The first this-many `version()` calls fail as unreachable (a first request right after launch).
    var versionFailures = 0
    var hangVersion = false
    var workerList: [FlamencoWorker] = []
    var types: [FlamencoJobType] = []
    var shaman = true
    var jobList: [FlamencoJob] = []
    // Executor answers; `jobPoll` gets the 1-based number of the `job(id:)` call.
    var jobPoll: @Sendable (Int) throws -> String = { _ in "completed" }
    var taskList: @Sendable (Int) -> [FlamencoTask] = { _ in [FlamencoTask(id: "t1", name: "render", status: "active")] }
    var logText: @Sendable (Int) -> String = { _ in "" }
    var setStatusError: (any Error)?
    /// The Manager accepts the job but its answer never arrives (the call hangs until cancelled).
    var submitHangs = false
    /// Whether `jobs()` lists the render jobs submitted so far (with `submittedStatus`).
    var listSubmitted = false
    var submittedStatus = "active"
    var jobsError: (any Error)?
    /// `jobs()` fails once a render job has been submitted (the network dropped during the POST).
    var jobsUnreachableAfterSubmit = false
    var submitError: (any Error)?
    /// Cleanup submissions fail with this (render submissions use `submitError`).
    var cleanupSubmitError: (any Error)?
    var deleteError: (any Error)?
    /// Metadata `job(id:)` answers with, per job id.
    var jobMetadata: [String: [String: String]] = [:]
    var onSubmit: @Sendable (FlamencoSubmission) -> Void = { _ in }

    private let lock = NSLock()
    private var log: [String] = []
    private var submitted: [FlamencoSubmission] = []
    private var changes: [StatusChange] = []
    private var deletedIds: [String] = []
    private var polls = 0

    var calls: [String] { lock.withLock { log } }
    var submissions: [FlamencoSubmission] { lock.withLock { submitted } }
    var statusChanges: [StatusChange] { lock.withLock { changes } }
    var deleted: [String] { lock.withLock { deletedIds } }
    var jobPolls: Int { lock.withLock { polls } }

    private func record(_ call: String) { lock.withLock { log.append(call) } }

    func version() async throws -> String {
        record("version")
        if hangVersion { try await Task.sleep(for: .seconds(3600)) }
        if let versionError { throw versionError }
        let failNow: Bool = lock.withLock {
            guard versionFailures > 0 else { return false }
            versionFailures -= 1
            return true
        }
        if failNow { throw FlamencoError.unreachable("Render PC not reachable.") }
        return "3.9.3"
    }
    func workers() async throws -> [FlamencoWorker] { record("workers"); return workerList }
    func jobTypes() async throws -> [FlamencoJobType] { record("jobTypes"); return types }
    func shamanEnabled() async throws -> Bool { record("shamanEnabled"); return shaman }
    func jobs() async throws -> [FlamencoJob] {
        record("jobs")
        if let jobsError { throw jobsError }
        if jobsUnreachableAfterSubmit, lock.withLock({ submitted.contains { $0.type == "shotreview-render" } }) {
            throw FlamencoError.unreachable("Render PC not reachable.")
        }
        guard listSubmitted else { return jobList }
        let ours: [FlamencoJob] = lock.withLock {
            submitted.enumerated().compactMap { index, job in
                job.type == "shotreview-render"
                    ? FlamencoJob(id: "job-\(index + 1)", name: job.name, status: submittedStatus, type: job.type,
                                  metadata: job.metadata, settings: job.settings.compactMapValues(\.text))
                    : nil
            }
        }
        return jobList + ours
    }

    func submit(_ job: FlamencoSubmission) async throws -> FlamencoJob {
        onSubmit(job)
        if let submitError, job.type == "shotreview-render" { throw submitError }
        if let cleanupSubmitError, job.type == "shotreview-cleanup" {
            record("submit failed \(job.type)")
            throw cleanupSubmitError
        }
        let id: String = lock.withLock {
            log.append("submit \(job.type)")
            submitted.append(job)
            return job.type == "shotreview-cleanup" ? "cleanup-\(submitted.count)" : "job-\(submitted.count)"
        }
        if submitHangs && job.type == "shotreview-render" { try await Task.sleep(for: .seconds(3600)) }
        return FlamencoJob(id: id, name: job.name, status: "queued", type: job.type, metadata: job.metadata)
    }

    func job(id: String) async throws -> FlamencoJob {
        let n: Int = lock.withLock {
            log.append("job \(id)")
            polls += 1
            return polls
        }
        return FlamencoJob(id: id, name: "x", status: try jobPoll(n), type: "shotreview-render", metadata: jobMetadata[id])
    }

    func tasks(jobId: String) async throws -> [FlamencoTask] {
        record("tasks \(jobId)")
        return taskList(jobPolls)
    }

    func logTail(taskId: String) async throws -> String {
        record("logTail \(taskId)")
        return logText(jobPolls)
    }

    func setStatus(jobId: String, status: String, reason: String) async throws {
        lock.withLock {
            log.append("setStatus \(jobId) \(status)")
            changes.append(StatusChange(jobId: jobId, status: status, reason: reason))
        }
        if let setStatusError { throw setStatusError }
    }

    func deleteJob(id: String) async throws {
        if let deleteError {
            record("delete failed \(id)")
            throw deleteError
        }
        lock.withLock {
            log.append("delete \(id)")
            deletedIds.append(id)
        }
    }
}

extension FlamencoSettingValue {
    /// The value when it is a string (what the Manager's job list gives back).
    var text: String? {
        if case .string(let value) = self { return value }
        return nil
    }
}

private final class FakePackProcess: RenderRunningProcess, @unchecked Sendable {
    private let stopped = AsyncStream<Void>.makeStream()
    func terminate() { stopped.continuation.yield(); stopped.continuation.finish() }
    func waitUntilTerminated() async { for await _ in stopped.stream { return } }
}

/// Packs instantly (or waits to be terminated), reporting scripted progress.
final class FakePacker: RenderPCPacking, @unchecked Sendable {
    var result = PackResult(checkoutPath: "shotreview/abc-x1", blendInCheckout: "Film/TestFilm.blend", missingFiles: [])
    var error: (any Error)?
    var waitForTerminate = false
    private let lock = NSLock()
    private var seen: [PackRequest] = []
    private var configText: String?

    var requests: [PackRequest] { lock.withLock { seen } }
    var sentConfig: String? { lock.withLock { configText } }

    func pack(
        _ request: PackRequest,
        onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> PackResult {
        let config = request.extras.first { $0.inCheckout == "_shotreview/config.json" }
            .flatMap { try? String(contentsOf: $0.local, encoding: .utf8) }
        lock.withLock {
            seen.append(request)
            configText = config
        }
        let process = FakePackProcess()
        onStarted(process)
        if waitForTerminate {
            await process.waitUntilTerminated()
            throw RenderQueueError.uploadInterrupted
        }
        for done: Int64 in [0, 50, 100] { onProgress(done, 100) }
        if let error { throw error }
        return result
    }
}

/// A share whose listing hangs until the test lets it go (the network dropped mid-listing).
private final class HangingShare: RenderPCShareAccess, @unchecked Sendable {
    private let gate = DispatchSemaphore(value: 0)
    func listPNGs(in folder: URL, shareRoot: URL) throws -> [String: Int64]? {
        gate.wait()
        return [:]
    }
    func copy(_ source: URL, to destination: URL) throws {}
    func release() { for _ in 0..<16 { gate.signal() } }
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _stages: [String?] = []
    private var _notices: [String] = []
    private var _remoteJobs: [String] = []
    private var _lines: [String] = []
    private var _handle: (any RenderRunningProcess)?

    var stages: [String?] { lock.withLock { _stages } }
    var notices: [String] { lock.withLock { _notices } }
    var remoteJobs: [String] { lock.withLock { _remoteJobs } }
    var lines: [String] { lock.withLock { _lines } }
    var handle: (any RenderRunningProcess)? { lock.withLock { _handle } }

    func stage(_ s: String?) { lock.withLock { _stages.append(s) } }
    func notice(_ s: String) { lock.withLock { _notices.append(s) } }
    func remoteJob(_ id: String?, _ attempt: Int) { lock.withLock { _remoteJobs.append("\(id ?? "nil")@\(attempt)") } }
    func line(_ s: String) { lock.withLock { _lines.append(s) } }
    func started(_ p: any RenderRunningProcess) { lock.withLock { _handle = p } }

    var savedLines: [String] { lines.filter { $0.hasPrefix("Saved:") } }
}

// MARK: - Fixture

private struct PCFixture {
    let root: URL
    let share: URL
    let localDir: URL
    let film: Film
    let shot: Shot
    let jobId = UUID()
    let fake = FakeFlamenco()
    let packer = FakePacker()
    let recorder = Recorder()

    init(frames: ClosedRange<Int> = 1...3, addons: Bool = false) throws {
        let fm = FileManager.default
        root = fm.temporaryDirectory.appendingPathComponent("shotreview-pc-\(UUID().uuidString)", isDirectory: true)
        share = root.appendingPathComponent("Share", isDirectory: true)
        localDir = root.appendingPathComponent("Frames", isDirectory: true)
        let filmDir = root.appendingPathComponent("Film", isDirectory: true)
        try fm.createDirectory(at: share, withIntermediateDirectories: true)
        try fm.createDirectory(at: filmDir, withIntermediateDirectories: true)
        shot = Shot(name: "sh010", order: 1, blendFile: "TestFilm.blend", scene: "Scene", camera: "Cam",
                    frameStart: frames.lowerBound, frameEnd: frames.upperBound)
        var film = Film(name: "TestFilm", mainBlendPath: filmDir.appendingPathComponent("TestFilm.blend").path,
                        folder: filmDir.path, resolution: Resolution(width: 32, height: 18), shots: [shot])
        film.renderWithUserAddons = addons
        self.film = film
        // The checkout Shaman gives this job, with the suffix it may add.
        packer.result = PackResult(
            checkoutPath: "shotreview/\(jobId.uuidString.lowercased())-x1", blendInCheckout: "Film/TestFilm.blend", missingFiles: []
        )
    }

    var uuid: String { jobId.uuidString.lowercased() }

    /// How long a completed job's missing frames are looked for (180 s in the app).
    static let missingFramesGrace: Duration = .seconds(1)

    var paths: AppPaths { AppPaths(appSupportDir: root.appendingPathComponent("AppSupport", isDirectory: true)) }

    func executor(
        listTimeout: Duration = .seconds(3),
        share access: any RenderPCShareAccess = FileShareAccess(requireMountPoint: false),
        mounter: any ShareMounting = AlwaysMounted(),
        blenderVersion: @escaping @Sendable (String) -> String? = { _ in "5.3.0" },
        missingFramesGrace: Duration = PCFixture.missingFramesGrace,
        failedNameBackoff: Duration = .milliseconds(20),
        truncatedNameBackoff: Duration = .milliseconds(10),
        pollInterval: Duration = .milliseconds(2),
        reconnectDelay: Duration = .milliseconds(5)
    ) -> FlamencoRenderExecutor {
        let fake = self.fake
        return FlamencoRenderExecutor(
            packer: packer,
            checker: RenderPCChecker(makeClient: { _ in fake }, mounter: mounter),
            pollInterval: pollInterval,
            listTimeout: listTimeout,
            reconnectDelay: reconnectDelay,
            maxReconnectDelay: max(.milliseconds(20), reconnectDelay * 4),
            share: access,
            blenderVersion: blenderVersion,
            paths: paths,
            missingFramesGrace: missingFramesGrace,
            failedNameBackoff: failedNameBackoff,
            truncatedNameBackoff: truncatedNameBackoff
        )
    }

    func request(_ kind: RenderJobKind = .final, remoteJobId: String? = nil, remoteAttempt: Int = 0) -> RenderExecutionRequest {
        let job = RenderJob(id: jobId, filmId: film.id, shotId: shot.id, shotName: shot.name, kind: kind, revision: 2,
                            totalFrames: shot.frameCount, target: .renderPC, remoteJobId: remoteJobId, remoteAttempt: remoteAttempt)
        let config = RenderExecutionConfig(mode: kind, scene: "Scene", camera: "Cam", frameStart: shot.frameStart,
                                           frameEnd: shot.frameEnd, outputDir: localDir.path, engine: .eevee,
                                           percent: 50, samples: 16)
        var settings = AppSettings()
        settings.renderPC.sharePath = share.path
        let recorder = self.recorder
        return RenderExecutionRequest(
            job: job, film: film, shot: shot, blendPath: film.mainBlendPath, blenderPath: "/Blender",
            scriptURL: root.appendingPathComponent("render_shot.py"), useFactoryStartup: !film.renderWithUserAddons,
            priority: .background, config: config, logURL: root.appendingPathComponent("job.log"), settings: settings,
            onStage: { recorder.stage($0) },
            onRemoteJob: { recorder.remoteJob($0, $1) },
            onNotice: { recorder.notice($0) }
        )
    }

    /// Runs `execute` with a time limit: a run that never ends fails the test instead of hanging it.
    func run(
        _ request: RenderExecutionRequest, _ executor: FlamencoRenderExecutor? = nil, within limit: Duration = .seconds(10)
    ) async throws {
        let recorder = self.recorder
        let executor = executor ?? self.executor()
        let task = Task {
            try await executor.execute(
                request: request,
                onStarted: { recorder.started($0) },
                onOutputLine: { recorder.line($0) }
            )
        }
        // Cancelling the caller (an app quit in a test) cancels the run too.
        let bounded = await withTaskCancellationHandler {
            await outcome(of: task, within: limit)
        } onCancel: {
            task.cancel()
        }
        guard let result = bounded else {
            Issue.record("execute didn't finish within \(limit)")
            throw RunTimedOut()
        }
        try result.get()
    }

    func remoteFolder(attempt: Int) -> URL {
        share.appendingPathComponent("shotreview/\(uuid)-\(attempt)", isDirectory: true)
    }

    /// A real PNG, or its first `bytes` bytes (a frame still being written).
    func writeRemote(_ frame: Int, attempt: Int = 1, bytes: Int? = nil) {
        let folder = remoteFolder(attempt: attempt)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = bytes.map { minimalPNG.prefix($0) } ?? minimalPNG
        try? data.write(to: folder.appendingPathComponent(String(format: "%04d.png", frame)))
    }

    var pendingCancelsFile: URL { paths.appSupportDir.appendingPathComponent("render-pc-pending-cancels.json") }

    func writeLocal(_ frame: Int, bytes: Int = 10) {
        try? FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try? Data(repeating: 1, count: bytes).write(to: localDir.appendingPathComponent(String(format: "%04d.png", frame)))
    }

    func hasLocal(_ frame: Int) -> Bool {
        let url = localDir.appendingPathComponent(String(format: "%04d.png", frame))
        return ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

/// A complete 1×1 PNG.
private let minimalPNG = Data([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01,
    0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00, 0x0B, 0x49, 0x44, 0x41,
    0x54, 0x78, 0x9C, 0x63, 0x60, 0x00, 0x02, 0x00, 0x00, 0x05, 0x00, 0x01, 0x7A, 0x5E, 0xAB, 0x3F, 0x00, 0x00, 0x00, 0x00,
    0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
])

private struct RunTimedOut: Error {}

/// A share whose listing runs `hook` first (to stop a job mid-copy-pass).
private struct HookedShare: RenderPCShareAccess {
    let hook: @Sendable () -> Void
    func listPNGs(in folder: URL, shareRoot: URL) throws -> [String: Int64]? {
        hook()
        return try FileShareAccess(requireMountPoint: false).listPNGs(in: folder, shareRoot: shareRoot)
    }
    func copy(_ source: URL, to destination: URL) throws {
        try FileShareAccess(requireMountPoint: false).copy(source, to: destination)
    }
}

/// A share whose listing the test controls (it can lag far behind Flamenco, as macOS's SMB listing cache does).
/// It fails the test (records a violation) when a name is opened that the listing of that same pass didn't show,
/// and it can refuse to open chosen names ("No such file", as a poisoned name does). It records every open with
/// its time, and the folder watches it was asked for.
private final class LaggingShare: RenderPCShareAccess, @unchecked Sendable {
    private let lock = NSLock()
    private var shown: [String] = []
    private var lastListing: Set<String> = []
    private var opens: [(name: String, at: ContinuousClock.Instant)] = []
    private var violationList: [String] = []
    private var refused: Set<String>
    private var listings = 0
    /// Called with the 1-based number of each listing; returns the names it shows (nil: no folder yet).
    let listingAt: @Sendable (Int) -> [String]?
    private var watchStarts = 0
    private var watchCancels = 0
    private var watchedUnlisted = false
    private var onChange: (@Sendable () -> Void)?

    /// Whether the share is mounted right now (false: listings throw `ShareMissing`, as for an unmounted share).
    let mounted: @Sendable () -> Bool

    /// Names whose copy is a PNG cut short (a bad frame that never changes).
    let truncating: Set<String>

    init(refusing: Set<String> = [], truncating: Set<String> = [], mounted: @escaping @Sendable () -> Bool = { true },
         listingAt: @escaping @Sendable (Int) -> [String]?) {
        self.refused = refusing
        self.truncating = truncating
        self.mounted = mounted
        self.listingAt = listingAt
    }

    var violations: [String] { lock.withLock { violationList } }
    var openTimes: [(name: String, at: ContinuousClock.Instant)] { lock.withLock { opens } }
    var listingCount: Int { lock.withLock { listings } }
    var watches: (started: Int, cancelled: Int) { lock.withLock { (watchStarts, watchCancels) } }
    /// A watch was asked for before any listing showed the folder.
    var watchedBeforeListed: Bool { lock.withLock { watchedUnlisted } }

    func fireChange() {
        let callback = lock.withLock { onChange }
        callback?()
    }

    func listPNGs(in folder: URL, shareRoot: URL) throws -> [String: Int64]? {
        guard mounted() else { throw FileShareAccess.ShareMissing() }
        let n = lock.withLock { () -> Int in listings += 1; return listings }
        guard let names = listingAt(n) else {
            lock.withLock { lastListing = [] }
            return nil
        }
        lock.withLock { lastListing = Set(names) }
        return Dictionary(uniqueKeysWithValues: names.map { ($0, Int64(minimalPNG.count)) })
    }

    func copy(_ source: URL, to destination: URL) throws {
        let name = source.lastPathComponent
        let refuse: Bool = lock.withLock {
            opens.append((name, .now))
            if !lastListing.contains(name) { violationList.append(name) }
            return refused.contains(name)
        }
        if refuse { throw CocoaError(.fileReadNoSuchFile) }
        try (truncating.contains(name) ? minimalPNG.prefix(30) : minimalPNG).write(to: destination)
    }

    func watch(folder: URL, onChange: @escaping @Sendable () -> Void) -> (any ShareWatch)? {
        lock.withLock {
            watchStarts += 1
            if lastListing.isEmpty { watchedUnlisted = true }
            self.onChange = onChange
        }
        return CallbackWatch { [weak self] in self?.lock.withLock { self?.watchCancels += 1 } }
    }
}

private final class CallbackWatch: ShareWatch, @unchecked Sendable {
    let onCancel: () -> Void
    init(onCancel: @escaping () -> Void) { self.onCancel = onCancel }
    func cancel() { onCancel() }
}

/// Wall time since the first time it is asked (so a test's phases start when the follow does).
private final class Timeline: @unchecked Sendable {
    private let lock = NSLock()
    private var start: ContinuousClock.Instant?
    var elapsed: Duration {
        lock.withLock {
            let now = ContinuousClock.now
            if start == nil { start = now }
            return start!.duration(to: now)
        }
    }
}

private func frameNames(_ frames: ClosedRange<Int>) -> [String] {
    frames.map { String(format: "%04d.png", $0) }
}

private struct AlwaysMounted: ShareMounting {
    func ensureMounted(sharePath: String, shareURL: String) async -> Bool { true }
}

/// Waits for a condition (never a fixed sleep); false when it didn't happen in time.
private func eventually(_ timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

/// The task's result, or nil when it didn't finish within `limit` (then it is cancelled): a broken stop
/// fails the test instead of hanging it.
private func outcome<T: Sendable>(of task: Task<T, any Error>, within limit: Duration = .seconds(5)) async -> Result<T, any Error>? {
    let box = OSAllocatedUnfairLock<Result<T, any Error>?>(initialState: nil)
    Task {
        let result = await task.result
        box.withLock { $0 = result }
    }
    guard await eventually(limit, { box.withLock { $0 != nil } }) else {
        task.cancel()
        return nil
    }
    return box.withLock { $0 }
}

private func isCancellation<T>(_ result: Result<T, any Error>?) -> Bool {
    if case .failure(let error)? = result { return error is CancellationError }
    return false
}

private final class CountingMounter: ShareMounting, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var calls: Int { lock.withLock { count } }
    func ensureMounted(sharePath: String, shareURL: String) async -> Bool {
        lock.withLock { count += 1 }
        return false
    }
}

/// The description of the error `body` threw (nil when it didn't throw).
private func failure(_ body: () async throws -> Void) async -> String? {
    do {
        try await body()
        return nil
    } catch {
        return error.localizedDescription
    }
}

/// The error `body` threw (nil when it didn't throw).
private func thrownError(_ body: () async throws -> Void) async -> (any Error)? {
    do {
        try await body()
        return nil
    } catch {
        return error
    }
}

/// The render PC log excerpt a failure carries, if it is one.
private func renderPCExcerpt(_ error: any Error) -> String? {
    if case RenderQueueError.renderPCFailed(let excerpt) = error { return excerpt }
    return nil
}

private func expectTidied(_ f: PCFixture, remoteId: String, attempt: Int) {
    #expect(f.fake.deleted.contains(remoteId))
    let cleanup = f.fake.submissions.last
    #expect(cleanup?.type == "shotreview-cleanup")
    #expect(cleanup?.priority == 80)
    #expect(cleanup?.settings == ["renders_root": .string("D:/Flamenco/renders"), "folder": .string("\(f.uuid)-\(attempt)")])
    #expect(cleanup?.metadata["submitter"] == "shot-review")
    let calls = f.fake.calls
    if let delete = calls.firstIndex(of: "delete \(remoteId)"), let submit = calls.lastIndex(of: "submit shotreview-cleanup") {
        #expect(delete < submit)
    }
}

// MARK: - Tests

@Suite("Render PC executor")
struct RenderPCExecutorTests {
    @Test func freshFinalPacksSubmitsCopiesAndTidies() async throws {
        let f = try PCFixture(frames: 1...3)
        defer { f.cleanup() }
        f.fake.jobPoll = { n in
            if n == 1 { for frame in 1...3 { f.writeRemote(frame) } }
            return n < 3 ? "active" : "completed"
        }

        try await f.run(f.request(.final))

        let pack = try #require(f.packer.requests.first)
        #expect(pack.checkoutName == "shotreview/\(f.uuid)")
        #expect(pack.managerURL == "http://render-pc:8080")
        #expect(pack.blendPath == f.film.mainBlendPath)
        #expect(pack.projectFolder == f.film.folder)
        #expect(pack.extras.map(\.inCheckout) == ["_shotreview/render_shot.py", "_shotreview/config.json"])
        #expect(pack.extras.first?.local == f.root.appendingPathComponent("render_shot.py"))
        let sent = try JSONDecoder().decode(RenderExecutionConfig.self, from: Data(try #require(f.packer.sentConfig).utf8))
        #expect(sent.expectBlender == "5.3.0")
        #expect(sent.frameStart == 1 && sent.frameEnd == 3)

        let job = try #require(f.fake.submissions.first)
        #expect(job.name == "Shot Review · TestFilm · sh010 · final r2")
        #expect(job.type == "shotreview-render")
        #expect(job.priority == 80)
        #expect(job.shamanCheckoutId == "shotreview/\(f.uuid)-x1")
        #expect(job.settings == [
            "blendfile": .string("{jobs}/shotreview/\(f.uuid)-x1/Film/TestFilm.blend"),
            "script": .string("{jobs}/shotreview/\(f.uuid)-x1/_shotreview/render_shot.py"),
            "config": .string("{jobs}/shotreview/\(f.uuid)-x1/_shotreview/config.json"),
            "output_dir": .string("D:/Flamenco/renders/shotreview/\(f.uuid)-1"),
            "frames": .string("1-3"),
            "factory_startup": .bool(true),
            "script_version": .int(1),
        ])
        #expect(job.metadata == [
            "submitter": "shot-review", "film": "TestFilm", "shot": "sh010", "kind": "final",
            "revision": "2", "shotreview_job": f.uuid, "attempt": "1",
        ])
        #expect(f.recorder.remoteJobs == ["nil@1", "job-1@1", "nil@1"])
        #expect(f.recorder.stages.first == "Sending scene 0%")
        #expect(f.recorder.stages.contains("Sending scene 50%"))
        #expect(f.recorder.stages.contains("Sending scene 100%"))

        #expect((1...3).allSatisfy(f.hasLocal))
        #expect(f.recorder.savedLines == (1...3).map {
            "Saved: '\(f.localDir.appendingPathComponent(String(format: "%04d.png", $0)).path)'"
        })
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: f.localDir.path).filter { $0.hasSuffix(".part") }
        #expect(leftovers.isEmpty)
        expectTidied(f, remoteId: "job-1", attempt: 1)
        #expect(f.fake.statusChanges.isEmpty)
    }

    @Test func progressCountsFramesThatReachedTheMac() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        let midway = OSAllocatedUnfairLock<Int?>(initialState: nil)
        let recorder = f.recorder
        f.fake.logText = { _ in "pid=42 > Fra:1 Mem:1M\npid=42 > Saved: 'D:/x/0001.png'\npid=42 > Fra:2 Mem:1M\n" }
        f.fake.jobPoll = { n in
            switch n {
            case 1: f.writeRemote(1)
            case 3:
                var parser = BlenderProgressParser(totalFrames: 2)
                for line in recorder.lines { parser.ingest(line: line) }
                let completed = parser.snapshot.completedFrames
                midway.withLock { $0 = completed }
                f.writeRemote(2)
            default: break
            }
            return n < 4 ? "active" : "completed"
        }

        try await f.run(f.request(.preview))

        // The PC rendered (and logged) frame 1 before poll 3, but only one frame was on the Mac then.
        #expect(midway.withLock { $0 } == 1)
        var parser = BlenderProgressParser(totalFrames: 2)
        f.recorder.lines.forEach { parser.ingest(line: $0) }
        #expect(parser.snapshot.completedFrames == 2)
        #expect(f.recorder.lines.filter { $0 == "Fra:1 Mem:1M" }.count == 1)
        #expect(!f.recorder.lines.contains { $0.contains("D:/x") })
        #expect(f.recorder.savedLines.allSatisfy { $0.contains(f.localDir.path) })
    }

    @Test func halfWrittenFrameIsNotCopiedUntilStable() async throws {
        let f = try PCFixture(frames: 1...1)
        defer { f.cleanup() }
        let checks = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        f.fake.jobPoll = { n in
            switch n {
            case 1: f.writeRemote(1, bytes: 30)
            case 2:
                checks.withLock { $0.append(f.hasLocal(1)) }
                f.writeRemote(1)  // finished writing
            case 3: checks.withLock { $0.append(f.hasLocal(1)) }  // same size as at poll 2 now
            case 4: checks.withLock { $0.append(f.hasLocal(1)) }
            default: break
            }
            return n < 5 ? "active" : "completed"
        }

        try await f.run(f.request(.final))

        #expect(checks.withLock { $0 } == [false, false, true])
        let copied = try Data(contentsOf: f.localDir.appendingPathComponent("0001.png"))
        #expect(copied == minimalPNG)
    }

    @Test func resumeRequestsOnlyMissingFrames() async throws {
        let f = try PCFixture(frames: 1...6)
        defer { f.cleanup() }
        for frame in [1, 2, 4] { f.writeLocal(frame) }
        f.writeLocal(5, bytes: 0)  // a placeholder counts as missing
        f.fake.jobPoll = { n in
            if n == 1 { for frame in [3, 5, 6] { f.writeRemote(frame, attempt: 3) } }
            return n < 2 ? "active" : "completed"
        }

        try await f.run(f.request(.final, remoteAttempt: 2))

        let job = try #require(f.fake.submissions.first)
        #expect(job.settings["frames"] == .string("3,5-6"))
        #expect(job.settings["output_dir"] == .string("D:/Flamenco/renders/shotreview/\(f.uuid)-3"))
        #expect(f.recorder.remoteJobs == ["nil@3", "job-1@3", "nil@3"])
        #expect((1...6).allSatisfy(f.hasLocal))
        #expect(f.recorder.savedLines.count == 3)
        expectTidied(f, remoteId: "job-1", attempt: 3)
    }

    @Test func nothingMissingSkipsThePC() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        f.writeLocal(1)
        f.writeLocal(2)

        try await f.run(f.request(.final))

        #expect(f.packer.requests.isEmpty)
        #expect(f.fake.calls.isEmpty)
        #expect(f.recorder.remoteJobs.isEmpty)
    }

    @Test func reattachSkipsPackAndSubmit() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        f.writeRemote(1, attempt: 2)
        f.writeRemote(2, attempt: 2)
        f.fake.jobPoll = { _ in "completed" }

        try await f.run(f.request(.final, remoteJobId: "job-7", remoteAttempt: 2))

        #expect(f.packer.requests.isEmpty)
        #expect(f.fake.submissions.map(\.type) == ["shotreview-cleanup"])
        #expect(f.recorder.remoteJobs == ["nil@2"])
        #expect(f.recorder.handle != nil)
        #expect(f.hasLocal(1) && f.hasLocal(2))
        expectTidied(f, remoteId: "job-7", attempt: 2)
    }

    @Test func remoteCancelElsewhereThrowsRemoteCancelled() async throws {
        // Cancelled by someone on the PC while rendering.
        let cancelled = try PCFixture(frames: 1...2)
        defer { cancelled.cleanup() }
        cancelled.fake.jobPoll = { n in n < 2 ? "active" : "canceled" }
        #expect(await failure { try await cancelled.run(cancelled.request(.final)) } == RenderQueueError.remoteCancelled.localizedDescription)
        #expect(cancelled.fake.statusChanges.isEmpty)
        expectTidied(cancelled, remoteId: "job-1", attempt: 1)

        // Gone (deleted) when re-attaching.
        let gone = try PCFixture(frames: 1...2)
        defer { gone.cleanup() }
        gone.fake.jobPoll = { _ in throw FlamencoError.notFound }
        #expect(await failure { try await gone.run(gone.request(.final, remoteJobId: "job-5", remoteAttempt: 1)) }
            == RenderQueueError.remoteCancelled.localizedDescription)
        #expect(gone.fake.submissions.map(\.type) == ["shotreview-cleanup"])
    }

    @Test func completedRemoteJobWithMissingFramesFails() async throws {
        let f = try PCFixture(frames: 1...3)
        defer { f.cleanup() }
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1); f.writeRemote(2) }
            return "completed"
        }

        let started = ContinuousClock.now
        #expect(await failure { try await f.run(f.request(.final)) } == RenderQueueError.remoteFramesMissing(1).localizedDescription)
        // It kept looking for the whole grace (90 s in the app) before deciding.
        #expect(started.duration(to: .now) >= PCFixture.missingFramesGrace)
        #expect(f.hasLocal(1) && f.hasLocal(2) && !f.hasLocal(3))
        // The Flamenco job goes, but the frames folder stays: it holds the only copy of what rendered.
        #expect(f.fake.deleted.contains("job-1"))
        #expect(!f.fake.submissions.contains { $0.type == "shotreview-cleanup" })
        // It looked again before deciding.
        #expect(f.fake.jobPolls > 1)
    }

    @Test func uploadFailureIsResumable() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        f.packer.error = RenderQueueError.uploadInterrupted
        #expect(await failure { try await f.run(f.request(.final)) } == RenderQueueError.uploadInterrupted.localizedDescription)
        #expect(f.fake.submissions.isEmpty)
        #expect(f.recorder.remoteJobs.isEmpty)

        // Resume: the same job packs again (Shaman keeps what arrived) and submits.
        f.packer.error = nil
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1); f.writeRemote(2) }
            return "completed"
        }
        try await f.run(f.request(.final))
        #expect(f.packer.requests.count == 2)
        #expect(f.recorder.remoteJobs == ["nil@1", "job-1@1", "nil@1"])
    }

    @Test func packHelperOutputIsParsed() async throws {
        let lines = [
            "Blender 5.3.0 (hash abc)",
            "[shotreview] trace 12 4096",
            "[shotreview] missing /Users/me/tex/wood.png",
            "[shotreview] upload 1024/4096",
            "[shotreview] checkout shotreview/abc-x1",
            "[shotreview] blend Film/TestFilm.blend",
        ]
        #expect(PackLine.parse(lines[0]) == nil)
        #expect(PackLine.parse(lines[1]) == .trace(files: 12, bytes: 4096))
        #expect(PackLine.parse(lines[3]) == .upload(done: 1024, total: 4096))
        var ok = PackOutcome()
        lines.forEach { ok.ingest($0) }
        #expect(try ok.result(exitCode: 0, stopped: false) == PackResult(
            checkoutPath: "shotreview/abc-x1", blendInCheckout: "Film/TestFilm.blend",
            missingFiles: ["/Users/me/tex/wood.png"]))

        var offline = PackOutcome()
        offline.ingest("[shotreview] error: Can't reach the render PC (timed out)")
        #expect(await failure { _ = try offline.result(exitCode: 1, stopped: false) }
            == RenderQueueError.uploadInterrupted.localizedDescription)

        var broken = PackOutcome()
        broken.ingest("[shotreview] error: Can't find the scene file /x.blend")
        #expect(await failure { _ = try broken.result(exitCode: 1, stopped: false) }
            == RenderQueueError.blenderExited(code: 1, detail: "Can't find the scene file /x.blend").localizedDescription)

        // A stopped helper never counts as packed, even after printing its checkout.
        #expect(await failure { _ = try ok.result(exitCode: 15, stopped: true) }
            == RenderQueueError.uploadInterrupted.localizedDescription)

        let request = PackRequest(
            blendPath: "/Films/My Film/shot.blend", projectFolder: "/Films/My Film", managerURL: "http://render-pc:8080",
            checkoutName: "shotreview/abc", extras: [(local: URL(fileURLWithPath: "/tmp/c.json"), inCheckout: "_shotreview/config.json")],
            blenderPath: "/Blender"
        )
        let args = BlenderPackRunner.arguments(
            for: request, script: URL(fileURLWithPath: "/Tools/pack_for_render_pc.py"),
            wheel: URL(fileURLWithPath: "/Tools/vendor/bat.whl"), hashCache: URL(fileURLWithPath: "/AS/cache.json")
        )
        #expect(args == [
            "-b", "--factory-startup", "--python", "/Tools/pack_for_render_pc.py", "--",
            "--blend", "/Films/My Film/shot.blend", "--project", "/Films/My Film",
            "--manager", "http://render-pc:8080", "--checkout", "shotreview/abc",
            "--bat-wheel", "/Tools/vendor/bat.whl", "--hash-cache", "/AS/cache.json",
            "--extra", "/tmp/c.json=_shotreview/config.json",
        ])
        #expect(AppPaths.scriptURL(named: BlenderPackRunner.wheelName) != nil)
        #expect(AppPaths.scriptURL(named: "pack_for_render_pc.py") != nil)
    }

    @Test func hungShareListingDoesNotBlockQueueAndShowsReconnecting() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        let share = HangingShare()
        defer { share.release() }
        f.fake.jobPoll = { _ in "active" }
        let executor = f.executor(listTimeout: .milliseconds(100), share: share)
        let finished = OSAllocatedUnfairLock(initialState: false)
        let request = f.request(.final)
        let runner = Task {
            defer { finished.withLock { $0 = true } }
            try await f.run(request, executor)
        }

        #expect(await eventually { f.recorder.stages.contains("Reconnecting…") })
        // Still polling the Manager while the share hangs.
        let polls = f.fake.jobPolls
        #expect(await eventually { f.fake.jobPolls > polls + 1 })

        f.recorder.handle?.detach()
        #expect(await eventually(.seconds(2)) { finished.withLock { $0 } })
        #expect(isCancellation(await outcome(of: runner)))
        #expect(f.fake.statusChanges.isEmpty)
        #expect(f.fake.deleted.isEmpty)
    }

    @Test func terminateCancelsRemoteJob() async throws {
        let f = try PCFixture(frames: 1...3)
        defer { f.cleanup() }
        let recorder = f.recorder
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1) }
            if n == 2 { recorder.handle?.terminate() }  // the user pauses: frame 1 is stable by now
            return "active"
        }
        let request = f.request(.final)
        #expect(isCancellation(await outcome(of: Task { try await f.run(request) })))

        #expect(f.fake.statusChanges == [.init(jobId: "job-1", status: "cancel-requested", reason: "Stopped in Shot Review")])
        #expect(f.hasLocal(1))
        expectTidied(f, remoteId: "job-1", attempt: 1)

        // While packing, terminate stops the helper and nothing is submitted.
        let packing = try PCFixture(frames: 1...2)
        defer { packing.cleanup() }
        packing.packer.waitForTerminate = true
        let packRequest = packing.request(.final)
        let runner = Task { try await packing.run(packRequest) }
        #expect(await eventually { packing.recorder.handle != nil && !packing.packer.requests.isEmpty })
        packing.recorder.handle?.terminate()
        #expect(await outcome(of: runner) != nil)
        #expect(!packing.fake.calls.contains { $0.hasPrefix("submit") })
    }

    @Test func detachLeavesRemoteJobAlone() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        let recorder = f.recorder
        f.fake.jobPoll = { n in
            if n == 1 { recorder.handle?.detach() }
            return "active"
        }
        let detached = f.request(.final)
        #expect(isCancellation(await outcome(of: Task { try await f.run(detached) })))
        #expect(f.fake.submissions.count == 1)
        #expect(f.fake.statusChanges.isEmpty)
        #expect(f.fake.deleted.isEmpty)
        #expect(f.recorder.remoteJobs == ["nil@1", "job-1@1"])

        // An app quit also cancels the task running `execute`: same as detach.
        let quit = try PCFixture(frames: 1...2)
        defer { quit.cleanup() }
        quit.fake.jobPoll = { _ in "active" }
        let request = quit.request(.final, remoteJobId: "job-3", remoteAttempt: 1)
        let runner = Task { try await quit.run(request) }
        #expect(await eventually { quit.fake.jobPolls >= 2 })
        runner.cancel()
        #expect(isCancellation(await outcome(of: runner)))
        #expect(quit.fake.statusChanges.isEmpty)
        #expect(quit.fake.deleted.isEmpty)
        #expect(quit.fake.submissions.isEmpty)
    }

    @Test func remoteJobCarriesMissingFilesNotice() async throws {
        let f = try PCFixture(frames: 1...1, addons: true)
        defer { f.cleanup() }
        f.packer.result = PackResult(
            checkoutPath: "shotreview/abc-x1", blendInCheckout: "Film/TestFilm.blend",
            missingFiles: ["/Users/me/tex/wood.png", "/Users/me/tex/metal.png", "/Volumes/Old/hdri.exr"]
        )
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1) }
            return "completed"
        }

        try await f.run(f.request(.final))

        #expect(f.recorder.notices.first == "This film uses your Blender add-ons. The render PC needs the same add-ons installed.")
        #expect(f.recorder.notices.last ==
            "This film uses your Blender add-ons. The render PC needs the same add-ons installed. 3 files the scene uses weren't found on this Mac: wood.png, metal.png, and 1 more (the log lists them all). They will be missing in the render.")
        #expect(f.fake.submissions.first?.settings["factory_startup"] == .bool(false))
    }

    @Test func scriptErrorLineBecomesTheFailureReason() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        f.fake.jobPoll = { n in n < 2 ? "active" : "failed" }
        f.fake.taskList = { n in [FlamencoTask(id: "t1", name: "render", status: n < 2 ? "active" : "failed")] }
        f.fake.logText = { n in
            n < 2 ? "pid=9 > Read blend: D:/x.blend\n"
                : "pid=9 > Read blend: D:/x.blend\npid=9 > [shotreview] error: Render PC has Blender 5.2, this Mac has 5.3.\n"
        }

        // A7: the PC's log text never becomes the error message; it travels as the log excerpt.
        let thrown = await thrownError { try await f.run(f.request(.final)) }
        #expect(thrown?.localizedDescription == "The render failed on the render PC. Details are in the job log.")
        #expect(thrown.flatMap(renderPCExcerpt) == "Render PC has Blender 5.2, this Mac has 5.3.")
        #expect(f.fake.statusChanges.isEmpty)  // it already failed: nothing to cancel
        expectTidied(f, remoteId: "job-1", attempt: 1)

        // Without an error line, the last log lines are the reason.
        let plain = try PCFixture(frames: 1...1)
        defer { plain.cleanup() }
        plain.fake.jobPoll = { _ in "failed" }
        plain.fake.taskList = { _ in [FlamencoTask(id: "t1", name: "render", status: "failed")] }
        plain.fake.logText = { _ in "pid=9 > Fra:1\npid=9 > Error: Out of GPU memory\n" }
        let plainError = await thrownError { try await plain.run(plain.request(.final)) }
        #expect(plainError.flatMap(renderPCExcerpt) == "Fra:1 | Error: Out of GPU memory")
    }

    @Test func tidyNeverTouchesForeignJobs() async throws {
        let f = try PCFixture(frames: 1...1)
        defer { f.cleanup() }
        f.fake.jobList = [
            FlamencoJob(id: "c-ours", name: "c", status: "completed", type: "shotreview-cleanup", metadata: ["submitter": "shot-review"]),
            FlamencoJob(id: "c-running", name: "c", status: "active", type: "shotreview-cleanup", metadata: ["submitter": "shot-review"]),
            FlamencoJob(id: "c-theirs", name: "c", status: "completed", type: "shotreview-cleanup", metadata: ["submitter": "someone"]),
            FlamencoJob(id: "r-theirs", name: "r", status: "completed", type: "simple-blender-render", metadata: nil),
            FlamencoJob(id: "r-active", name: "r", status: "active", type: "simple-blender-render", metadata: nil),
        ]
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1) }
            return "completed"
        }

        try await f.run(f.request(.final))

        #expect(f.fake.deleted == ["c-ours", "job-1"])
        #expect(f.fake.statusChanges.isEmpty)
    }

    @Test func cancelRemoteJobAsksToCancelThenDeletes() async throws {
        let f = try PCFixture()
        defer { f.cleanup() }
        f.fake.setStatusError = FlamencoError.server(status: 409, message: "already finished")

        await f.executor().cancelRemoteJob(id: "job-9", settings: AppSettings())

        #expect(f.fake.statusChanges == [.init(jobId: "job-9", status: "cancel-requested", reason: "Stopped in Shot Review")])
        #expect(f.fake.deleted == ["job-9"])
        #expect(f.fake.submissions.isEmpty)
    }

    // MARK: Fix round 1

    @Test func submitTimeoutAdoptsTheAcceptedJobOnResume() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        // The Manager accepts the job but the answer is lost, and it isn't listed yet when we look.
        f.fake.submitHangs = true
        let executor = f.executor(listTimeout: .milliseconds(200))
        let first = f.request(.final)
        let failed = await outcome(of: Task { try await f.run(first, executor) })
        if case .failure(let error)? = failed {
            #expect(error.localizedDescription == RenderQueueError.uploadInterrupted.localizedDescription)
        } else {
            Issue.record("expected uploadInterrupted, got \(String(describing: failed))")
        }
        #expect(f.recorder.remoteJobs == ["nil@1"])

        // Resume (the queue saved attempt 1): the accepted job is found and followed, not submitted again.
        f.fake.submitHangs = false
        f.fake.listSubmitted = true
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1, attempt: 1); f.writeRemote(2, attempt: 1) }
            return "completed"
        }
        try await f.run(f.request(.final, remoteAttempt: 1), executor)

        #expect(f.fake.submissions.filter { $0.type == "shotreview-render" }.count == 1)
        #expect(f.recorder.remoteJobs == ["nil@1", "job-1@1", "nil@1"])
        #expect(f.hasLocal(1) && f.hasLocal(2))
        expectTidied(f, remoteId: "job-1", attempt: 1)
    }

    @Test func freshSubmitSweepsFinishedAttempts() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        func ours(_ id: String, _ status: String, attempt: Int, job: String) -> FlamencoJob {
            FlamencoJob(id: id, name: id, status: status, type: "shotreview-render",
                        metadata: ["submitter": "shot-review", "shotreview_job": job, "attempt": String(attempt)],
                        settings: ["blendfile": "{jobs}/shotreview/\(job)/Film/TestFilm.blend"])
        }
        f.fake.jobList = [
            ours("old-1", "completed", attempt: 1, job: f.uuid),
            ours("old-2", "failed", attempt: 2, job: f.uuid),
            ours("other", "failed", attempt: 1, job: UUID().uuidString.lowercased()),
            FlamencoJob(id: "theirs", name: "t", status: "failed", type: "simple-blender-render"),
        ]
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1, attempt: 3); f.writeRemote(2, attempt: 3) }
            return "completed"
        }

        try await f.run(f.request(.final, remoteAttempt: 1))

        #expect(Array(f.fake.deleted.prefix(2)) == ["old-1", "old-2"])
        #expect(!f.fake.deleted.contains("other") && !f.fake.deleted.contains("theirs"))
        let types = f.fake.submissions.map(\.type)
        #expect(Array(types.prefix(3)) == ["shotreview-cleanup", "shotreview-cleanup", "shotreview-render"])
        #expect(f.fake.submissions.prefix(2).map { $0.settings["folder"] } == [.string("\(f.uuid)-1"), .string("\(f.uuid)-2")])
        #expect(f.fake.submissions[2].settings["output_dir"] == .string("D:/Flamenco/renders/shotreview/\(f.uuid)-3"))
        #expect(f.recorder.remoteJobs == ["nil@3", "job-3@3", "nil@3"])
    }

    @Test func attemptIsReservedBeforeSubmit() async throws {
        let f = try PCFixture(frames: 1...1)
        defer { f.cleanup() }
        let seenAtSubmit = OSAllocatedUnfairLock<[String]?>(initialState: nil)
        let recorder = f.recorder
        f.fake.onSubmit = { job in
            if job.type == "shotreview-render" {
                let reported = recorder.remoteJobs
                seenAtSubmit.withLock { $0 = reported }
            }
        }
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1, attempt: 5) }
            return "completed"
        }
        try await f.run(f.request(.final, remoteAttempt: 4))
        #expect(seenAtSubmit.withLock { $0 } == ["nil@5"])
        #expect(f.fake.submissions.first?.metadata["attempt"] == "5")
    }

    @Test func terminateWhileOfflineQueuesACancelAndReturnsPromptly() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        let recorder = f.recorder
        f.fake.setStatusError = FlamencoError.unreachable("Render PC not reachable.")
        let terminatedAt = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
        f.fake.jobPoll = { n in
            if n == 2 {
                terminatedAt.withLock { $0 = .now }
                recorder.handle?.terminate()
            }
            return "active"
        }
        let request = f.request(.final)
        let listTimeout = Duration.seconds(1)
        #expect(isCancellation(await outcome(of: Task { try await f.run(request, f.executor(listTimeout: listTimeout)) }, within: .seconds(6))))
        // From the stop to the end: less than one listing time-out (nothing waits for the PC once it's unreachable).
        let stoppedAfter = try #require(terminatedAt.withLock { $0 }).duration(to: .now)
        #expect(stoppedAfter < listTimeout)

        let saved = try ShotReviewJSON.makeDecoder().decode([PendingCancel].self, from: Data(contentsOf: f.pendingCancelsFile))
        #expect(saved.map(\.jobId) == ["job-1"])
        #expect(saved.first?.folder == "\(f.uuid)-1")
        #expect(f.fake.deleted.isEmpty)
        #expect(!f.fake.submissions.contains { $0.type == "shotreview-cleanup" })
    }

    @Test func pendingCancelsDrainWhenThePCIsBack() async throws {
        let f = try PCFixture()
        defer { f.cleanup() }
        f.fake.workerList = [FlamencoWorker(id: "w1", name: "render-pc", status: "awake")]
        f.fake.types = [FlamencoJobType(name: "shotreview-render", scriptVersion: FlamencoRenderExecutor.jobScriptVersion)]
        let lostJob = UUID().uuidString.lowercased()
        f.fake.jobList = [
            FlamencoJob(id: "lost-1", name: "l", status: "active", type: "shotreview-render",
                        metadata: ["submitter": "shot-review", "shotreview_job": lostJob, "attempt": "1"]),
            FlamencoJob(id: "theirs", name: "t", status: "active", type: "simple-blender-render"),
        ]
        let store = PendingCancelStore(paths: f.paths)
        store.add(PendingCancel(jobId: "job-old", shotreviewJob: f.uuid, attempt: 2, rendersRoot: "D:/Flamenco/renders"))
        store.add(PendingCancel(jobId: nil, shotreviewJob: lostJob, attempt: 1, rendersRoot: "D:/Flamenco/renders"))
        let executor = f.executor()

        #expect(await executor.availability(kind: .final, settings: AppSettings()) == .available)
        await store.waitForDrain()  // the drain runs in the background

        #expect(f.fake.statusChanges.map(\.jobId) == ["job-old", "lost-1"])
        #expect(f.fake.statusChanges.allSatisfy { $0.status == "cancel-requested" })
        #expect(f.fake.deleted == ["job-old", "lost-1"])
        #expect(f.fake.submissions.map { $0.settings["folder"] } == [.string("\(f.uuid)-2"), .string("\(lostJob)-1")])
        #expect(store.load().isEmpty)

        // Sent once only.
        _ = await executor.availability(kind: .final, settings: AppSettings())
        await store.waitForDrain()
        #expect(f.fake.statusChanges.count == 2)
        #expect(!f.fake.deleted.contains("theirs"))
    }

    @Test func lateFrameInListingIsWaitedFor() async throws {
        let f = try PCFixture(frames: 1...3)
        defer { f.cleanup() }
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1); f.writeRemote(2) }
            if n == 4 { f.writeRemote(3) }  // the listing caught up late
            return "completed"
        }

        try await f.run(f.request(.final))

        #expect((1...3).allSatisfy(f.hasLocal))
        expectTidied(f, remoteId: "job-1", attempt: 1)
    }

    @Test func unmountedShareIsReconnectingNotMissing() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        let mounter = CountingMounter()
        // The temp "share" is a plain folder, not a mounted volume: like /Volumes/Renders after an unmount.
        // After "completed" an unmounted share is "Reconnecting…", never missing frames: that time doesn't use up
        // the grace (a tiny one here).
        let executor = f.executor(share: FileShareAccess(), mounter: mounter, missingFramesGrace: .milliseconds(1))
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1); f.writeRemote(2) }
            return "completed"
        }
        let request = f.request(.final)
        let runner = Task { try await f.run(request, executor) }

        #expect(await eventually(.seconds(10)) { f.recorder.stages.contains("Reconnecting…") && mounter.calls > 0 })
        #expect(await eventually(.seconds(10)) { f.fake.jobPolls > 12 })  // past the missing-frame re-checks: still no verdict
        f.recorder.handle?.detach()
        #expect(isCancellation(await outcome(of: runner)))
        #expect(f.fake.deleted.isEmpty)
        #expect(!f.fake.submissions.contains { $0.type == "shotreview-cleanup" })
    }

    @Test func truncatedPNGIsNotAccepted() async throws {
        let f = try PCFixture(frames: 1...1)
        defer { f.cleanup() }
        let checks = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        f.fake.jobPoll = { n in
            switch n {
            case 1: f.writeRemote(1, bytes: 40)  // the listing shows the same size twice: looks stable
            case 3:
                let parts = (try? FileManager.default.contentsOfDirectory(atPath: f.localDir.path))?
                    .filter { $0.hasSuffix(".part") } ?? []
                checks.withLock { $0.append(f.hasLocal(1) || !parts.isEmpty) }
                f.writeRemote(1)
            default: break
            }
            return n < 5 ? "active" : "completed"
        }

        try await f.run(f.request(.final))

        #expect(checks.withLock { $0 } == [false])
        #expect(f.recorder.savedLines.count == 1)
        #expect(try Data(contentsOf: f.localDir.appendingPathComponent("0001.png")) == minimalPNG)
    }

    // MARK: Fix round 2

    /// Starts a run whose POST is accepted but whose answer is lost, with both listings empty.
    private func loseTheSubmitAnswer(_ f: PCFixture, _ executor: FlamencoRenderExecutor) async {
        f.fake.submitHangs = true
        let failed = await failure { try await f.run(f.request(.final), executor) }
        #expect(failed == RenderQueueError.uploadInterrupted.localizedDescription)
        f.fake.submitHangs = false
        let watches = PendingCancelStore(paths: f.paths).load()
        #expect(watches.count == 1)
        #expect(watches.first?.isWatch == true && watches.first?.folder == "\(f.uuid)-1")
    }

    private func makeHealthy(_ fake: FakeFlamenco) {
        fake.workerList = [FlamencoWorker(id: "w1", name: "render-pc", status: "awake")]
        fake.types = [FlamencoJobType(name: "shotreview-render", scriptVersion: FlamencoRenderExecutor.jobScriptVersion)]
    }

    @Test func lostAnswerJobListedLateIsCancelledByALaterDrain() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        makeHealthy(f.fake)
        let executor = f.executor(listTimeout: .milliseconds(400))
        await loseTheSubmitAnswer(f, executor)

        // The user never resumes; the Manager now lists the job it accepted.
        f.fake.listSubmitted = true
        _ = await executor.availability(kind: .final, settings: AppSettings())
        let store = PendingCancelStore(paths: f.paths)
        await store.waitForDrain()

        #expect(f.fake.statusChanges == [.init(jobId: "job-1", status: "cancel-requested", reason: "Stopped in Shot Review")])
        #expect(f.fake.deleted == ["job-1"])
        #expect(f.fake.submissions.filter { $0.type == "shotreview-cleanup" }.map { $0.settings["folder"] }
            == [.string("\(f.uuid)-1")])
        #expect(store.load().isEmpty)

        _ = await executor.availability(kind: .final, settings: AppSettings())
        await store.waitForDrain()
        #expect(f.fake.statusChanges.count == 1)
    }

    @Test func lostAnswerThenResumeAdoptsAndDoesNotCancel() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        let executor = f.executor(listTimeout: .milliseconds(400))
        await loseTheSubmitAnswer(f, executor)

        f.fake.listSubmitted = true
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1, attempt: 1); f.writeRemote(2, attempt: 1) }
            return "completed"
        }
        try await f.run(f.request(.final, remoteAttempt: 1), executor)

        #expect(f.fake.statusChanges.isEmpty)
        #expect(f.recorder.remoteJobs == ["nil@1", "job-1@1", "nil@1"])
        #expect(f.fake.submissions.filter { $0.type == "shotreview-render" }.count == 1)
        #expect(PendingCancelStore(paths: f.paths).load().isEmpty)
        #expect(f.hasLocal(1) && f.hasLocal(2))
    }

    @Test func watchEntryExpiresAfterADay() async throws {
        let f = try PCFixture()
        defer { f.cleanup() }
        let store = PendingCancelStore(paths: f.paths)
        let old = PendingCancel(jobId: nil, shotreviewJob: UUID().uuidString.lowercased(), attempt: 1,
                                rendersRoot: "D:/Flamenco/renders", recordedAt: Date().addingTimeInterval(-25 * 3600))
        let recent = PendingCancel(jobId: nil, shotreviewJob: UUID().uuidString.lowercased(), attempt: 1,
                                   rendersRoot: "D:/Flamenco/renders", recordedAt: Date().addingTimeInterval(-3600))
        store.add(old)
        store.add(recent)

        await store.drain(client: f.fake, timeout: .seconds(2))

        #expect(store.load().map(\.id) == [recent.id])
        #expect(f.fake.statusChanges.isEmpty && f.fake.deleted.isEmpty && f.fake.submissions.isEmpty)
    }

    @Test func unreachableListingBeforeSubmitThrowsUploadInterrupted() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        f.fake.jobsError = FlamencoError.unreachable("Render PC not reachable.")

        #expect(await failure { try await f.run(f.request(.final)) } == RenderQueueError.uploadInterrupted.localizedDescription)
        #expect(f.fake.submissions.isEmpty)
        #expect(f.recorder.remoteJobs.isEmpty)
        #expect(PendingCancelStore(paths: f.paths).load().isEmpty)
    }

    @Test func lostAnswerWithUnreachableListingRecordsAWatch() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        f.fake.submitError = FlamencoError.unreachable("Render PC not reachable.")
        f.fake.jobsUnreachableAfterSubmit = true

        #expect(await failure { try await f.run(f.request(.final)) } == RenderQueueError.uploadInterrupted.localizedDescription)
        let saved = PendingCancelStore(paths: f.paths).load()
        #expect(saved.map(\.jobId) == [nil])
        #expect(saved.first?.shotreviewJob == f.uuid && saved.first?.attempt == 1)
        #expect(f.recorder.remoteJobs == ["nil@1"])
    }

    @Test func refusedSubmitIsAFailureNotALostAnswer() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        let refusal = FlamencoError.server(status: 400, message: "setting 'frames' is not valid")
        f.fake.submitError = refusal

        #expect(await failure { try await f.run(f.request(.final)) } == refusal.localizedDescription)
        #expect(f.fake.calls.filter { $0 == "jobs" }.count == 1)  // no second look: nothing was created
        #expect(PendingCancelStore(paths: f.paths).load().isEmpty)
        // The Manager's reason is kept where the owner can read it: the job log, not the error message.
        let log = try String(contentsOf: f.root.appendingPathComponent("job.log"), encoding: .utf8)
        #expect(log.contains("refused the job (400): setting 'frames' is not valid"))
    }

    @Test func previewFinishedOnThePCWithEveryFrameHereSkipsThePC() async throws {
        // A quit during the encode: the follow already forgot the Flamenco job (remoteJobId nil) but the
        // attempt count says the PC rendered this revision, and every frame is on this Mac.
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        f.writeLocal(1)
        f.writeLocal(2)

        try await f.run(f.request(.preview, remoteAttempt: 1))

        #expect(f.packer.requests.isEmpty)
        #expect(f.fake.calls.isEmpty)
        #expect(f.recorder.remoteJobs.isEmpty)
    }

    @Test func freshPreviewWithOldFramesStillRendersEveryFrame() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        f.writeLocal(1)
        f.writeLocal(2)
        f.fake.submitError = FlamencoError.server(status: 400, message: "stop here")

        _ = await failure { try await f.run(f.request(.preview)) }

        #expect(f.packer.requests.count == 1)  // a first attempt sends every frame, present or not
    }

    @Test func detachDuringTheLastCopyPassTouchesNothing() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        let recorder = f.recorder
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        // Someone cancels the job on the PC; the app quits while the last frames are being looked at.
        f.fake.jobPoll = { _ in
            cancelled.withLock { $0 = true }
            return "canceled"
        }
        let share = HookedShare { if cancelled.withLock({ $0 }) { recorder.handle?.detach() } }
        let request = f.request(.final, remoteJobId: "job-4", remoteAttempt: 1)
        let result = await outcome(of: Task { try await f.run(request, f.executor(share: share)) })

        #expect(isCancellation(result))
        #expect(f.fake.deleted.isEmpty)
        #expect(f.fake.submissions.isEmpty)
        #expect(f.fake.statusChanges.isEmpty)
    }

    @Test func unreadableStopListIsKeptAside() async throws {
        let f = try PCFixture()
        defer { f.cleanup() }
        let store = PendingCancelStore(paths: f.paths)
        try FileManager.default.createDirectory(at: f.paths.appSupportDir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: store.url)

        store.add(PendingCancel(jobId: "job-1", shotreviewJob: f.uuid, attempt: 1, rendersRoot: "D:/Flamenco/renders"))

        #expect(store.load().map(\.jobId) == ["job-1"])
        let aside = try FileManager.default.contentsOfDirectory(atPath: f.paths.appSupportDir.path)
            .filter { $0.hasPrefix("render-pc-pending-cancels.corrupt-") }
        #expect(aside.count == 1)
    }

    @Test func resumeThatResubmitsKeepsWatchingTheLostAttempt() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        let executor = f.executor(listTimeout: .milliseconds(400))
        await loseTheSubmitAnswer(f, executor)

        // Resume: attempt 1 still isn't listed, so attempt 2 is submitted.
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1, attempt: 2); f.writeRemote(2, attempt: 2) }
            return "completed"
        }
        try await f.run(f.request(.final, remoteAttempt: 1), executor)
        #expect(f.recorder.remoteJobs.suffix(3) == ["nil@2", "job-2@2", "nil@2"])
        let kept = PendingCancelStore(paths: f.paths).load()
        #expect(kept.map(\.attempt) == [1])
        #expect(kept.first?.isWatch == true)
    }

    // MARK: Fix round 3

    @Test func resumeAfterLostAnswerAdoptsInQueueOrder() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        makeHealthy(f.fake)
        let executor = f.executor(listTimeout: .milliseconds(400))
        await loseTheSubmitAnswer(f, executor)

        // The Manager lists the accepted job; the queue asks availability for this job, then runs it.
        f.fake.listSubmitted = true
        let resume = f.request(.final, remoteAttempt: 1)
        #expect(await executor.availability(job: resume.job, settings: AppSettings()) == .available)
        await PendingCancelStore(paths: f.paths).waitForDrain()
        #expect(f.fake.statusChanges.isEmpty)

        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1, attempt: 1); f.writeRemote(2, attempt: 1) }
            return "completed"
        }
        try await f.run(resume, executor)

        #expect(f.fake.statusChanges.isEmpty)
        #expect(f.recorder.remoteJobs == ["nil@1", "job-1@1", "nil@1"])
        #expect(f.fake.submissions.filter { $0.type == "shotreview-render" }.count == 1)
        #expect(f.hasLocal(1) && f.hasLocal(2))
        #expect(PendingCancelStore(paths: f.paths).load().isEmpty)
    }

    @Test func availabilityForAnotherJobStillDrainsTheWatch() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        makeHealthy(f.fake)
        let executor = f.executor(listTimeout: .milliseconds(400))
        await loseTheSubmitAnswer(f, executor)

        f.fake.listSubmitted = true
        let other = RenderJob(filmId: f.film.id, shotId: f.shot.id, shotName: "sh020", kind: .final, revision: 1,
                              totalFrames: 2, target: .renderPC)
        _ = await executor.availability(job: other, settings: AppSettings())
        let store = PendingCancelStore(paths: f.paths)
        await store.waitForDrain()

        #expect(f.fake.statusChanges == [.init(jobId: "job-1", status: "cancel-requested", reason: "Stopped in Shot Review")])
        #expect(f.fake.deleted == ["job-1"])
        #expect(f.fake.submissions.filter { $0.type == "shotreview-cleanup" }.map { $0.settings["folder"] }
            == [.string("\(f.uuid)-1")])
        #expect(store.load().isEmpty)
    }

    @Test func twoLiveAttemptsAdoptTheNewestAndCancelTheOther() async throws {
        func ours(_ f: PCFixture, _ id: String, _ status: String, attempt: Int) -> FlamencoJob {
            FlamencoJob(id: id, name: id, status: status, type: "shotreview-render",
                        metadata: ["submitter": "shot-review", "shotreview_job": f.uuid, "attempt": String(attempt),
                                   "revision": "2"],
                        settings: ["blendfile": "{jobs}/shotreview/\(f.uuid)/Film/TestFilm.blend"])
        }
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        f.fake.jobList = [ours(f, "a-1", "active", attempt: 1), ours(f, "a-2", "queued", attempt: 2)]
        let store = PendingCancelStore(paths: f.paths)
        for attempt in [1, 2] {
            store.add(PendingCancel(jobId: nil, shotreviewJob: f.uuid, attempt: attempt, rendersRoot: "D:/Flamenco/renders"))
        }
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1, attempt: 2); f.writeRemote(2, attempt: 2) }
            return "completed"
        }

        try await f.run(f.request(.final, remoteAttempt: 2))

        #expect(f.recorder.remoteJobs == ["a-2@2", "nil@2"])
        #expect(f.fake.statusChanges == [.init(jobId: "a-1", status: "cancel-requested", reason: "Stopped in Shot Review")])
        #expect(Array(f.fake.deleted.prefix(1)) == ["a-1"])
        #expect(f.fake.submissions.first?.settings["folder"] == .string("\(f.uuid)-1"))
        #expect(!f.fake.submissions.contains { $0.type == "shotreview-render" })
        #expect(store.load().isEmpty)
        #expect(f.hasLocal(1) && f.hasLocal(2))

        // The older one can't be stopped now: it is saved for a later drain, not forgotten.
        let offline = try PCFixture(frames: 1...2)
        defer { offline.cleanup() }
        offline.fake.jobList = [ours(offline, "b-1", "active", attempt: 1), ours(offline, "b-2", "active", attempt: 2)]
        offline.fake.setStatusError = FlamencoError.unreachable("Render PC not reachable.")
        offline.fake.jobPoll = { n in
            if n == 1 { offline.writeRemote(1, attempt: 2); offline.writeRemote(2, attempt: 2) }
            return "completed"
        }
        try await offline.run(offline.request(.final, remoteAttempt: 2))
        let saved = PendingCancelStore(paths: offline.paths).load()
        #expect(saved.map(\.jobId) == ["b-1"])
        #expect(saved.first?.attempt == 1)
        #expect(!offline.fake.deleted.contains("b-1"))
    }

    @Test func stopListWithoutRecordedAtStillLoads() async throws {
        let f = try PCFixture()
        defer { f.cleanup() }
        let store = PendingCancelStore(paths: f.paths)
        try FileManager.default.createDirectory(at: f.paths.appSupportDir, withIntermediateDirectories: true)
        let id = UUID()
        try Data("""
        [{"id":"\(id.uuidString)","jobId":"job-9","shotreviewJob":"\(f.uuid)","attempt":1,"rendersRoot":"D:/Flamenco/renders"}]
        """.utf8).write(to: store.url)

        #expect(store.load().map(\.id) == [id])
        let aside = try FileManager.default.contentsOfDirectory(atPath: f.paths.appSupportDir.path)
            .filter { $0.hasPrefix("render-pc-pending-cancels.corrupt-") }
        #expect(aside.isEmpty)
    }

    // MARK: Final review fixes

    @Test func reattachWithoutAClientReconnectsInsteadOfThrowing() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        var request = f.request(.final, remoteJobId: "job-7", remoteAttempt: 2)
        var settings = request.settings
        settings.renderPC.address = "not an address"
        request = RenderExecutionRequest(
            job: request.job, film: request.film, shot: request.shot, blendPath: request.blendPath,
            blenderPath: request.blenderPath, scriptURL: request.scriptURL, useFactoryStartup: request.useFactoryStartup,
            priority: request.priority, config: request.config, logURL: request.logURL, settings: settings,
            onStage: request.onStage, onRemoteJob: request.onRemoteJob, onNotice: request.onNotice
        )
        let runner = Task { [request] in try await f.run(request) }
        #expect(await eventually { f.recorder.stages.contains("Reconnecting…") })
        try await Task.sleep(for: .milliseconds(100))
        #expect(f.recorder.handle != nil)

        // The user stops it: nothing can be sent now, so the stop is saved for when the PC is back.
        f.recorder.handle?.terminate()
        #expect(isCancellation(await outcome(of: runner)))
        let saved = PendingCancelStore(paths: f.paths).load()
        #expect(saved.map(\.jobId) == ["job-7"])
        #expect(saved.first?.folder == "\(f.uuid)-2")
    }

    @Test func reattachWaitsForTheFramesFolderInsteadOfThrowing() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        // The frames folder can't be created (its drive is away): a file sits where the folder goes.
        try Data("x".utf8).write(to: f.localDir)
        f.writeRemote(1, attempt: 2)
        f.writeRemote(2, attempt: 2)
        f.fake.jobPoll = { _ in "completed" }
        let request = f.request(.final, remoteJobId: "job-7", remoteAttempt: 2)
        let runner = Task { try await f.run(request) }

        #expect(await eventually { f.recorder.stages.contains("Waiting for the project drive to reconnect") })
        #expect(f.fake.deleted.isEmpty)
        #expect(f.fake.statusChanges.isEmpty)

        // The drive is back.
        try FileManager.default.removeItem(at: f.localDir)
        #expect(await outcome(of: runner, within: .seconds(10)).map { (try? $0.get()) != nil } == true)
        #expect(f.hasLocal(1) && f.hasLocal(2))
        expectTidied(f, remoteId: "job-7", attempt: 2)
    }

    @Test func aFailureAfterFollowingReportsTheRemoteJobEnded() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        f.fake.jobPoll = { n in n < 2 ? "active" : "failed" }
        f.fake.taskList = { _ in [FlamencoTask(id: "t1", name: "render", status: "failed")] }
        _ = await failure { try await f.run(f.request(.final)) }
        #expect(f.recorder.remoteJobs == ["nil@1", "job-1@1", "nil@1"])

        // A stop is not a failure: the queue drops the id itself.
        let stopped = try PCFixture(frames: 1...2)
        defer { stopped.cleanup() }
        let recorder = stopped.recorder
        stopped.fake.jobPoll = { n in
            if n == 2 { recorder.handle?.terminate() }
            return "active"
        }
        let request = stopped.request(.final)
        #expect(isCancellation(await outcome(of: Task { try await stopped.run(request) })))
        #expect(stopped.recorder.remoteJobs == ["nil@1", "job-1@1"])
    }

    @Test func aLiveJobOfAnotherRevisionIsRemovedNotAdopted() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        // The PC still runs revision 1 of this Shot Review job; the request is revision 2.
        f.fake.jobList = [FlamencoJob(
            id: "old-rev", name: "o", status: "active", type: "shotreview-render",
            metadata: ["submitter": "shot-review", "shotreview_job": f.uuid, "attempt": "1", "revision": "1"],
            settings: ["blendfile": "{jobs}/shotreview/\(f.uuid)/Film/TestFilm.blend"]
        )]
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1, attempt: 2); f.writeRemote(2, attempt: 2) }
            return "completed"
        }

        try await f.run(f.request(.final, remoteAttempt: 1))

        #expect(f.fake.statusChanges == [.init(jobId: "old-rev", status: "cancel-requested", reason: "Stopped in Shot Review")])
        #expect(f.fake.deleted.first == "old-rev")
        let render = try #require(f.fake.submissions.first { $0.type == "shotreview-render" })
        #expect(render.metadata["revision"] == "2" && render.metadata["attempt"] == "2")
        #expect(f.recorder.remoteJobs == ["nil@2", "job-2@2", "nil@2"])
    }

    // I3

    @Test func housekeepingSendsSavedStopsWithoutSparingAnyJob() async throws {
        let f = try PCFixture()
        defer { f.cleanup() }
        let store = PendingCancelStore(paths: f.paths)
        store.add(PendingCancel(jobId: "job-old", shotreviewJob: f.uuid, attempt: 2, rendersRoot: "D:/Flamenco/renders"))

        await f.executor().housekeeping(settings: AppSettings())
        await store.waitForDrain()

        #expect(f.fake.statusChanges.map(\.jobId) == ["job-old"])
        #expect(f.fake.deleted == ["job-old"])
        #expect(f.fake.submissions.map { $0.settings["folder"] } == [.string("\(f.uuid)-2")])
        #expect(store.load().isEmpty)
    }

    @Test func tidyThatGetsNoAnswerSavesTheStop() async throws {
        // The delete gets no answer at the end of a successful final.
        let f = try PCFixture(frames: 1...1)
        defer { f.cleanup() }
        f.fake.deleteError = FlamencoError.unreachable("Render PC not reachable.")
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1) }
            return "completed"
        }
        try await f.run(f.request(.final))
        let saved = PendingCancelStore(paths: f.paths).load()
        #expect(saved.map(\.jobId) == ["job-1"])
        #expect(saved.first?.folder == "\(f.uuid)-1")
        #expect(saved.first?.cleanFolder == true)

        // The cleanup submission gets no answer.
        let g = try PCFixture(frames: 1...1)
        defer { g.cleanup() }
        g.fake.cleanupSubmitError = FlamencoError.unreachable("Render PC not reachable.")
        g.fake.jobPoll = { n in
            if n == 1 { g.writeRemote(1) }
            return "completed"
        }
        try await g.run(g.request(.final))
        #expect(g.fake.deleted.contains("job-1"))
        #expect(PendingCancelStore(paths: g.paths).load().map(\.folder) == ["\(g.uuid)-1"])

        // Frames missing: the PC's folder is kept, so the saved stop must not clean it.
        let h = try PCFixture(frames: 1...2)
        defer { h.cleanup() }
        h.fake.deleteError = FlamencoError.unreachable("Render PC not reachable.")
        h.fake.jobPoll = { n in
            if n == 1 { h.writeRemote(1) }
            return "completed"
        }
        _ = await failure { try await h.run(h.request(.final)) }
        let kept = PendingCancelStore(paths: h.paths).load()
        #expect(kept.map(\.jobId) == ["job-1"])
        #expect(kept.first?.cleanFolder == false)

        // A later drain then cleans only when it should.
        h.fake.deleteError = nil
        await PendingCancelStore(paths: h.paths).drain(client: h.fake, timeout: .seconds(2))
        #expect(h.fake.deleted == ["job-1"])
        #expect(!h.fake.submissions.contains { $0.type == "shotreview-cleanup" })
        #expect(PendingCancelStore(paths: h.paths).load().isEmpty)
    }

    @Test func cancelRemoteJobCleansTheFramesFolderAndSavesTheStopWhenOffline() async throws {
        let f = try PCFixture()
        defer { f.cleanup() }
        f.fake.jobMetadata["job-9"] = ["submitter": "shot-review", "shotreview_job": f.uuid, "attempt": "3"]
        f.fake.jobPoll = { _ in "active" }
        let job = f.request(.final, remoteJobId: "job-9", remoteAttempt: 3).job

        await f.executor().cancelRemoteJob(id: "job-9", job: job, settings: AppSettings())

        #expect(f.fake.statusChanges == [.init(jobId: "job-9", status: "cancel-requested", reason: "Stopped in Shot Review")])
        #expect(f.fake.deleted == ["job-9"])
        let cleanup = try #require(f.fake.submissions.first)
        #expect(cleanup.type == "shotreview-cleanup")
        #expect(cleanup.settings["folder"] == .string("\(f.uuid)-3"))
        #expect(PendingCancelStore(paths: f.paths).load().isEmpty)

        // Offline: nothing reaches the PC, the stop is saved by id with its folder.
        let offline = try PCFixture()
        defer { offline.cleanup() }
        offline.fake.jobPoll = { _ in throw FlamencoError.unreachable("Render PC not reachable.") }
        offline.fake.setStatusError = FlamencoError.unreachable("Render PC not reachable.")
        let offlineJob = offline.request(.final, remoteJobId: "job-4", remoteAttempt: 2).job
        await offline.executor(listTimeout: .milliseconds(300)).cancelRemoteJob(id: "job-4", job: offlineJob, settings: AppSettings())
        let saved = PendingCancelStore(paths: offline.paths).load()
        #expect(saved.map(\.jobId) == ["job-4"])
        #expect(saved.first?.folder == "\(offline.uuid)-2")
        #expect(offline.fake.deleted.isEmpty)
    }

    // I1

    @Test func completedJobOnMountedShareWithNoFolderFails() async throws {
        let f = try PCFixture(frames: 1...3)
        defer { f.cleanup() }
        // The script stopped before writing anything, yet the job completed; the share is there.
        f.fake.jobPoll = { _ in "completed" }

        let started = ContinuousClock.now
        #expect(await failure { try await f.run(f.request(.final)) } == RenderQueueError.remoteFramesMissing(3).localizedDescription)
        #expect(f.fake.deleted.contains("job-1"))
        #expect(!f.fake.submissions.contains { $0.type == "shotreview-cleanup" })
        #expect(!f.recorder.stages.contains("Reconnecting…"))
        // It looked again, for the whole grace, before deciding.
        #expect(f.fake.jobPolls > 1)
        #expect(started.duration(to: .now) >= PCFixture.missingFramesGrace)
    }

    // I4

    @Test func noCleanupIsSentForARendersRootThatIsNotAPlainDrivePath() async throws {
        #expect(FlamencoRenderExecutor.cleanupSubmission(folder: "x-1", rendersRoot: "D:/a,b", metadata: [:]) == nil)
        #expect(FlamencoRenderExecutor.cleanupSubmission(folder: "x-1", rendersRoot: "D:/My Renders", metadata: [:]) != nil)

        let f = try PCFixture(frames: 1...1)
        defer { f.cleanup() }
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1) }
            return "completed"
        }
        var request = f.request(.final)
        var settings = request.settings
        settings.renderPC.rendersRoot = "D:/a;b"
        request = RenderExecutionRequest(
            job: request.job, film: request.film, shot: request.shot, blendPath: request.blendPath,
            blenderPath: request.blenderPath, scriptURL: request.scriptURL, useFactoryStartup: request.useFactoryStartup,
            priority: request.priority, config: request.config, logURL: request.logURL, settings: settings,
            onStage: request.onStage, onRemoteJob: request.onRemoteJob, onNotice: request.onNotice
        )
        try await f.run(request)
        #expect(f.fake.deleted.contains("job-1"))
        #expect(!f.fake.submissions.contains { $0.type == "shotreview-cleanup" })
    }

    // Smaller items

    @Test func onlyFilesNamedLikeARequestedFrameAreCopied() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        f.fake.jobPoll = { n in
            if n == 1 {
                f.writeRemote(1)
                f.writeRemote(2)
                let folder = f.remoteFolder(attempt: 1)
                for odd in ["+002.png", "-002.png", "2.png", "00002.png", "0003.png"] {
                    try? minimalPNG.write(to: folder.appendingPathComponent(odd))
                }
            }
            return "completed"
        }
        try await f.run(f.request(.final))
        let local = try FileManager.default.contentsOfDirectory(atPath: f.localDir.path).sorted()
        #expect(local == ["0001.png", "0002.png"])
        #expect(f.recorder.savedLines.count == 2)
        #expect(FlamencoRenderExecutor.frameNumber("+002.png") == nil)
        #expect(FlamencoRenderExecutor.frameNumber("00002.png") == nil)
        #expect(FlamencoRenderExecutor.frameNumber("0002.png") == 2)
    }

    @Test func staleCopiesFromAnEarlierRunAreRemovedWhenAFollowStarts() async throws {
        let f = try PCFixture(frames: 1...1)
        defer { f.cleanup() }
        try FileManager.default.createDirectory(at: f.localDir, withIntermediateDirectories: true)
        let stale = f.localDir.appendingPathComponent("0001.png.0F8FAD5B-D9CB-469F-A165-70867728950E.part")
        try Data(repeating: 1, count: 10).write(to: stale)
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1, attempt: 3) }
            return "completed"
        }
        try await f.run(f.request(.final, remoteJobId: "job-3", remoteAttempt: 3))
        let local = try FileManager.default.contentsOfDirectory(atPath: f.localDir.path).sorted()
        #expect(local == ["0001.png"])
    }

    @Test func logDedupeKeepsOnlyRecentLines() {
        var window = RecentLineWindow(capacity: 3)
        #expect(["a", "b", "c"].map { window.insert($0) } == [true, true, true])
        #expect(window.insert("a") == false)
        #expect(window.insert("d") == true)  // "a" is now the oldest and goes
        #expect(window.insert("a") == true)
        #expect(window.count == 3)
        #expect(RemoteFollow.maxSeenLogLines >= 200)
    }

    @Test func unreadableBlenderVersionIsSaidInTheJobLog() async throws {
        let f = try PCFixture(frames: 1...1)
        defer { f.cleanup() }
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1) }
            return "completed"
        }
        try await f.run(f.request(.final), f.executor(blenderVersion: { _ in nil }))
        let log = try String(contentsOf: f.root.appendingPathComponent("job.log"), encoding: .utf8)
        let line = "Couldn't read this Mac's Blender version; the render PC won't be checked against it."
        #expect(log.components(separatedBy: "\n").filter { $0.hasSuffix(line) }.count == 1)
        let sent = try JSONDecoder().decode(RenderExecutionConfig.self, from: Data(try #require(f.packer.sentConfig).utf8))
        #expect(sent.expectBlender == nil)
    }

    // S2

    /// A stand-in for Blender that runs `body` as a shell script (it ignores Blender's arguments).
    private func fakeBlender(_ f: PCFixture, _ body: String) throws -> String {
        let url = f.root.appendingPathComponent("fake-blender.sh")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    private func packRequest(_ f: PCFixture, blender: String) -> PackRequest {
        PackRequest(
            blendPath: f.film.mainBlendPath, projectFolder: f.film.folder, managerURL: "http://127.0.0.1:9",
            checkoutName: "shotreview/x", extras: [], blenderPath: blender, logURL: f.root.appendingPathComponent("pack.log")
        )
    }

    @Test func aLongUploadThatKeepsTalkingIsNotStopped() async throws {
        let f = try PCFixture()
        defer { f.cleanup() }
        // Runs at least 3 s in all, never quiet for more than about 0.05 s: longer than the 2 s limit, with a wide
        // margin for a loaded machine (a gap would have to stretch 40 times to look quiet).
        let blender = try fakeBlender(f, """
        i=0; while [ $i -lt 60 ]; do i=$((i+1)); echo "[shotreview] upload $i/60"; sleep 0.05; done
        echo "[shotreview] checkout shotreview/x"
        echo "[shotreview] blend Film/TestFilm.blend"
        """)
        let runner = BlenderPackRunner(paths: f.paths, inactivityLimit: .seconds(2))
        let result = try await runner.pack(packRequest(f, blender: blender), onStarted: { _ in }, onProgress: { _, _ in })
        #expect(result.checkoutPath == "shotreview/x")
    }

    @Test func aHelperThatGoesQuietIsStopped() async throws {
        let f = try PCFixture()
        defer { f.cleanup() }
        let blender = try fakeBlender(f, """
        echo "[shotreview] upload 1/100"
        sleep 30
        """)
        let runner = BlenderPackRunner(paths: f.paths, inactivityLimit: .milliseconds(400))
        let started = ContinuousClock.now
        let failed = await failure {
            _ = try await runner.pack(packRequest(f, blender: blender), onStarted: { _ in }, onProgress: { _, _ in })
        }
        #expect(failed == RenderQueueError.uploadInterrupted.localizedDescription)
        #expect(started.duration(to: .now) < .seconds(10))
    }

    // Live findings: the SMB negative cache and placeholder frames

    @Test func theJobFolderIsOnlyListedOnceItsParentShowsIt() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        let folder = f.remoteFolder(attempt: 1).standardizedFileURL.path
        let parent = (folder as NSString).deletingLastPathComponent
        struct State { var parentLooks = 0; var asked: [String] = []; var touchedTooEarly = false; var shown = false }
        let state = OSAllocatedUnfairLock(initialState: State())
        // The PC made the folder at once, but the parent listing only shows it from its third look on
        // (like a share that lags); asking for the folder itself before that would poison macOS's cache.
        let lister: @Sendable (URL) throws -> [String: Int64] = { url in
            let path = url.standardizedFileURL.path
            let listing = try FileShareAccess.liveList(url)
            let hide: Bool = state.withLock { st in
                st.asked.append(path)
                if path == folder, !st.shown { st.touchedTooEarly = true }
                guard path == parent else { return false }
                st.parentLooks += 1
                if st.parentLooks < 3 { return true }
                st.shown = true
                return false
            }
            return hide ? listing.filter { $0.key != (folder as NSString).lastPathComponent } : listing
        }
        f.writeRemote(1)
        f.writeRemote(2)
        // Still rendering (no step counts) until the parent shows the folder, so the listing does the copying.
        f.fake.jobPoll = { n in n < 4 ? "active" : "completed" }

        try await f.run(f.request(.final), f.executor(share: FileShareAccess(requireMountPoint: false, lister: lister)))

        #expect(f.hasLocal(1) && f.hasLocal(2))
        let seen = state.withLock { $0 }
        #expect(!seen.touchedTooEarly)
        #expect(seen.parentLooks >= 3)
        #expect(seen.asked.contains(folder))
        expectTidied(f, remoteId: "job-1", attempt: 1)
    }

    @Test func zeroBytePlaceholderIsIgnoredUntilTheRealFrameReplacesIt() async throws {
        let f = try PCFixture(frames: 1...1)
        defer { f.cleanup() }
        let checks = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        f.fake.jobPoll = { n in
            switch n {
            case 1: f.writeRemote(1, bytes: 0)  // Blender's placeholder when the frame starts
            case 2, 3: checks.withLock { $0.append(f.hasLocal(1)) }  // the placeholder looks "stable" by now
            case 4: f.writeRemote(1)  // the frame is saved
            default: break
            }
            return n < 7 ? "active" : "completed"
        }
        try await f.run(f.request(.final))
        #expect(checks.withLock { $0 } == [false, false])
        #expect(try Data(contentsOf: f.localDir.appendingPathComponent("0001.png")) == minimalPNG)
        #expect(f.recorder.savedLines.count == 1)
    }

    // Live run 2: the PC's own Saved: lines, stale listings, the final grace

    @Test func pcSavedLinesWithATimestampPrefixAreNotCounted() async throws {
        let f = try PCFixture(frames: 1...48)
        defer { f.cleanup() }
        let pcLog = (1...48).map { frame in
            String(format: "pid=7 > 00:09.093  render           | Saved: 'D:\\Flamenco\\renders\\shotreview\\%@-1\\%04d.png'",
                   f.uuid, frame)
        }
        let tooMany = OSAllocatedUnfairLock<[String]>(initialState: [])
        let recorder = f.recorder
        let check: @Sendable (Int) -> Void = { n in
            var parser = BlenderProgressParser(totalFrames: 48)
            for line in recorder.lines { parser.ingest(line: line) }
            let local = (1...48).filter(f.hasLocal).count
            let counted = parser.snapshot.completedFrames
            if counted > local || counted > 48 {
                tooMany.withLock { $0.append("poll \(n): \(counted) counted, \(local) here") }
            }
        }
        f.fake.logText = { n in pcLog.prefix(min(48, n * 12)).joined(separator: "\n") + "\n" }
        f.fake.jobPoll = { n in
            check(n)
            for frame in 1...min(48, n * 12) { f.writeRemote(frame) }
            return n < 6 ? "active" : "completed"
        }

        try await f.run(f.request(.final))

        #expect(tooMany.withLock { $0 }.isEmpty)
        var parser = BlenderProgressParser(totalFrames: 48)
        f.recorder.lines.forEach { parser.ingest(line: $0) }
        #expect(parser.snapshot.completedFrames == 48)
        #expect(!f.recorder.lines.contains { $0.contains("D:\\Flamenco") })
        #expect(f.recorder.savedLines.count == 48)
        // The job log keeps the PC's lines, marked so the two kinds of Saved: lines can be told apart.
        let log = try String(contentsOf: f.root.appendingPathComponent("job.log"), encoding: .utf8)
        let pcLines = log.split(separator: "\n").filter { $0.contains("D:\\Flamenco") }
        #expect(!pcLines.isEmpty)
        #expect(pcLines.allSatisfy { $0.hasPrefix("[render-pc] ") })
        #expect(log.split(separator: "\n").filter { $0.hasPrefix("Saved: '\(f.localDir.path)") }.count == 48)
    }

    @Test func queuedOnAnIdlePCSaysStartingNotWaitingInLine() async throws {
        // Nothing else on the Manager: the worker just hasn't picked the job up yet.
        let idle = try PCFixture(frames: 1...1)
        defer { idle.cleanup() }
        idle.fake.listSubmitted = true
        idle.fake.submittedStatus = "queued"
        idle.fake.jobList = [FlamencoJob(id: "old", name: "o", status: "completed", type: "simple-blender-render")]
        idle.fake.taskList = { n in [FlamencoTask(id: "t1", name: "render", status: n < 3 ? "queued" : "active")] }
        idle.fake.jobPoll = { n in
            if n == 3 { idle.writeRemote(1) }
            return n < 5 ? (n < 3 ? "queued" : "active") : "completed"
        }
        try await idle.run(idle.request(.final))
        #expect(idle.recorder.stages.contains("Starting on the render PC"))
        #expect(!idle.recorder.stages.contains("Waiting in line on the render PC"))

        // Someone else's job is rendering: ours really waits in line.
        let busy = try PCFixture(frames: 1...1)
        defer { busy.cleanup() }
        busy.fake.listSubmitted = true
        busy.fake.submittedStatus = "queued"
        busy.fake.jobList = [FlamencoJob(id: "theirs", name: "t", status: "active", type: "simple-blender-render")]
        busy.fake.taskList = { n in [FlamencoTask(id: "t1", name: "render", status: n < 3 ? "queued" : "active")] }
        busy.fake.jobPoll = { n in
            if n == 3 { busy.writeRemote(1) }
            return n < 5 ? (n < 3 ? "queued" : "active") : "completed"
        }
        try await busy.run(busy.request(.final))
        #expect(busy.recorder.stages.contains("Waiting in line on the render PC"))
        #expect(!busy.recorder.stages.contains("Starting on the render PC"))

        // Only Shot Review's own cleanup job is queued (after a pause): the PC is idle, so "Starting".
        let ownCleanup = try PCFixture(frames: 1...1)
        defer { ownCleanup.cleanup() }
        ownCleanup.fake.jobList = [FlamencoJob(id: "c1", name: "c", status: "queued", type: "shotreview-cleanup",
                                               metadata: ["submitter": "shot-review"])]
        ownCleanup.fake.taskList = { n in [FlamencoTask(id: "t1", name: "render", status: n < 3 ? "queued" : "active")] }
        ownCleanup.fake.jobPoll = { n in
            if n == 3 { ownCleanup.writeRemote(1) }
            return n < 5 ? (n < 3 ? "queued" : "active") : "completed"
        }
        try await ownCleanup.run(ownCleanup.request(.final))
        #expect(ownCleanup.recorder.stages.contains("Starting on the render PC"))
        #expect(!ownCleanup.recorder.stages.contains("Waiting in line on the render PC"))

        // The job list can't be read: "Starting".
        let unknown = try PCFixture(frames: 1...1)
        defer { unknown.cleanup() }
        unknown.fake.taskList = { n in [FlamencoTask(id: "t1", name: "render", status: n < 3 ? "queued" : "active")] }
        unknown.fake.jobPoll = { n in
            if n == 2 { unknown.fake.jobsError = FlamencoError.server(status: 500, message: "x") }
            if n == 3 { unknown.writeRemote(1) }
            if n == 4 { unknown.fake.jobsError = nil }
            return n < 5 ? (n < 3 ? "queued" : "active") : "completed"
        }
        try await unknown.run(unknown.request(.final))
        #expect(unknown.recorder.stages.contains("Starting on the render PC"))
        #expect(!unknown.recorder.stages.contains("Waiting in line on the render PC"))
    }

    @Test func aSavedStopWithAnUnusableRendersRootIsDroppedAndLogged() async throws {
        let f = try PCFixture(frames: 1...1)
        defer { f.cleanup() }
        let store = PendingCancelStore(paths: f.paths)
        store.add(PendingCancel(jobId: "old-1", shotreviewJob: f.uuid, attempt: 1, rendersRoot: "D:"))
        await store.drain(client: f.fake, timeout: .seconds(2))
        #expect(store.load().isEmpty)
        #expect(f.fake.deleted == ["old-1"])
        #expect(!f.fake.submissions.contains { $0.type == "shotreview-cleanup" })
        let logs = (try? FileManager.default.contentsOfDirectory(at: f.paths.logsDir, includingPropertiesForKeys: nil)) ?? []
        let text = logs.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
        #expect(text.contains("\(f.uuid)-1") && text.contains("isn't a plain drive path"))
    }

    // Live run 3: only listed names are opened; a stale listing is waited out; a name that won't open is backed off

    @Test func framesAreOpenedOnlyWhenListed() async throws {
        let f = try PCFixture(frames: 1...48)
        defer { f.cleanup() }
        // Flamenco says "completed" on poll 2; the listing lags far behind and catches up 6 names per pass.
        let share = LaggingShare { n in n < 3 ? nil : frameNames(1...min(48, (n - 2) * 6)) }
        f.fake.taskList = { _ in [FlamencoTask(id: "t1", name: "render", status: "active")] }
        f.fake.jobPoll = { n in n < 2 ? "active" : "completed" }

        try await f.run(f.request(.final), f.executor(share: share, missingFramesGrace: .seconds(5)))

        #expect(share.violations.isEmpty)
        #expect((1...48).allSatisfy(f.hasLocal))
        #expect(f.recorder.savedLines.count == 48)
        #expect(!f.recorder.stages.contains("Reconnecting…"))
        expectTidied(f, remoteId: "job-1", attempt: 1)
    }

    @Test func staleListingIsWaitedOutAfterCompleted() async throws {
        let f = try PCFixture(frames: 1...48)
        defer { f.cleanup() }
        // Frozen at 20 of 48 names for 40 passes after "completed", then the listing catches up.
        let share = LaggingShare { n in frameNames(1...(n <= 40 ? 20 : 48)) }
        f.fake.taskList = { n in [FlamencoTask(id: "t1", name: "render", status: n < 2 ? "active" : "completed")] }
        f.fake.jobPoll = { n in n < 2 ? "active" : "completed" }

        try await f.run(f.request(.final), f.executor(share: share, missingFramesGrace: .seconds(5)))

        #expect((1...48).allSatisfy(f.hasLocal))
        #expect(share.violations.isEmpty)
        #expect(share.listingCount > 40)
        #expect(f.recorder.stages.contains("Copying frames"))
        #expect(!f.recorder.stages.contains("Reconnecting…"))
        #expect(!f.recorder.stages.contains("Starting on the render PC"))
        expectTidied(f, remoteId: "job-1", attempt: 1)
    }

    @Test func aListedNameThatWontOpenIsBackedOffNotHammered() async throws {
        let f = try PCFixture(frames: 1...3)
        defer { f.cleanup() }
        let share = LaggingShare(refusing: ["0002.png"]) { _ in frameNames(1...3) }
        f.fake.jobPoll = { n in n < 2 ? "active" : "completed" }
        let backoff: Duration = .milliseconds(60)
        let grace: Duration = .milliseconds(500)

        let started = ContinuousClock.now
        let failed = await failure {
            try await f.run(f.request(.final), f.executor(share: share, missingFramesGrace: grace, failedNameBackoff: backoff))
        }

        #expect(failed == RenderQueueError.remoteFramesMissing(1).localizedDescription)
        #expect(started.duration(to: .now) >= grace)
        #expect(f.hasLocal(1) && f.hasLocal(3) && !f.hasLocal(2))
        let tries = share.openTimes.filter { $0.name == "0002.png" }.map(\.at)
        #expect(tries.count >= 2)
        #expect(tries.count <= 12)  // about grace / backoff, not one per 2 ms poll
        for (earlier, later) in zip(tries, tries.dropFirst()) {
            #expect(earlier.duration(to: later) >= backoff)
        }
        #expect(!f.recorder.stages.contains("Reconnecting…"))
        #expect(share.violations.isEmpty)
        #expect(!f.fake.submissions.contains { $0.type == "shotreview-cleanup" })  // its frames stay on the PC
        // …and the job log says where they are.
        let log = try String(contentsOf: f.root.appendingPathComponent("job.log"), encoding: .utf8)
        #expect(log.contains("D:/Flamenco/renders/shotreview/\(f.uuid)-1"))
    }

    @Test func unreachableTimeAfterCompletedDoesNotUseUpTheGrace() async throws {
        let f = try PCFixture(frames: 1...3)
        defer { f.cleanup() }
        // "completed"; usable for 0.1 s (frames 1-2 listed), then the share is away for 2.5 s (2.5 times the 1 s grace),
        // then back, and frame 3 is listed only 0.4 s later. Counting the outage would fail the job before frame 3.
        let t = Timeline()
        let share = LaggingShare(mounted: {
            let e = t.elapsed
            return e < .milliseconds(100) || e >= .milliseconds(2600)
        }) { _ in frameNames(1...(t.elapsed >= .milliseconds(3000) ? 3 : 2)) }
        f.fake.jobPoll = { _ in _ = t.elapsed; return "completed" }

        try await f.run(f.request(.final), f.executor(share: share, missingFramesGrace: .seconds(1)))

        #expect((1...3).allSatisfy(f.hasLocal))
        #expect(f.recorder.stages.contains("Reconnecting…"))
        expectTidied(f, remoteId: "job-1", attempt: 1)
    }

    @Test func managerUnreachableAfterCompletedDoesNotFailTheJob() async throws {
        let f = try PCFixture(frames: 1...3)
        defer { f.cleanup() }
        // "completed" and usable for 0.1 s, then the Manager is gone for 2.5 s, then back; frame 3 is listed 0.4 s later.
        let t = Timeline()
        let share = LaggingShare { _ in frameNames(1...(t.elapsed >= .milliseconds(3000) ? 3 : 2)) }
        f.fake.jobPoll = { _ in
            let e = t.elapsed
            if e >= .milliseconds(100) && e < .milliseconds(2600) { throw FlamencoError.unreachable("Render PC not reachable.") }
            return "completed"
        }

        try await f.run(f.request(.final), f.executor(share: share, missingFramesGrace: .seconds(1)))

        #expect((1...3).allSatisfy(f.hasLocal))
        #expect(f.recorder.stages.contains("Reconnecting…"))
        expectTidied(f, remoteId: "job-1", attempt: 1)
    }

    @Test func aChangeInTheWatchedFolderStartsAPassAtOnce() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        let share = LaggingShare { _ in frameNames(1...2) }
        f.fake.jobPoll = { n in n < 2 ? "active" : "completed" }
        // Polls are 6 s apart: the second pass comes after 3 s (the minimum gap) only if the watch wakes the loop;
        // without it, after 6 s, past the 5 s limit.
        let executor = f.executor(share: share, pollInterval: .seconds(6))
        let runner = Task { try await f.run(f.request(.final), executor, within: .seconds(5)) }
        // The folder is watched only once a listing shows it.
        #expect(await eventually(.seconds(5)) { share.watches.started == 1 })
        #expect(!share.watchedBeforeListed)
        let firing = Task {
            while !Task.isCancelled {
                share.fireChange()
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        defer { firing.cancel() }
        try await runner.value
        #expect((1...2).allSatisfy(f.hasLocal))
        #expect(share.watches == (1, 1))
    }

    @Test func theLiveShareWatchReportsAChangeAndCloses() async throws {
        let f = try PCFixture(frames: 1...1)
        defer { f.cleanup() }
        let folder = f.remoteFolder(attempt: 1)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fired = OSAllocatedUnfairLock(initialState: 0)
        let watch = try #require(FileShareAccess(requireMountPoint: false).watch(folder: folder) { fired.withLock { $0 += 1 } })
        f.writeRemote(1)
        #expect(await eventually(.seconds(3)) { fired.withLock { $0 } > 0 })
        watch.cancel()
        // A folder that isn't there gives no watch.
        #expect(FileShareAccess(requireMountPoint: false).watch(folder: f.root.appendingPathComponent("nope")) { } == nil)
    }

    @Test func aFirstUnreachableAnswerIsAskedAgainOnce() async throws {
        let fake = FakeFlamenco()
        fake.workerList = [FlamencoWorker(id: "w1", name: "render-pc", status: "awake")]
        fake.types = [FlamencoJobType(name: "shotreview-render", scriptVersion: FlamencoRenderExecutor.jobScriptVersion)]
        fake.versionFailures = 1
        let checker = RenderPCChecker(makeClient: { _ in fake }, mounter: AlwaysMounted(), retryDelay: .milliseconds(50))
        #expect(await checker.status(settings: RenderPCSettings()).state == .ready)
        #expect(fake.calls.filter { $0 == "version" }.count == 2)

        let down = FakeFlamenco()
        down.versionFailures = 5
        let downChecker = RenderPCChecker(makeClient: { _ in down }, mounter: AlwaysMounted(), retryDelay: .milliseconds(50))
        #expect(await downChecker.status(settings: RenderPCSettings()).state == .unreachable)
        #expect(down.calls.filter { $0 == "version" }.count == 2)
    }

    @Test func framesAreFollowedWhereTheShareIsActuallyMounted() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        // The share came back as "Renders-1": the configured path is empty, the frames are under the other mount.
        struct ElsewhereMounted: ShareMounting {
            let point: String
            func ensureMounted(sharePath: String, shareURL: String) async -> Bool { true }
            func mountPoint(sharePath: String, shareURL: String) -> String? { point }
        }
        let elsewhere = f.root.appendingPathComponent("Renders-1", isDirectory: true)
        let folder = elsewhere.appendingPathComponent("shotreview/\(f.uuid)-1", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try minimalPNG.write(to: folder.appendingPathComponent("0001.png"))
        try minimalPNG.write(to: folder.appendingPathComponent("0002.png"))
        f.fake.jobPoll = { n in n < 2 ? "active" : "completed" }

        try await f.run(f.request(.final), f.executor(mounter: ElsewhereMounted(point: elsewhere.path)))

        #expect(f.hasLocal(1) && f.hasLocal(2))
    }

    @Test func aFinishedTaskNeverShowsStartingOrWaiting() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        f.fake.jobList = [FlamencoJob(id: "theirs", name: "t", status: "queued", type: "simple-blender-render")]
        // The render task is done while the job itself still reads "active" for a few polls.
        f.fake.taskList = { n in [FlamencoTask(id: "t1", name: "render", status: n < 2 ? "active" : "completed")] }
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1); f.writeRemote(2) }
            return n < 5 ? "active" : "completed"
        }
        try await f.run(f.request(.final))
        #expect(!f.recorder.stages.contains("Starting on the render PC"))
        #expect(!f.recorder.stages.contains("Waiting in line on the render PC"))
        #expect(f.hasLocal(1) && f.hasLocal(2))
    }

    // Round 4

    @Test func aDetachDuringTheLastCopyAfterCompletedSendsNothing() async throws {
        let f = try PCFixture(frames: 1...1)
        defer { f.cleanup() }
        let recorder = f.recorder
        // The app quits while the very last frame is being copied after "completed".
        struct DetachingShare: RenderPCShareAccess {
            let onCopy: @Sendable () -> Void
            func listPNGs(in folder: URL, shareRoot: URL) throws -> [String: Int64]? { ["0001.png": Int64(minimalPNG.count)] }
            func copy(_ source: URL, to destination: URL) throws {
                onCopy()
                try minimalPNG.write(to: destination)
            }
        }
        f.fake.jobPoll = { _ in "completed" }
        let share = DetachingShare { recorder.handle?.detach() }
        let result = await outcome(of: Task { try await f.run(f.request(.final), f.executor(share: share)) })

        #expect(isCancellation(result))
        #expect(f.fake.deleted.isEmpty)
        #expect(!f.fake.submissions.contains { $0.type == "shotreview-cleanup" })
        #expect(f.fake.statusChanges.isEmpty)
    }

    @Test func aBadFrameThatNeverChangesIsBackedOffAndLoggedOnce() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        let share = LaggingShare(truncating: ["0002.png"]) { _ in frameNames(1...2) }
        f.fake.jobPoll = { n in n < 2 ? "active" : "completed" }
        let backoff: Duration = .milliseconds(60)

        let failed = await failure {
            try await f.run(f.request(.final), f.executor(share: share, missingFramesGrace: .milliseconds(500),
                                                         truncatedNameBackoff: backoff))
        }

        #expect(failed == RenderQueueError.remoteFramesMissing(1).localizedDescription)
        let tries = share.openTimes.filter { $0.name == "0002.png" }.map(\.at)
        #expect(tries.count >= 2 && tries.count <= 12)
        for (earlier, later) in zip(tries, tries.dropFirst()) {
            #expect(earlier.duration(to: later) >= backoff)
        }
        let log = try String(contentsOf: f.root.appendingPathComponent("job.log"), encoding: .utf8)
        #expect(log.components(separatedBy: "0002.png wasn't complete").count - 1 == 1)
    }

    @Test func watchNudgesNeverPassMoreOftenThanHalfThePollInterval() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        let share = LaggingShare { _ in [] }
        f.fake.taskList = { _ in [FlamencoTask(id: "t1", name: "render", status: "active")] }
        f.fake.jobPoll = { _ in "active" }
        let runner = Task { try await f.run(f.request(.final), f.executor(share: share, pollInterval: .milliseconds(200)),
                                            within: .seconds(10)) }
        #expect(await eventually(.seconds(5)) { share.watches.started == 1 })
        let before = share.listingCount
        let started = ContinuousClock.now
        // A folder that changes all the time.
        while started.duration(to: .now) < .seconds(1) {
            share.fireChange()
            try await Task.sleep(for: .milliseconds(2))
        }
        let passes = share.listingCount - before
        f.recorder.handle?.detach()
        _ = await outcome(of: runner)
        // At most one pass per 100 ms (half the poll interval), plus the one in progress.
        #expect(passes <= 12, "\(passes) passes in 1 s")
        #expect(passes >= 4)  // the nudges still bring passes forward
    }

    @Test func timeWaitingForTheProjectDriveIsNotUsableTime() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        let away = f.root.appendingPathComponent("Frames-away")
        let back = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
        // "completed": frame 1 arrives, then the project drive is away for 1.5 s (1.5 times the grace); frame 2 is
        // listed 0.3 s after it is back. Counting the time away would fail the job on the first pass back.
        let share = LaggingShare { _ in
            let listed = back.withLock { $0.map { $0.duration(to: .now) >= .milliseconds(300) } ?? false }
            return frameNames(1...(listed ? 2 : 1))
        }
        f.fake.jobPoll = { n in
            if n == 2 {
                try? FileManager.default.moveItem(at: f.localDir, to: away)
                FileManager.default.createFile(atPath: f.localDir.path, contents: Data("not a folder".utf8))
                Task.detached {
                    try? await Task.sleep(for: .milliseconds(1500))
                    try? FileManager.default.removeItem(at: f.localDir)
                    try? FileManager.default.moveItem(at: away, to: f.localDir)
                    back.withLock { $0 = .now }
                }
            }
            return "completed"
        }

        try await f.run(f.request(.final), f.executor(share: share, missingFramesGrace: .seconds(1)))

        #expect(f.hasLocal(1) && f.hasLocal(2))
        #expect(f.recorder.stages.contains("Waiting for the project drive to reconnect"))
    }

    @Test func alternatingUsableAndUnreachablePassesStillEndAJobWithMissingFrames() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        let calls = OSAllocatedUnfairLock(initialState: 0)
        // Every other listing finds the share unmounted; frame 2 never shows up.
        let share = LaggingShare(mounted: { calls.withLock { $0 += 1; return $0 % 2 == 0 } }) { _ in frameNames(1...1) }
        f.fake.jobPoll = { _ in "completed" }

        let failed = await failure {
            try await f.run(f.request(.final), f.executor(share: share, missingFramesGrace: .milliseconds(100)),
                            within: .seconds(20))
        }
        #expect(failed == RenderQueueError.remoteFramesMissing(1).localizedDescription)
    }

    @Test func theStageSaysReconnectingOnTheFirstUnusablePassAndClearsOnTheFirstUsableOne() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        let calls = OSAllocatedUnfairLock(initialState: 0)
        // Listings 3-5 find the share unmounted while the PC renders; the Manager answers throughout.
        let share = LaggingShare(mounted: {
            calls.withLock { $0 += 1; return !(3...5).contains($0) }
        }) { n in n < 8 ? [] : frameNames(1...2) }
        let recorder = f.recorder
        let seen = OSAllocatedUnfairLock<[Int: String?]>(initialState: [:])
        f.fake.taskList = { _ in [FlamencoTask(id: "t1", name: "render", status: "active")] }
        f.fake.jobPoll = { n in
            let last = recorder.stages.last ?? nil
            seen.withLock { $0[n] = last }
            return n < 10 ? "active" : "completed"
        }

        // A Manager that answers means only the share is away: retried within two poll intervals, not after the
        // growing back-off (1 s, 2 s, … here), so recovery is prompt.
        let started = ContinuousClock.now
        try await f.run(f.request(.final), f.executor(share: share, reconnectDelay: .seconds(1)))
        #expect(started.duration(to: .now) < .seconds(1))

        let stages = seen.withLock { $0 }
        // Pass 3 found the share away: "Reconnecting…" by the start of pass 4, and through pass 5.
        #expect(stages[4] == .some("Reconnecting…"))
        #expect(stages[5] == .some("Reconnecting…"))
        #expect(stages[6] == .some("Reconnecting…"))
        // Pass 6 was usable again: cleared by the start of pass 7.
        #expect(stages[7] == .some(nil))
        // Never cleared in between (it used to flash empty during every pass while the share was away).
        #expect(recorder.stages.filter { $0 == "Reconnecting…" }.count == 1)
        let after = recorder.stages.drop(while: { $0 != "Reconnecting…" })
        #expect(Array(after.prefix(2)) == ["Reconnecting…", nil])
    }

    @Test func theAppLogTellsTheFollowsKeyMoments() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        let share = LaggingShare { n in n < 3 ? [] : frameNames(1...2) }
        f.fake.taskList = { n in [FlamencoTask(id: "t1", name: "render", status: n < 2 ? "queued" : "active")] }
        f.fake.jobPoll = { n in n < 4 ? "active" : "completed" }
        try await f.run(f.request(.final), f.executor(share: share))
        let logs = (try? FileManager.default.contentsOfDirectory(at: f.paths.logsDir, includingPropertiesForKeys: nil)) ?? []
        let lines = logs.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
            .split(separator: "\n").filter { $0.contains("[render-pc]") }.map(String.init)
        func has(_ text: String) -> Bool { lines.contains { $0.contains(text) } }
        #expect(has("Following render PC job job-1 (attempt 1)"))
        #expect(has("frames folder is listed"))
        #expect(has("Watching the frames folder"))
        #expect(has("Stopped watching the frames folder"))
        #expect(has("Stage: Starting on the render PC"))
        #expect(has("Job completed on the render PC"))
        #expect(lines.count < 20, "no per-pass lines: \(lines.count)")
    }

    // MARK: Finish review fixes

    // A1: a follow that ends normally has tidied the PC; the queue must forget the Flamenco id before the encode.
    @Test func aFinishedFollowReportsTheRemoteJobEnded() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1); f.writeRemote(2) }
            return "completed"
        }
        try await f.run(f.request(.final))
        #expect(f.recorder.remoteJobs.last == "nil@1")

        // A re-attach that finishes says so too.
        let g = try PCFixture(frames: 1...1)
        defer { g.cleanup() }
        g.writeRemote(1, attempt: 2)
        g.fake.jobPoll = { _ in "completed" }
        try await g.run(g.request(.final, remoteJobId: "job-7", remoteAttempt: 2))
        #expect(g.recorder.remoteJobs == ["nil@2"])
    }

    // A1: a relaunch finds the job gone (it was tidied before the quit) and every frame on the Mac: done, not cancelled.
    @Test func aJobGoneOnReattachWithEveryFrameHereFinishes() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        f.writeLocal(1)
        f.writeLocal(2)
        f.fake.jobPoll = { _ in throw FlamencoError.notFound }
        try await f.run(f.request(.final, remoteJobId: "job-5", remoteAttempt: 1))
        #expect(f.recorder.remoteJobs.last == "nil@1")

        // A frame still missing: it was cancelled or deleted on the PC.
        let g = try PCFixture(frames: 1...2)
        defer { g.cleanup() }
        g.writeLocal(1)
        g.fake.jobPoll = { _ in throw FlamencoError.notFound }
        #expect(await failure { try await g.run(g.request(.final, remoteJobId: "job-5", remoteAttempt: 1)) }
            == RenderQueueError.remoteCancelled.localizedDescription)
    }

    // A9: one sequence for "cancel if live, delete, clean the folder".
    @Test func retireCancelsDeletesAndCleansOrSaysWhatStoppedIt() async throws {
        let cleanup = FlamencoRenderExecutor.RetireCleanup(folder: "x-1", rendersRoot: "D:/Flamenco/renders", metadata: [:])
        let fake = FakeFlamenco()
        #expect(await FlamencoRenderExecutor.retire(
            jobs: [("a", true), ("b", false)], cleanup: cleanup, client: fake, timeout: .seconds(2)) == .done)
        #expect(fake.statusChanges.map(\.jobId) == ["a"])
        #expect(fake.deleted == ["a", "b"])
        #expect(fake.submissions.map { $0.settings["folder"] } == [.string("x-1")])

        let offline = FakeFlamenco()
        offline.setStatusError = FlamencoError.unreachable("Render PC not reachable.")
        #expect(await FlamencoRenderExecutor.retire(
            jobs: [("a", true)], cleanup: cleanup, client: offline, timeout: .seconds(2)) == .unreachable)
        #expect(offline.deleted.isEmpty && offline.submissions.isEmpty)

        let badRoot = FakeFlamenco()
        let unusable = FlamencoRenderExecutor.RetireCleanup(folder: "x-1", rendersRoot: "D:/a;b", metadata: [:])
        #expect(await FlamencoRenderExecutor.retire(
            jobs: [("a", false)], cleanup: unusable, client: badRoot, timeout: .seconds(2)) == .unusableRoot)
        #expect(badRoot.deleted == ["a"] && badRoot.submissions.isEmpty)
    }

    // B1: the last copy before tidying takes every complete listed frame, even one listed for the first time.
    @Test func framesListedOnlyAtTheEndAreCopiedBeforeTidying() async throws {
        // Cancelled on the PC: frames 1 and 2 show up in the same pass that sees "canceled".
        let cancelled = try PCFixture(frames: 1...3)
        defer { cancelled.cleanup() }
        cancelled.fake.jobPoll = { n in
            if n == 2 { cancelled.writeRemote(1); cancelled.writeRemote(2) }
            return n < 2 ? "active" : "canceled"
        }
        #expect(await failure { try await cancelled.run(cancelled.request(.final)) }
            == RenderQueueError.remoteCancelled.localizedDescription)
        #expect(cancelled.hasLocal(1) && cancelled.hasLocal(2))

        // Stopped in Shot Review: a frame that finished since the last pass is kept; a half-written one isn't.
        let stopped = try PCFixture(frames: 1...3)
        defer { stopped.cleanup() }
        let recorder = stopped.recorder
        stopped.fake.jobPoll = { n in
            if n == 2 {
                stopped.writeRemote(1)
                stopped.writeRemote(2, bytes: 30)
                recorder.handle?.terminate()
            }
            return "active"
        }
        let request = stopped.request(.final)
        #expect(isCancellation(await outcome(of: Task { try await stopped.run(request) })))
        #expect(stopped.hasLocal(1))
        #expect(!stopped.hasLocal(2))
        expectTidied(stopped, remoteId: "job-1", attempt: 1)
    }

    // B2: the result waits for the end of the helper's output, so its last lines (the checkout) are never lost.
    @Test func thePackResultWaitsForTheLastLinesOfOutput() async throws {
        let f = try PCFixture()
        defer { f.cleanup() }
        // A burst of output, then the checkout lines, then an immediate exit: many runs, every one packed.
        let blender = try fakeBlender(f, """
        i=0; while [ $i -lt 400 ]; do i=$((i+1)); echo "[shotreview] upload $i/400 \
        padding-padding-padding-padding-padding-padding-padding-padding-padding-padding-padding-padding"; done
        echo "[shotreview] checkout shotreview/x"
        echo "[shotreview] blend Film/TestFilm.blend"
        """)
        let runner = BlenderPackRunner(paths: f.paths, inactivityLimit: .seconds(10))
        var lost = 0
        for _ in 0..<25 {
            do {
                let result = try await runner.pack(packRequest(f, blender: blender), onStarted: { _ in }, onProgress: { _, _ in })
                if result.checkoutPath != "shotreview/x" { lost += 1 }
            } catch {
                lost += 1
            }
        }
        #expect(lost == 0)
    }

    // B4: a live job carrying this job's labels is taken over only if this Mac sent it.
    @Test func onlyJobsThisMacSentAreAdoptedOrRemoved() async throws {
        let f = try PCFixture(frames: 1...2)
        defer { f.cleanup() }
        let labels = ["submitter": "shot-review", "shotreview_job": f.uuid, "attempt": "4", "revision": "2"]
        f.fake.jobList = [
            // Someone else's copy of the labels, rendering their own scene.
            FlamencoJob(id: "planted", name: "p", status: "active", type: "shotreview-render", metadata: labels,
                        settings: ["blendfile": "{jobs}/theirs/x.blend"]),
            // The labels and this job's id, but a lookalike checkout name.
            FlamencoJob(id: "lookalike", name: "l", status: "queued", type: "shotreview-render",
                        metadata: labels.merging(["attempt": "3"]) { $1 },
                        settings: ["blendfile": "{jobs}/shotreview/\(f.uuid)evil/x.blend"]),
        ]
        f.fake.jobPoll = { n in
            if n == 1 { f.writeRemote(1, attempt: 5); f.writeRemote(2, attempt: 5) }
            return "completed"
        }
        try await f.run(f.request(.final))

        // Not followed, not cancelled, not deleted; a new attempt above theirs was sent instead.
        #expect(f.fake.submissions.first?.type == "shotreview-render")
        #expect(f.fake.submissions.first?.metadata["attempt"] == "5")
        #expect(!f.fake.statusChanges.contains { $0.jobId == "planted" || $0.jobId == "lookalike" })
        #expect(!f.fake.deleted.contains("planted") && !f.fake.deleted.contains("lookalike"))
        let log = try String(contentsOf: f.root.appendingPathComponent("job.log"), encoding: .utf8)
        #expect(log.contains("Left render PC job planted alone"))

        // A job whose settings the list doesn't show is still ours when this Mac watches its attempt.
        let g = try PCFixture(frames: 1...2)
        defer { g.cleanup() }
        g.fake.jobList = [FlamencoJob(id: "watched", name: "w", status: "active", type: "shotreview-render",
                                      metadata: ["submitter": "shot-review", "shotreview_job": g.uuid, "attempt": "1", "revision": "2"])]
        PendingCancelStore(paths: g.paths).add(PendingCancel(jobId: nil, shotreviewJob: g.uuid, attempt: 1, rendersRoot: "D:/Flamenco/renders"))
        g.fake.jobPoll = { n in
            if n == 1 { g.writeRemote(1, attempt: 1); g.writeRemote(2, attempt: 1) }
            return "completed"
        }
        try await g.run(g.request(.final))
        #expect(g.recorder.remoteJobs.first == "watched@1")
        #expect(!g.fake.submissions.contains { $0.type == "shotreview-render" })
    }
}
