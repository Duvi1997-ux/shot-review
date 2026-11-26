import CoreGraphics
import Foundation
import ImageIO
import os
@testable import ShotReviewCore
import Testing
import UniformTypeIdentifiers

// Two render lanes (This Mac, Render PC) in RenderQueue (Task 6 of the render PC plan).

// MARK: - Test Doubles

/// An executor whose renders block until the test releases them, so "both lanes run at once" can be
/// asserted without timing. A released render writes tiny PNGs (the queue encodes them afterwards).
private final class GatedExecutor: RenderExecutor, @unchecked Sendable {
    enum Signal: Sendable {
        case release
        case terminate
        case detach
        /// The render fails the way a job cancelled on the PC does.
        case fail
        /// The render fails for a reason that doesn't end the remote job (it stays live on the PC).
        case failLocally
        /// The executor ends the remote job itself (reports a nil id), then fails.
        case failAfterEnding
        /// The render failed on the PC; its log said something.
        case failOnPC
    }

    private struct State: Sendable {
        var gates: [UUID: AsyncStream<Signal>.Continuation] = [:]
        var started: [UUID] = []
        var requests: [UUID: RenderExecutionRequest] = [:]
        var active: Set<UUID> = []
        var maxConcurrent = 0
        var terminated: [UUID] = []
        var detached: [UUID] = []
        var availabilityCalls = 0
        var holdAvailabilityCalls: Int
        var heldAvailability: [CheckedContinuation<Void, Never>] = []
        var cancelledRemoteIds: [String] = []
    }

    private let lock: OSAllocatedUnfairLock<State>
    private let availabilityResult: RenderAvailability

    init(availability: RenderAvailability = .available, holdAvailabilityCalls: Int = 0) {
        self.availabilityResult = availability
        self.lock = OSAllocatedUnfairLock(initialState: State(holdAvailabilityCalls: holdAvailabilityCalls))
    }

    var started: [UUID] { lock.withLock { $0.started } }
    var maxConcurrent: Int { lock.withLock { $0.maxConcurrent } }
    var terminated: [UUID] { lock.withLock { $0.terminated } }
    var detached: [UUID] { lock.withLock { $0.detached } }
    var availabilityCalls: Int { lock.withLock { $0.availabilityCalls } }
    var heldAvailabilityCount: Int { lock.withLock { $0.heldAvailability.count } }
    var cancelledRemoteIds: [String] { lock.withLock { $0.cancelledRemoteIds } }

    func isActive(_ id: UUID) -> Bool { lock.withLock { $0.active.contains(id) } }
    func request(_ id: UUID) -> RenderExecutionRequest? { lock.withLock { $0.requests[id] } }

    func release(_ id: UUID) {
        _ = lock.withLock { $0.gates[id] }?.yield(.release)
    }

    func fail(_ id: UUID) {
        _ = lock.withLock { $0.gates[id] }?.yield(.fail)
    }

    func send(_ signal: Signal, to id: UUID) {
        _ = lock.withLock { $0.gates[id] }?.yield(signal)
    }

    func cancelRemoteJob(id: String, settings: AppSettings) async {
        lock.withLock { $0.cancelledRemoteIds.append(id) }
    }

    func releaseAvailability() {
        let held = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
            let held = state.heldAvailability
            state.heldAvailability = []
            return held
        }
        held.forEach { $0.resume() }
    }

    fileprivate func record(_ signal: Signal, for id: UUID) {
        lock.withLock { state in
            switch signal {
            case .terminate: state.terminated.append(id)
            case .detach: state.detached.append(id)
            case .release, .fail, .failLocally, .failAfterEnding, .failOnPC: break
            }
        }
    }

    func availability(kind: RenderJobKind, settings: AppSettings) async -> RenderAvailability {
        let hold = lock.withLock { state -> Bool in
            state.availabilityCalls += 1
            guard state.holdAvailabilityCalls > 0 else { return false }
            state.holdAvailabilityCalls -= 1
            return true
        }
        if hold {
            await withCheckedContinuation { continuation in
                lock.withLock { $0.heldAvailability.append(continuation) }
            }
        }
        return availabilityResult
    }

    func execute(
        request: RenderExecutionRequest,
        onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
        onOutputLine: @escaping @Sendable (String) -> Void
    ) async throws {
        let id = request.job.id
        let (stream, gate) = AsyncStream<Signal>.makeStream()
        lock.withLock { state in
            state.gates[id] = gate
            state.started.append(id)
            state.requests[id] = request
            state.active.insert(id)
            state.maxConcurrent = max(state.maxConcurrent, state.active.count)
        }
        defer {
            lock.withLock { state in
                state.active.remove(id)
                state.gates[id] = nil
            }
        }

        onStarted(GateHandle(id: id, gate: gate, executor: self))

        for await signal in stream {
            switch signal {
            case .release:
                let outDir = URL(fileURLWithPath: request.config.outputDir, isDirectory: true)
                try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
                for frame in request.config.frameStart...request.config.frameEnd {
                    try writeLanePNG(to: outDir.appendingPathComponent(String(format: "%04d.png", frame)))
                }
                return
            case .terminate:
                throw RenderQueueError.blenderExited(code: 15, detail: "Terminated by the test")
            case .detach:
                return
            case .fail:
                throw RenderQueueError.remoteCancelled
            case .failLocally:
                throw RenderQueueError.blenderExited(code: 1, detail: "Local trouble")
            case .failAfterEnding:
                request.onRemoteJob?(nil, request.job.remoteAttempt)
                throw RenderQueueError.blenderExited(code: 1, detail: "Failed on the PC")
            case .failOnPC:
                request.onRemoteJob?(nil, request.job.remoteAttempt)
                throw RenderQueueError.renderPCFailed(logExcerpt: "Render PC has Blender 5.2,\nthis Mac has 5.3.\u{7}")
            }
        }
        throw CancellationError()
    }
}

private final class GateHandle: RenderRunningProcess, @unchecked Sendable {
    private let id: UUID
    private let gate: AsyncStream<GatedExecutor.Signal>.Continuation
    private weak var executor: GatedExecutor?

    init(id: UUID, gate: AsyncStream<GatedExecutor.Signal>.Continuation, executor: GatedExecutor) {
        self.id = id
        self.gate = gate
        self.executor = executor
    }

    func terminate() {
        executor?.record(.terminate, for: id)
        gate.yield(.terminate)
    }

    func detach() {
        executor?.record(.detach, for: id)
        gate.yield(.detach)
    }
}

private func writeLanePNG(to url: URL) throws {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: 32,
        height: 18,
        bitsPerComponent: 8,
        bytesPerRow: 32 * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw NoteImageCompositorError.graphicsContextFailed
    }
    ctx.setFillColor(red: 0.3, green: 0.6, blue: 0.2, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 18))
    guard let image = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else {
        throw NoteImageCompositorError.encodingFailed("test PNG")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw NoteImageCompositorError.encodingFailed("test PNG")
    }
}

private actor Broadcasts {
    private(set) var lastJobs: [RenderJob] = []

    func record(_ jobs: [RenderJob]) {
        lastJobs = jobs
    }
}

/// Holds every `resolveFilm` call until the test opens the gate (the film's drive is slow to answer).
private final class ResolveGate: @unchecked Sendable {
    private let lock = NSLock()
    private var open = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    var waitingCount: Int { lock.withLock { waiting.count } }

    func pass() async {
        await withCheckedContinuation { continuation in
            let proceed: Bool = lock.withLock {
                if open { return true }
                waiting.append(continuation)
                return false
            }
            if proceed { continuation.resume() }
        }
    }

    func openGate() {
        let released: [CheckedContinuation<Void, Never>] = lock.withLock {
            open = true
            defer { waiting.removeAll() }
            return waiting
        }
        released.forEach { $0.resume() }
    }
}

// MARK: - Fixture

private struct LaneFixture {
    let root: URL
    let paths: AppPaths
    let film: Film
    let mac: GatedExecutor
    let pc: GatedExecutor?
    let broadcasts: Broadcasts
    let queue: RenderQueue
    /// Whether `resolveFilm` finds the film (false: its drive is unmounted).
    let filmReachable: OSAllocatedUnfairLock<Bool>
    let resolveCount: OSAllocatedUnfairLock<Int>

    static func make(
        _ label: String,
        remote: Bool = true,
        pcAvailability: RenderAvailability = .available,
        holdAvailabilityCalls: Int = 0,
        filmReachable reachable: Bool = true,
        remoteHoldInterval: Duration = .seconds(15),
        resolveGate: ResolveGate? = nil
    ) throws -> LaneFixture {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("shotreview-lanes-\(label)-\(UUID().uuidString)", isDirectory: true)
        let filmDir = root.appendingPathComponent("Film", isDirectory: true)
        try fm.createDirectory(at: filmDir, withIntermediateDirectories: true)
        let blendURL = filmDir.appendingPathComponent("TestFilm.blend")
        try Data("BLEND".utf8).write(to: blendURL)

        let shots = (1...4).map { n in
            Shot(
                name: "sh0\(n)0",
                order: n,
                blendFile: "TestFilm.blend",
                scene: "Scene",
                camera: "Cam\(n)",
                frameStart: n * 10,
                frameEnd: n * 10 + 1
            )
        }
        let film = Film(
            name: "TestFilm",
            mainBlendPath: blendURL.path,
            folder: filmDir.path,
            resolution: Resolution(width: 32, height: 18),
            shots: shots
        )

        let paths = AppPaths(appSupportDir: root.appendingPathComponent("AppSupport", isDirectory: true))
        let mac = GatedExecutor()
        let pc = remote ? GatedExecutor(availability: pcAvailability, holdAvailabilityCalls: holdAvailabilityCalls) : nil
        let broadcasts = Broadcasts()
        let filmReachable = OSAllocatedUnfairLock(initialState: reachable)
        let resolveCount = OSAllocatedUnfairLock(initialState: 0)
        let callbacks = RenderQueueCallbacks(
            resolveFilm: { id in
                resolveCount.withLock { $0 += 1 }
                await resolveGate?.pass()
                return id == film.id && filmReachable.withLock({ $0 }) ? film : nil
            },
            resolveSettings: { AppSettings() },
            onJobsUpdated: { jobs, _ in await broadcasts.record(jobs) },
            onShotRendered: { _ in }
        )
        let queue = RenderQueue(
            paths: paths,
            executor: mac,
            scriptURLOverride: root.appendingPathComponent("render_shot.py"),
            callbacks: callbacks,
            remoteExecutor: pc,
            remoteHoldInterval: remoteHoldInterval
        )
        return LaneFixture(
            root: root, paths: paths, film: film, mac: mac, pc: pc, broadcasts: broadcasts, queue: queue,
            filmReachable: filmReachable, resolveCount: resolveCount
        )
    }

    func job(_ shotName: String, _ kind: RenderJobKind, on target: RenderTarget, remoteJobId: String? = nil) -> RenderJob {
        let shot = film.shots.first { $0.name == shotName }!
        return RenderJob(
            filmId: film.id,
            shotId: shot.id,
            shotName: shotName,
            kind: kind,
            revision: 1,
            totalFrames: shot.frameCount,
            target: target,
            remoteJobId: remoteJobId
        )
    }

    func enqueue(_ jobs: RenderJob...) async -> [RenderJob] {
        await queue.enqueue(jobs)
    }

    func status(_ id: UUID) async -> RenderJobStatus? {
        await queue.getJob(id: id)?.status
    }

    func all(_ ids: [UUID], are status: RenderJobStatus) async -> Bool {
        let jobs = await queue.getJobs()
        return ids.allSatisfy { id in jobs.first { $0.id == id }?.status == status }
    }

    func framesDir(for job: RenderJob) -> URL {
        AppPaths.shotFramesDir(forMainBlendPath: film.mainBlendPath, shotId: job.shotId, kind: job.kind, revision: job.revision)
    }

    func cleanup() async {
        await queue.stop()
        try? FileManager.default.removeItem(at: root)
    }
}

/// Polls `condition` until it holds or `timeout` passes; returns whether it held.
private func waitUntil(timeout: Double = 15, _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

// MARK: - Tests

@Suite("Render PC lanes in RenderQueue")
struct RenderPCLanesTests {

    @Test("A render PC final and a Mac preview run at the same time")
    func pcFinalAndMacPreviewRunTogether() async throws {
        let fx = try LaneFixture.make("together")
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)

        let jobs = await fx.enqueue(fx.job("sh010", .final, on: .renderPC), fx.job("sh020", .preview, on: .thisMac))
        let final = jobs[0], preview = jobs[1]
        #expect(final.target == .renderPC)

        let bothRunning = await waitUntil { pc.isActive(final.id) && fx.mac.isActive(preview.id) }
        #expect(bothRunning)
        #expect(await fx.status(final.id) == .running)
        #expect(await fx.status(preview.id) == .running)
        #expect(fx.mac.started == [preview.id])
        #expect(pc.started == [final.id])

        // The remote request carries the settings and still has the Blender path (the packer needs it).
        let request = try #require(pc.request(final.id))
        #expect(request.settings == AppSettings())
        #expect(request.blenderPath == AppSettings().blenderPath)

        pc.release(final.id)
        fx.mac.release(preview.id)
        let done = await waitUntil { await fx.all([final.id, preview.id], are: .completed) }
        #expect(done)
        #expect(await fx.queue.getJob(id: final.id)?.target == .renderPC)
    }

    @Test("Two Mac jobs still run one at a time")
    func twoMacJobsStillRunOneAtATime() async throws {
        let fx = try LaneFixture.make("mac-serial")
        defer { Task { await fx.cleanup() } }

        let jobs = await fx.enqueue(fx.job("sh010", .preview, on: .thisMac), fx.job("sh020", .preview, on: .thisMac))
        let first = jobs[0], second = jobs[1]

        #expect(await waitUntil { fx.mac.isActive(first.id) })
        #expect(await fx.status(second.id) == .queued)
        #expect(fx.pc?.started.isEmpty == true)

        fx.mac.release(first.id)
        #expect(await waitUntil { fx.mac.isActive(second.id) })
        #expect(await fx.status(first.id) == .completed)
        fx.mac.release(second.id)
        #expect(await waitUntil { await fx.status(second.id) == .completed })
        #expect(fx.mac.maxConcurrent == 1)
    }

    @Test("Inside each lane, previews go before finals")
    func previewsGoFirstInEachLane() async throws {
        let fx = try LaneFixture.make("order")
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)

        let busy = await fx.enqueue(fx.job("sh010", .final, on: .thisMac), fx.job("sh020", .final, on: .renderPC))
        let macBusy = busy[0], pcBusy = busy[1]
        #expect(await waitUntil { fx.mac.isActive(macBusy.id) && pc.isActive(pcBusy.id) })

        let waiting = await fx.enqueue(
            fx.job("sh030", .final, on: .thisMac),
            fx.job("sh040", .preview, on: .thisMac),
            fx.job("sh040", .final, on: .renderPC),
            fx.job("sh030", .preview, on: .renderPC)
        )
        let macFinal = waiting[0], macPreview = waiting[1], pcFinal = waiting[2], pcPreview = waiting[3]

        fx.mac.release(macBusy.id)
        pc.release(pcBusy.id)
        #expect(await waitUntil { fx.mac.isActive(macPreview.id) && pc.isActive(pcPreview.id) })
        fx.mac.release(macPreview.id)
        pc.release(pcPreview.id)
        #expect(await waitUntil { fx.mac.isActive(macFinal.id) && pc.isActive(pcFinal.id) })
        fx.mac.release(macFinal.id)
        pc.release(pcFinal.id)
        #expect(await waitUntil { await fx.all([macFinal.id, pcFinal.id], are: .completed) })

        #expect(fx.mac.started == [macBusy.id, macPreview.id, macFinal.id])
        #expect(pc.started == [pcBusy.id, pcPreview.id, pcFinal.id])
        #expect(fx.mac.maxConcurrent == 1)
        #expect(pc.maxConcurrent == 1)
    }

    @Test("An unusable render PC sends the job to this Mac with a notice; a job cancelled during the check stays cancelled")
    func unavailablePCFallsBackWithNotice() async throws {
        let notice = "Render PC not reachable. Rendering on this Mac."
        let fx = try LaneFixture.make("fallback", pcAvailability: .unavailable(notice: notice), holdAvailabilityCalls: 1)
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)

        // 1. Cancelled while the check is in flight: the answer must not revive it.
        let cancelled = await fx.enqueue(fx.job("sh010", .final, on: .renderPC))[0]
        #expect(await waitUntil { pc.heldAvailabilityCount == 1 })
        #expect(await fx.status(cancelled.id) == .queued)
        _ = try await fx.queue.cancelJob(id: cancelled.id)
        pc.releaseAvailability()

        // 2. The next PC job falls back to this Mac and runs there.
        let fallsBack = await fx.enqueue(fx.job("sh020", .final, on: .renderPC))[0]
        #expect(await waitUntil { fx.mac.isActive(fallsBack.id) })
        let moved = try #require(await fx.queue.getJob(id: fallsBack.id))
        #expect(moved.target == .thisMac)
        #expect(moved.notice == notice)
        #expect(moved.status == .running)

        let stillCancelled = try #require(await fx.queue.getJob(id: cancelled.id))
        #expect(stillCancelled.status == .cancelled)
        #expect(stillCancelled.target == .renderPC)
        #expect(stillCancelled.notice == nil)
        #expect(pc.started.isEmpty)
        #expect(pc.availabilityCalls == 2)
        #expect(!fx.mac.started.contains(cancelled.id))

        fx.mac.release(fallsBack.id)
        #expect(await waitUntil { await fx.status(fallsBack.id) == .completed })
        #expect(await fx.queue.getJob(id: fallsBack.id)?.notice == notice)
    }

    @Test("A job already on the render PC never falls back")
    func jobWithRemoteIdNeverFallsBack() async throws {
        let fx = try LaneFixture.make(
            "remote-id",
            pcAvailability: .unavailable(notice: "Render PC not reachable. Rendering on this Mac.")
        )
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)

        let job = await fx.enqueue(fx.job("sh010", .final, on: .renderPC, remoteJobId: "flamenco-1"))[0]
        #expect(await waitUntil { pc.isActive(job.id) })
        #expect(pc.availabilityCalls == 0)
        #expect(pc.request(job.id)?.job.remoteJobId == "flamenco-1")
        let running = try #require(await fx.queue.getJob(id: job.id))
        #expect(running.target == .renderPC)
        #expect(running.notice == nil)
        #expect(fx.mac.started.isEmpty)

        pc.release(job.id)
        #expect(await waitUntil { await fx.status(job.id) == .completed })
    }

    @Test("Without a remote executor the queue has one lane, as before")
    func noRemoteExecutorMeansSingleLane() async throws {
        let fx = try LaneFixture.make("single", remote: false)
        defer { Task { await fx.cleanup() } }
        #expect(await fx.queue.hasRemoteExecutor == false)

        // A job saved for the render PC (left rendering there when the app quit) is left exactly as it
        // is, in memory and on disk: this queue (the MCP's in-process hub) can't follow it, and the app
        // re-attaches to it on its next launch.
        var saved = fx.job("sh030", .final, on: .renderPC, remoteJobId: "flamenco-old")
        saved.status = .running
        try FilmStore(paths: fx.paths).saveJobs([saved])
        let savedBytes = try Data(contentsOf: fx.paths.jobsJSONURL)
        let loaded = await fx.queue.loadPersistedJobs(startProcessing: false)
        #expect(loaded.first?.target == .renderPC)
        #expect(loaded.first?.remoteJobId == "flamenco-old")
        #expect(loaded.first?.status == .running)
        #expect(try Data(contentsOf: fx.paths.jobsJSONURL) == savedBytes)

        let jobs = await fx.enqueue(fx.job("sh010", .final, on: .renderPC), fx.job("sh020", .preview, on: .thisMac))
        let final = jobs[0], preview = jobs[1]
        #expect(final.target == .thisMac)
        #expect(final.notice == nil)

        // Preview first, then the final, one at a time; the render PC job is never picked here.
        #expect(await waitUntil { fx.mac.isActive(preview.id) })
        #expect(await fx.status(final.id) == .queued)
        fx.mac.release(preview.id)
        #expect(await waitUntil { fx.mac.isActive(final.id) })
        fx.mac.release(final.id)
        #expect(await waitUntil { await fx.status(final.id) == .completed })
        #expect(fx.mac.started == [preview.id, final.id])
        #expect(fx.mac.maxConcurrent == 1)
        let untouched = try #require(await fx.queue.getJob(id: saved.id))
        #expect(untouched.status == .running && untouched.target == .renderPC && untouched.remoteJobId == "flamenco-old")
        #expect(FilmStore(paths: fx.paths).loadJobs().first { $0.id == saved.id }?.remoteJobId == "flamenco-old")
    }

    @Test("The preview-waits banner shows only when the preview waits in the final's lane")
    func waitingBannerOnlyWithinALane() async throws {
        let fx = try LaneFixture.make("banner")
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)

        let first = await fx.enqueue(fx.job("sh010", .final, on: .renderPC), fx.job("sh020", .preview, on: .thisMac))
        let pcFinal = first[0], macPreview = first[1]
        #expect(await waitUntil { pc.isActive(pcFinal.id) && fx.mac.isActive(macPreview.id) })

        // A preview waiting on this Mac is not waiting for the PC's final.
        let macWaiting = await fx.enqueue(fx.job("sh030", .preview, on: .thisMac))[0]
        #expect(await fx.status(macWaiting.id) == .queued)
        #expect(await fx.queue.waitingOnFinalDescription == nil)

        // A preview waiting in the PC lane is.
        let pcWaiting = await fx.enqueue(fx.job("sh040", .preview, on: .renderPC))[0]
        #expect(await fx.status(pcWaiting.id) == .queued)
        let banner = await fx.queue.waitingOnFinalDescription
        #expect(banner?.contains("sh010") == true)

        pc.release(pcFinal.id)
        fx.mac.release(macPreview.id)
        #expect(await waitUntil { pc.isActive(pcWaiting.id) && fx.mac.isActive(macWaiting.id) })
        pc.release(pcWaiting.id)
        fx.mac.release(macWaiting.id)
        #expect(await waitUntil { await fx.all([pcWaiting.id, macWaiting.id], are: .completed) })
    }

    @Test("Render on this Mac instead: works while checking, running and paused; frames on disk are kept")
    func moveToThisMacCancelsRemoteAndRequeues() async throws {
        let fx = try LaneFixture.make("move", holdAvailabilityCalls: 1)
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)

        // a) While the render PC check is in flight.
        let checking = await fx.enqueue(fx.job("sh010", .final, on: .renderPC))[0]
        #expect(await waitUntil { pc.heldAvailabilityCount == 1 })
        let movedWhileChecking = try await fx.queue.moveToThisMac(id: checking.id)
        #expect(movedWhileChecking.status == .queued)
        #expect(movedWhileChecking.target == .thisMac)
        #expect(movedWhileChecking.notice == "Moved to this Mac.")
        #expect(await waitUntil { fx.mac.isActive(checking.id) })
        pc.releaseAvailability()

        // b) While running on the render PC, with a remote job id and a frame already copied back.
        let running = await fx.enqueue(fx.job("sh020", .final, on: .renderPC))[0]
        #expect(await waitUntil { pc.isActive(running.id) })
        #expect(!pc.started.contains(checking.id))
        pc.request(running.id)?.onRemoteJob?("flamenco-2", 1)
        pc.request(running.id)?.onStage?("Waiting for the render PC")
        #expect(await waitUntil { await fx.queue.getJob(id: running.id)?.stage == "Waiting for the render PC" })
        #expect(await waitUntil { await fx.queue.getJob(id: running.id)?.remoteJobId == "flamenco-2" })
        let framesDir = fx.framesDir(for: running)
        try FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)
        let keptFrame = framesDir.appendingPathComponent("0020.png")
        try writeLanePNG(to: keptFrame)

        let movedWhileRunning = try await fx.queue.moveToThisMac(id: running.id)
        #expect(movedWhileRunning.status == .queued)
        #expect(movedWhileRunning.target == .thisMac)
        #expect(movedWhileRunning.remoteJobId == nil)
        #expect(movedWhileRunning.stage == nil)
        #expect(movedWhileRunning.notice == "Moved to this Mac.")
        #expect(await waitUntil { pc.terminated.contains(running.id) })
        #expect(await waitUntil { await fx.queue.runningJobId(in: .renderPC) == nil })
        let afterStop = try #require(await fx.queue.getJob(id: running.id))
        #expect(afterStop.status == .queued)
        #expect(afterStop.remoteJobId == nil)

        // c) While paused.
        let paused = await fx.enqueue(fx.job("sh030", .final, on: .renderPC))[0]
        #expect(await waitUntil { pc.isActive(paused.id) })
        _ = try await fx.queue.pauseJob(id: paused.id)
        #expect(await waitUntil { await fx.queue.runningJobId(in: .renderPC) == nil })
        #expect(await fx.status(paused.id) == .paused)
        let movedWhilePaused = try await fx.queue.moveToThisMac(id: paused.id)
        #expect(movedWhilePaused.status == .queued)
        #expect(movedWhilePaused.target == .thisMac)

        // The Mac lane renders all three, one at a time; the moved running job resumes from the kept frame.
        fx.mac.release(checking.id)
        #expect(await waitUntil { fx.mac.isActive(running.id) })
        #expect(FileManager.default.fileExists(atPath: keptFrame.path))
        #expect(fx.mac.request(running.id)?.job.completedFrames == 1)
        fx.mac.release(running.id)
        #expect(await waitUntil { fx.mac.isActive(paused.id) })
        fx.mac.release(paused.id)
        #expect(await waitUntil { await fx.status(paused.id) == .completed })
        #expect(await fx.status(running.id) == .completed)
        #expect(fx.mac.started == [checking.id, running.id, paused.id])
        #expect(pc.started == [running.id, paused.id])

        // A job that finished on the render PC can't be moved; one already on this Mac is left as it is.
        let finishedOnPC = await fx.enqueue(fx.job("sh040", .preview, on: .renderPC))[0]
        #expect(await waitUntil { pc.isActive(finishedOnPC.id) })
        pc.release(finishedOnPC.id)
        #expect(await waitUntil { await fx.status(finishedOnPC.id) == .completed })
        await #expect(throws: RenderQueueError.self) {
            _ = try await fx.queue.moveToThisMac(id: finishedOnPC.id)
        }
        let alreadyHere = try await fx.queue.moveToThisMac(id: running.id)
        #expect(alreadyHere.status == .completed)
        #expect(alreadyHere.notice == "Moved to this Mac.")
    }

    @Test("Quitting lets go of the render PC job and keeps its remote id; Mac jobs pause as before")
    func quitDetachesPCJobAndKeepsRemoteId() async throws {
        let fx = try LaneFixture.make("quit")
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)
        let store = FilmStore(paths: fx.paths)

        let jobs = await fx.enqueue(fx.job("sh010", .final, on: .renderPC), fx.job("sh020", .final, on: .thisMac))
        let pcJob = jobs[0], macJob = jobs[1]
        #expect(await waitUntil { pc.isActive(pcJob.id) && fx.mac.isActive(macJob.id) })
        pc.request(pcJob.id)?.onRemoteJob?("flamenco-7", 1)
        #expect(await waitUntil { store.loadJobs().first { $0.id == pcJob.id }?.remoteJobId == "flamenco-7" })

        await fx.queue.stop()
        #expect(await waitUntil {
            let pcLane = await fx.queue.runningJobId(in: .renderPC)
            let macLane = await fx.queue.runningJobId(in: .thisMac)
            return pcLane == nil && macLane == nil
        })
        #expect(await waitUntil { pc.detached == [pcJob.id] })
        #expect(await waitUntil { fx.mac.terminated == [macJob.id] })
        #expect(pc.terminated.isEmpty)

        let inMemory = try #require(await fx.queue.getJob(id: pcJob.id))
        #expect(inMemory.status == .running)
        let onDisk = store.loadJobs()
        let savedPC = try #require(onDisk.first { $0.id == pcJob.id })
        #expect(savedPC.status == .running)
        #expect(savedPC.remoteJobId == "flamenco-7")
        #expect(onDisk.first { $0.id == macJob.id }?.status == .paused)

        // Next launch: back to queued, still holding the remote id so it can re-attach.
        let relaunched = RenderQueue(paths: fx.paths, executor: GatedExecutor(), remoteExecutor: GatedExecutor())
        let reloaded = await relaunched.loadPersistedJobs(startProcessing: false)
        let reloadedPC = try #require(reloaded.first { $0.id == pcJob.id })
        #expect(reloadedPC.status == .queued)
        #expect(reloadedPC.remoteJobId == "flamenco-7")
        #expect(reloadedPC.target == .renderPC)
    }

    @Test("Stage, remote job id and notice from the executor reach the job")
    func stageAndRemoteIdReachTheJob() async throws {
        let fx = try LaneFixture.make("stage")
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)
        let store = FilmStore(paths: fx.paths)

        let job = await fx.enqueue(fx.job("sh010", .final, on: .renderPC))[0]
        #expect(await waitUntil { pc.isActive(job.id) })
        let request = try #require(pc.request(job.id))

        request.onStage?("Sending scene 45%")
        request.onRemoteJob?("flamenco-9", 2)
        request.onNotice?("Render PC is busy with another render.")
        #expect(await waitUntil {
            let current = await fx.queue.getJob(id: job.id)
            return current?.stage == "Sending scene 45%" && current?.remoteJobId == "flamenco-9" &&
                current?.remoteAttempt == 2 && current?.notice == "Render PC is busy with another render."
        })
        // Broadcast to the app, and the remote id is saved in jobs.json.
        #expect(await waitUntil { await fx.broadcasts.lastJobs.first { $0.id == job.id }?.stage == "Sending scene 45%" })
        let saved = try #require(store.loadJobs().first { $0.id == job.id })
        #expect(saved.remoteJobId == "flamenco-9")
        #expect(saved.remoteAttempt == 2)

        // nil clears.
        request.onRemoteJob?(nil, 3)
        request.onStage?(nil)
        #expect(await waitUntil {
            let current = await fx.queue.getJob(id: job.id)
            return current?.remoteJobId == nil && current?.remoteAttempt == 3 && current?.stage == nil
        })

        pc.release(job.id)
        #expect(await waitUntil { await fx.status(job.id) == .completed })
    }

    @Test("Pause and cancel act on their own lane only")
    func pauseAndCancelWorkPerLane() async throws {
        let fx = try LaneFixture.make("pause-cancel")
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)

        let jobs = await fx.enqueue(fx.job("sh010", .final, on: .renderPC), fx.job("sh020", .final, on: .thisMac))
        let pcJob = jobs[0], macJob = jobs[1]
        #expect(await waitUntil { pc.isActive(pcJob.id) && fx.mac.isActive(macJob.id) })

        let paused = try await fx.queue.pauseJob(id: pcJob.id)
        #expect(paused.status == .paused)
        #expect(await waitUntil { pc.terminated == [pcJob.id] })
        #expect(await waitUntil { await fx.queue.runningJobId(in: .renderPC) == nil })
        #expect(await fx.status(pcJob.id) == .paused)
        #expect(fx.mac.terminated.isEmpty)
        #expect(fx.mac.isActive(macJob.id))
        #expect(await fx.status(macJob.id) == .running)

        let cancelled = try await fx.queue.cancelJob(id: macJob.id)
        #expect(cancelled.status == .cancelled)
        #expect(await waitUntil { fx.mac.terminated == [macJob.id] })
        #expect(await waitUntil { await fx.queue.runningJobId(in: .thisMac) == nil })
        #expect(await fx.status(macJob.id) == .cancelled)
        #expect(await fx.status(pcJob.id) == .paused)

        // pauseRunningFinal finds the running final in whichever lane holds it.
        _ = try await fx.queue.resumeJob(id: pcJob.id)
        #expect(await waitUntil { pc.started.filter { $0 == pcJob.id }.count == 2 && pc.isActive(pcJob.id) })
        let pausedAgain = try await fx.queue.pauseRunningFinal()
        #expect(pausedAgain.id == pcJob.id)
        #expect(await waitUntil { await fx.queue.runningJobId(in: .renderPC) == nil })

        _ = try await fx.queue.resumeJob(id: pcJob.id)
        #expect(await waitUntil { pc.started.filter { $0 == pcJob.id }.count == 3 && pc.isActive(pcJob.id) })
        pc.release(pcJob.id)
        #expect(await waitUntil { await fx.status(pcJob.id) == .completed })
        #expect(fx.mac.started == [macJob.id])
    }

    @Test("A queued job merged with a newer request during the PC check renders the newer revision and snapshot")
    func mergedRequestDuringCheckRendersNewRevision() async throws {
        let fx = try LaneFixture.make("merge", holdAvailabilityCalls: 1)
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)

        let original = await fx.enqueue(fx.job("sh010", .final, on: .renderPC))[0]
        #expect(await waitUntil { pc.heldAvailabilityCount == 1 })

        // The user queues the same shot again while the PC is being checked.
        let snapshot = fx.root.appendingPathComponent("snapshot-rev2.blend")
        try Data("SNAPSHOT".utf8).write(to: snapshot)
        var newer = fx.job("sh010", .final, on: .renderPC)
        newer.revision = 2
        newer.snapshotPath = snapshot.path
        let merged = await fx.enqueue(newer)[0]
        #expect(merged.id == original.id)
        #expect(merged.revision == 2)
        pc.releaseAvailability()

        #expect(await waitUntil { pc.isActive(original.id) })
        let request = try #require(pc.request(original.id))
        #expect(request.job.revision == 2)
        #expect(request.blendPath == snapshot.path)
        #expect(request.config.outputDir == fx.framesDir(for: merged).path)
        #expect(pc.started == [original.id])

        pc.release(original.id)
        #expect(await waitUntil { await fx.status(original.id) == .completed })
        #expect(await fx.queue.getJob(id: original.id)?.revision == 2)
    }

    @Test("Pause or failure drops the remote job id; resume submits anew after a fresh PC check")
    func pauseAndFailureDropRemoteIdForResume() async throws {
        let fx = try LaneFixture.make("drop-remote-id")
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)

        // Paused, then resumed.
        let paused = await fx.enqueue(fx.job("sh010", .final, on: .renderPC))[0]
        #expect(await waitUntil { pc.isActive(paused.id) })
        #expect(pc.availabilityCalls == 1)
        pc.request(paused.id)?.onRemoteJob?("flamenco-1", 1)
        #expect(await waitUntil { await fx.queue.getJob(id: paused.id)?.remoteJobId == "flamenco-1" })
        _ = try await fx.queue.pauseJob(id: paused.id)
        #expect(await waitUntil { await fx.queue.runningJobId(in: .renderPC) == nil })
        let afterPause = try #require(await fx.queue.getJob(id: paused.id))
        #expect(afterPause.status == .paused)
        #expect(afterPause.remoteJobId == nil)
        #expect(afterPause.remoteAttempt == 1)
        #expect(FilmStore(paths: fx.paths).loadJobs().first { $0.id == paused.id }?.remoteJobId == nil)

        _ = try await fx.queue.resumeJob(id: paused.id)
        #expect(await waitUntil { pc.started.filter { $0 == paused.id }.count == 2 && pc.isActive(paused.id) })
        let resumedRequest = try #require(pc.request(paused.id))
        #expect(resumedRequest.job.remoteJobId == nil)
        #expect(resumedRequest.job.remoteAttempt == 1)
        #expect(pc.availabilityCalls == 2)
        pc.release(paused.id)
        #expect(await waitUntil { await fx.status(paused.id) == .completed })

        // Failed, then resumed.
        let failed = await fx.enqueue(fx.job("sh020", .final, on: .renderPC))[0]
        #expect(await waitUntil { pc.isActive(failed.id) })
        pc.request(failed.id)?.onRemoteJob?("flamenco-2", 1)
        #expect(await waitUntil { await fx.queue.getJob(id: failed.id)?.remoteJobId == "flamenco-2" })
        pc.fail(failed.id)
        #expect(await waitUntil { await fx.status(failed.id) == .failed })
        let afterFailure = try #require(await fx.queue.getJob(id: failed.id))
        #expect(afterFailure.remoteJobId == nil)
        #expect(afterFailure.remoteAttempt == 1)
        #expect(afterFailure.errorMessage == RenderQueueError.remoteCancelled.localizedDescription)

        _ = try await fx.queue.resumeJob(id: failed.id)
        #expect(await waitUntil { pc.started.filter { $0 == failed.id }.count == 2 && pc.isActive(failed.id) })
        let retriedRequest = try #require(pc.request(failed.id))
        #expect(retriedRequest.job.remoteJobId == nil)
        #expect(retriedRequest.job.remoteAttempt == 1)
        #expect(pc.availabilityCalls == 4)
        pc.release(failed.id)
        #expect(await waitUntil { await fx.status(failed.id) == .completed })

        // Running jobs were stopped through their process, never through cancelRemoteJob.
        #expect(pc.cancelledRemoteIds.isEmpty)
    }

    @Test("Cancelling a PC job no lane is running cancels its remote job; a running one is only terminated")
    func cancelRemoteJobOnlyWhenNoLaneRunsIt() async throws {
        let fx = try LaneFixture.make("cancel-remote")
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)

        // As after a relaunch, before the PC lane re-attaches.
        let waiting = fx.job("sh010", .final, on: .renderPC, remoteJobId: "flamenco-9")
        let pausedWaiting = fx.job("sh020", .final, on: .renderPC, remoteJobId: "flamenco-10")
        let movedWaiting = fx.job("sh030", .final, on: .renderPC, remoteJobId: "flamenco-11")
        try FilmStore(paths: fx.paths).saveJobs([waiting, pausedWaiting, movedWaiting])
        _ = await fx.queue.loadPersistedJobs(startProcessing: false)

        let cancelled = try await fx.queue.cancelJob(id: waiting.id)
        #expect(cancelled.remoteJobId == nil)
        #expect(await waitUntil { pc.cancelledRemoteIds == ["flamenco-9"] })

        let paused = try await fx.queue.pauseJob(id: pausedWaiting.id)
        #expect(paused.remoteJobId == nil)
        #expect(await waitUntil { pc.cancelledRemoteIds == ["flamenco-9", "flamenco-10"] })

        let moved = try await fx.queue.moveToThisMac(id: movedWaiting.id)
        #expect(moved.remoteJobId == nil)
        #expect(await waitUntil { pc.cancelledRemoteIds == ["flamenco-9", "flamenco-10", "flamenco-11"] })
        #expect(pc.started.isEmpty)

        // A running PC job: its process is terminated once, the remote executor is not asked separately.
        let running = await fx.enqueue(fx.job("sh040", .final, on: .renderPC))[0]
        #expect(await waitUntil { pc.isActive(running.id) })
        pc.request(running.id)?.onRemoteJob?("flamenco-12", 1)
        #expect(await waitUntil { await fx.queue.getJob(id: running.id)?.remoteJobId == "flamenco-12" })
        let cancelledRunning = try await fx.queue.cancelJob(id: running.id)
        #expect(cancelledRunning.remoteJobId == nil)
        #expect(await waitUntil { await fx.queue.runningJobId(in: .renderPC) == nil })
        #expect(pc.terminated == [running.id])
        #expect(pc.cancelledRemoteIds == ["flamenco-9", "flamenco-10", "flamenco-11"])
        #expect(await fx.queue.getJob(id: running.id)?.remoteJobId == nil)
    }

    // MARK: Final review fixes

    @Test("C1: a relaunched PC job whose film is out of reach waits for the drive and is never cancelled for it")
    func remoteJobWaitsForTheProjectDrive() async throws {
        let fx = try LaneFixture.make("drive", filmReachable: false, remoteHoldInterval: .milliseconds(200))
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)

        // As after a relaunch with the film's drive unmounted.
        let waiting = fx.job("sh010", .final, on: .renderPC, remoteJobId: "flamenco-1")
        let local = fx.job("sh020", .final, on: .thisMac)
        try FilmStore(paths: fx.paths).saveJobs([waiting, local])
        _ = await fx.queue.loadPersistedJobs(startProcessing: true)

        // A job without a remote job fails as before.
        #expect(await waitUntil { await fx.status(local.id) == .failed })
        #expect(await fx.queue.getJob(id: local.id)?.errorMessage == "Film not found for job.")

        #expect(await waitUntil { await fx.queue.getJob(id: waiting.id)?.stage == "Waiting for the project drive to reconnect" })
        try await Task.sleep(for: .seconds(1))
        let held = try #require(await fx.queue.getJob(id: waiting.id))
        #expect(held.status == .queued)
        #expect(held.remoteJobId == "flamenco-1")
        #expect(held.target == .renderPC)
        #expect(pc.cancelledRemoteIds.isEmpty)
        #expect(pc.started.isEmpty)
        #expect(pc.availabilityCalls == 0)
        // Held between tries: about one look per hold, not a busy loop.
        let looks = fx.resolveCount.withLock { $0 }
        #expect(looks >= 2 && looks <= 12, "resolveFilm was asked \(looks) times in about a second")

        // The drive comes back: the job re-attaches to its remote job.
        fx.filmReachable.withLock { $0 = true }
        #expect(await waitUntil { pc.isActive(waiting.id) })
        #expect(pc.request(waiting.id)?.job.remoteJobId == "flamenco-1")
        #expect(await fx.queue.getJob(id: waiting.id)?.stage == nil)
        pc.release(waiting.id)
        #expect(await waitUntil { await fx.status(waiting.id) == .completed })
        #expect(pc.cancelledRemoteIds.isEmpty)
    }

    @Test("C1: a job held for its drive can still be cancelled; its remote job is cancelled once")
    func heldJobCancelledByTheUser() async throws {
        let fx = try LaneFixture.make("drive-cancel", filmReachable: false, remoteHoldInterval: .milliseconds(100))
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)

        let waiting = fx.job("sh010", .final, on: .renderPC, remoteJobId: "flamenco-2")
        let moving = fx.job("sh020", .final, on: .renderPC, remoteJobId: "flamenco-3")
        try FilmStore(paths: fx.paths).saveJobs([waiting, moving])
        _ = await fx.queue.loadPersistedJobs(startProcessing: true)
        #expect(await waitUntil {
            let a = await fx.queue.getJob(id: waiting.id)?.stage
            let b = await fx.queue.getJob(id: moving.id)?.stage
            return a == "Waiting for the project drive to reconnect" && b == "Waiting for the project drive to reconnect"
        })

        _ = try await fx.queue.cancelJob(id: waiting.id)
        #expect(await waitUntil { pc.cancelledRemoteIds == ["flamenco-2"] })
        try await Task.sleep(for: .milliseconds(400))
        #expect(pc.cancelledRemoteIds == ["flamenco-2"])
        #expect(await fx.status(waiting.id) == .cancelled)

        // Render on This Mac Instead: the remote job is cancelled and the hold doesn't keep it from the Mac lane.
        fx.filmReachable.withLock { $0 = true }
        _ = try await fx.queue.moveToThisMac(id: moving.id)
        #expect(await waitUntil { pc.cancelledRemoteIds == ["flamenco-2", "flamenco-3"] })
        #expect(await waitUntil { fx.mac.isActive(moving.id) })
        fx.mac.release(moving.id)
        #expect(await waitUntil { await fx.status(moving.id) == .completed })
        #expect(pc.started.isEmpty)
    }

    @Test("C1: a failure that leaves the remote job live cancels it; one the executor ended doesn't")
    func failureWithALiveRemoteJobCancelsIt() async throws {
        let fx = try LaneFixture.make("fail-cancel")
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)

        let live = await fx.enqueue(fx.job("sh010", .final, on: .renderPC))[0]
        #expect(await waitUntil { pc.isActive(live.id) })
        pc.request(live.id)?.onRemoteJob?("flamenco-5", 1)
        pc.send(.failLocally, to: live.id)
        #expect(await waitUntil { await fx.status(live.id) == .failed })
        #expect(await waitUntil { pc.cancelledRemoteIds == ["flamenco-5"] })
        #expect(await fx.queue.getJob(id: live.id)?.remoteJobId == nil)

        let ended = await fx.enqueue(fx.job("sh020", .final, on: .renderPC))[0]
        #expect(await waitUntil { pc.isActive(ended.id) })
        pc.request(ended.id)?.onRemoteJob?("flamenco-6", 1)
        pc.send(.failAfterEnding, to: ended.id)
        #expect(await waitUntil { await fx.status(ended.id) == .failed })
        try await Task.sleep(for: .milliseconds(300))
        #expect(pc.cancelledRemoteIds == ["flamenco-5"])
    }

    @Test("I2: a newer revision merged into a job waiting to re-attach drops and cancels its remote job")
    func newerRevisionDropsTheRemoteJob() async throws {
        let fx = try LaneFixture.make("merge-remote")
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)

        let waiting = fx.job("sh010", .final, on: .renderPC, remoteJobId: "flamenco-20")
        let same = fx.job("sh020", .final, on: .renderPC, remoteJobId: "flamenco-21")
        try FilmStore(paths: fx.paths).saveJobs([waiting, same])
        _ = await fx.queue.loadPersistedJobs(startProcessing: false)

        // The same request again (same revision, no snapshot): the job stays attached.
        let unchanged = await fx.queue.enqueue([fx.job("sh020", .final, on: .renderPC)], autoStart: false)[0]
        #expect(unchanged.id == same.id)
        #expect(unchanged.remoteJobId == "flamenco-21")

        // A newer revision: the PC's job renders the old scene, so it goes.
        var newer = fx.job("sh010", .final, on: .renderPC)
        newer.revision = 2
        let merged = await fx.queue.enqueue([newer], autoStart: false)[0]
        #expect(merged.id == waiting.id)
        #expect(merged.revision == 2)
        #expect(merged.remoteJobId == nil)
        #expect(await waitUntil { pc.cancelledRemoteIds == ["flamenco-20"] })

        // A new snapshot of the same revision counts too.
        var resnap = fx.job("sh020", .final, on: .renderPC)
        resnap.snapshotPath = fx.root.appendingPathComponent("snap.blend").path
        let remerged = await fx.queue.enqueue([resnap], autoStart: false)[0]
        #expect(remerged.remoteJobId == nil)
        #expect(await waitUntil { pc.cancelledRemoteIds == ["flamenco-20", "flamenco-21"] })
        #expect(FilmStore(paths: fx.paths).loadJobs().allSatisfy { $0.remoteJobId == nil })
    }

    @Test("S7: a job that falls back to this Mac says why in its log too")
    func fallbackNoticeIsInTheJobLog() async throws {
        let notice = "Render PC not reachable. Rendering on this Mac."
        let fx = try LaneFixture.make("fallback-log", pcAvailability: .unavailable(notice: notice))
        defer { Task { await fx.cleanup() } }

        let job = await fx.enqueue(fx.job("sh010", .final, on: .renderPC))[0]
        #expect(await waitUntil { fx.mac.isActive(job.id) })
        let logPath = try #require(await fx.queue.getJob(id: job.id)?.logPath)
        let text = try String(contentsOfFile: logPath, encoding: .utf8)
        #expect(text.components(separatedBy: "\n").filter { $0 == "[shotreview] \(notice)" }.count == 1)
        fx.mac.release(job.id)
        #expect(await waitUntil { await fx.status(job.id) == .completed })
    }

    // MARK: Live run 2

    @Test("R1: without a remote executor, a new request never rewrites a saved render PC job")
    func queueWithoutRemoteExecutorLeavesSavedPCJobAlone() async throws {
        let fx = try LaneFixture.make("no-remote-merge", remote: false)
        defer { Task { await fx.cleanup() } }

        // Queued on the PC when the app quit; the MCP's in-process hub (no remote executor) runs now.
        let saved = fx.job("sh010", .final, on: .renderPC, remoteJobId: "flamenco-30")
        try FilmStore(paths: fx.paths).saveJobs([saved])
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let savedEntry = try encoder.encode(try #require(FilmStore(paths: fx.paths).loadJobs().first))
        _ = await fx.queue.loadPersistedJobs(startProcessing: false)

        var newer = fx.job("sh010", .final, on: .renderPC)
        newer.revision = 2
        let added = await fx.queue.enqueue([newer], autoStart: false)[0]

        #expect(added.id != saved.id)
        #expect(added.target == .thisMac)
        #expect(added.revision == 2)
        let onDisk = FilmStore(paths: fx.paths).loadJobs()
        #expect(onDisk.count == 2)
        let kept = try #require(onDisk.first { $0.id == saved.id })
        #expect(try encoder.encode(kept) == savedEntry)
        #expect(kept.target == .renderPC && kept.remoteJobId == "flamenco-30" && kept.revision == 1)
    }

    @Test("R2: a job cancelled or paused while its film is being looked up is not marked failed")
    func stopDuringFilmLookupIsNotOverwritten() async throws {
        let gate = ResolveGate()
        let fx = try LaneFixture.make("lookup-race", filmReachable: false, resolveGate: gate)
        defer { Task { await fx.cleanup() } }

        let local = await fx.enqueue(fx.job("sh020", .final, on: .thisMac))[0]
        #expect(await waitUntil { gate.waitingCount == 1 })
        _ = try await fx.queue.cancelJob(id: local.id)
        gate.openGate()
        try await Task.sleep(for: .milliseconds(200))
        let cancelled = try #require(await fx.queue.getJob(id: local.id))
        #expect(cancelled.status == .cancelled)
        #expect(cancelled.errorMessage == nil)

        // A render PC job (re-attaching) paused during the lookup stays paused.
        let gate2 = ResolveGate()
        let fx2 = try LaneFixture.make("lookup-race-pc", filmReachable: false, resolveGate: gate2)
        defer { Task { await fx2.cleanup() } }
        let pcJob = fx2.job("sh010", .final, on: .renderPC, remoteJobId: "flamenco-31")
        try FilmStore(paths: fx2.paths).saveJobs([pcJob])
        _ = await fx2.queue.loadPersistedJobs(startProcessing: true)
        #expect(await waitUntil { gate2.waitingCount == 1 })
        _ = try await fx2.queue.pauseJob(id: pcJob.id)
        gate2.openGate()
        try await Task.sleep(for: .milliseconds(200))
        let paused = try #require(await fx2.queue.getJob(id: pcJob.id))
        #expect(paused.status == .paused)
        #expect(paused.errorMessage == nil)
    }

    @Test("R3: a job held for its drive logs once when the hold starts and once when it ends")
    func holdLogsOnce() async throws {
        let fx = try LaneFixture.make("hold-log", filmReachable: false, remoteHoldInterval: .milliseconds(20))
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)
        let waiting = fx.job("sh010", .final, on: .renderPC, remoteJobId: "flamenco-32")
        try FilmStore(paths: fx.paths).saveJobs([waiting])
        _ = await fx.queue.loadPersistedJobs(startProcessing: true)

        #expect(await waitUntil { fx.resolveCount.withLock { $0 } >= 6 })  // held and tried again several times
        let logsDir = fx.paths.logsDir
        @Sendable func logLines(_ text: String) throws -> Int {
            let files = (try? FileManager.default.contentsOfDirectory(at: logsDir, includingPropertiesForKeys: nil)) ?? []
            return try files.reduce(0) { count, url in
                count + (try String(contentsOf: url, encoding: .utf8)).components(separatedBy: "\n").filter { $0.contains(text) }.count
            }
        }
        #expect(try logLines("Keeping its render PC job") == 1)

        fx.filmReachable.withLock { $0 = true }
        #expect(await waitUntil { pc.isActive(waiting.id) })
        #expect(await waitUntil { (try? logLines("within reach again; its render PC job carries on")) == 1 })
        #expect(try logLines("Keeping its render PC job") == 1)
        pc.release(waiting.id)
        #expect(await waitUntil { await fx.status(waiting.id) == .completed })
    }

    // MARK: Finish review fixes

    @Test("A2: without a remote executor, pause, cancel, resume and move of a render PC job change nothing and say why")
    func renderPCJobControlsNeedTheApp() async throws {
        let fx = try LaneFixture.make("needs-app", remote: false)
        defer { Task { await fx.cleanup() } }
        var running = fx.job("sh010", .final, on: .renderPC, remoteJobId: "flamenco-40")
        running.status = .running
        let queued = fx.job("sh020", .final, on: .renderPC, remoteJobId: "flamenco-41")
        var paused = fx.job("sh030", .final, on: .renderPC)
        paused.status = .paused
        var failed = fx.job("sh040", .final, on: .renderPC)
        failed.status = .failed
        try FilmStore(paths: fx.paths).saveJobs([running, queued, paused, failed])
        _ = await fx.queue.loadPersistedJobs(startProcessing: false)
        let before = try Data(contentsOf: fx.paths.jobsJSONURL)
        let jobsBefore = await fx.queue.getJobs()

        func refusal(_ body: () async throws -> RenderJob) async -> String? {
            do {
                _ = try await body()
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        let text = "Open Shot Review to stop a render PC job."
        for job in [running, queued, paused, failed] {
            #expect(await refusal { try await fx.queue.pauseJob(id: job.id) } == text)
            #expect(await refusal { try await fx.queue.cancelJob(id: job.id) } == text)
            #expect(await refusal { try await fx.queue.resumeJob(id: job.id) } == text)
            #expect(await refusal { try await fx.queue.moveToThisMac(id: job.id) } == text)
        }
        #expect(await fx.queue.getJobs() == jobsBefore)
        #expect(try Data(contentsOf: fx.paths.jobsJSONURL) == before)
        #expect(fx.mac.started.isEmpty)
    }

    @Test("A4: Pause Final pauses the final the waiting preview is behind")
    func pauseRunningFinalPausesTheLaneWithAWaitingPreview() async throws {
        let fx = try LaneFixture.make("pause-final-lane")
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)

        let finals = await fx.enqueue(fx.job("sh010", .final, on: .thisMac), fx.job("sh020", .final, on: .renderPC))
        let macFinal = finals[0], pcFinal = finals[1]
        #expect(await waitUntil { fx.mac.isActive(macFinal.id) && pc.isActive(pcFinal.id) })
        let preview = await fx.enqueue(fx.job("sh030", .preview, on: .renderPC))[0]
        #expect(await fx.queue.waitingOnFinalDescription?.contains("sh020") == true)

        let paused = try await fx.queue.pauseRunningFinal()
        #expect(paused.id == pcFinal.id)
        #expect(await waitUntil { pc.isActive(preview.id) })
        #expect(await fx.status(macFinal.id) == .running)
        #expect(fx.mac.terminated.isEmpty)

        // No preview waits: the old order (this Mac first).
        pc.release(preview.id)
        #expect(await waitUntil { await fx.status(preview.id) == .completed })
        _ = try await fx.queue.resumeJob(id: pcFinal.id)
        #expect(await waitUntil { pc.isActive(pcFinal.id) })
        let second = try await fx.queue.pauseRunningFinal()
        #expect(second.id == macFinal.id)
        pc.release(pcFinal.id)
        #expect(await waitUntil { await fx.status(pcFinal.id) == .completed })
    }

    @Test("A7, B3: a PC failure keeps the PC's log text out of the error; Retry clears it with the notice and stage")
    func pcFailureKeepsLogTextApartAndRetryClearsIt() async throws {
        let fx = try LaneFixture.make("pc-failure")
        defer { Task { await fx.cleanup() } }
        let pc = try #require(fx.pc)

        let job = await fx.enqueue(fx.job("sh010", .final, on: .renderPC))[0]
        #expect(await waitUntil { pc.isActive(job.id) })
        pc.request(job.id)?.onNotice?("This film uses your Blender add-ons. The render PC needs the same add-ons installed.")
        pc.request(job.id)?.onStage?("Copying frames")
        #expect(await waitUntil { await fx.queue.getJob(id: job.id)?.stage == "Copying frames" })
        #expect(await fx.queue.getJob(id: job.id)?.notice != nil)
        pc.send(.failOnPC, to: job.id)
        #expect(await waitUntil { await fx.status(job.id) == .failed })
        let failed = try #require(await fx.queue.getJob(id: job.id))
        #expect(failed.errorMessage == "The render failed on the render PC. Details are in the job log.")
        #expect(failed.renderPCLogExcerpt == "Render PC has Blender 5.2, | this Mac has 5.3.")
        #expect(FilmStore(paths: fx.paths).loadJobs().first { $0.id == job.id }?.renderPCLogExcerpt == failed.renderPCLogExcerpt)

        let retried = try await fx.queue.resumeJob(id: job.id)
        #expect(retried.errorMessage == nil)
        #expect(retried.renderPCLogExcerpt == nil)
        #expect(retried.notice == nil)
        #expect(retried.stage == nil)
        #expect(await waitUntil { pc.started.filter { $0 == job.id }.count == 2 && pc.isActive(job.id) })
        pc.release(job.id)
        #expect(await waitUntil { await fx.status(job.id) == .completed })
    }
}
