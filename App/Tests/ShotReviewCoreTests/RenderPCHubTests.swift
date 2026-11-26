import Foundation
import os
@testable import ShotReviewCore
import Testing

// The render PC in the hub: job targets, status and the move route (Task 8 of the render PC plan).

// MARK: - Test doubles

private struct HubStubDetector: ShotDetecting {
    let info: DetectedFilmInfo
    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo { info }
}

private struct NoDetector: ShotDetecting {
    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo {
        throw HubServiceError.validationError("not used")
    }
}

private struct StubMounter: ShareMounting {
    func ensureMounted(sharePath: String, shareURL: String) async -> Bool { true }
}

/// Starts every job and keeps it running until it is terminated, so nothing renders or finishes.
private final class HoldingExecutor: RenderExecutor, @unchecked Sendable {
    private final class Handle: RenderRunningProcess, @unchecked Sendable {
        let stopped = OSAllocatedUnfairLock(initialState: false)
        func terminate() { stopped.withLock { $0 = true } }
        func detach() { stopped.withLock { $0 = true } }
    }

    private let started = OSAllocatedUnfairLock(initialState: [UUID]())
    var startedIds: [UUID] { started.withLock { $0 } }

    func execute(
        request: RenderExecutionRequest,
        onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
        onOutputLine: @escaping @Sendable (String) -> Void
    ) async throws {
        let handle = Handle()
        started.withLock { $0.append(request.job.id) }
        onStarted(handle)
        while !handle.stopped.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        throw RenderQueueError.blenderExited(code: 15, detail: "Stopped by the test")
    }
}

/// Counts `housekeeping` calls (and otherwise holds its jobs like `HoldingExecutor`).
private final class HousekeepingSpy: RenderExecutor, @unchecked Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var calls: Int { count.withLock { $0 } }
    func housekeeping(settings: AppSettings) async { count.withLock { $0 += 1 } }
    func execute(
        request: RenderExecutionRequest,
        onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
        onOutputLine: @escaping @Sendable (String) -> Void
    ) async throws {
        throw CancellationError()
    }
}

private func healthyPC() -> FakeFlamenco {
    let fake = FakeFlamenco()
    fake.workerList = [FlamencoWorker(id: "w1", name: "render-pc", status: "awake")]
    fake.types = [
        FlamencoJobType(name: "shotreview-render", scriptVersion: FlamencoRenderExecutor.jobScriptVersion),
        FlamencoJobType(name: "shotreview-cleanup", scriptVersion: nil),
    ]
    fake.shaman = true
    return fake
}

private func waitUntil(timeout: Double = 15, _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

// MARK: - Fixture

private struct HubFixture {
    let root: URL
    let hub: HubService
    let pc: HoldingExecutor
    let mac: HoldingExecutor
    let fake: FakeFlamenco
    let token: String
    let blend: URL

    static func make(withRemote: Bool = true, checker customChecker: RenderPCChecker? = nil) async throws -> HubFixture {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("shotreview-rpchub-\(UUID().uuidString)", isDirectory: true)
        let filmDir = root.appendingPathComponent("Film", isDirectory: true)
        try fm.createDirectory(at: filmDir, withIntermediateDirectories: true)
        let blend = filmDir.appendingPathComponent("Film.blend")
        try Data("BLENDER".utf8).write(to: blend)
        let info = DetectedFilmInfo(
            blendFile: blend.path, fps: 24, fpsBase: 1, resolutionWidth: 160, resolutionHeight: 90,
            strategy: "camera_markers", blenderVersion: "5.2.2 LTS",
            shots: [
                DetectedShot(name: "sh010", scene: "Scene", camera: "Cam1", frameStart: 1, frameEnd: 4),
                DetectedShot(name: "sh020", scene: "Scene", camera: "Cam2", frameStart: 5, frameEnd: 8),
            ]
        )
        let fake = healthyPC()
        let checker = customChecker ?? RenderPCChecker(makeClient: { _ in fake }, mounter: StubMounter())
        let pc = HoldingExecutor()
        let mac = HoldingExecutor()
        let hub = HubService(
            paths: AppPaths(appSupportDir: root.appendingPathComponent("AppSupport", isDirectory: true)),
            detector: HubStubDetector(info: info),
            executor: mac,
            remoteExecutor: withRemote ? pc : nil,
            renderPCChecker: withRemote ? checker : nil,
            portRange: 0...0
        )
        let discovery = try await hub.start()
        return HubFixture(root: root, hub: hub, pc: pc, mac: mac, fake: fake, token: discovery.token, blend: blend)
    }

    func openFilm() async throws -> Film {
        try await hub.openFilm(at: blend.path, focusUI: false)
    }

    func call(_ method: String, _ path: String, body: Data = Data(), token: String? = nil) async -> HTTPResponse {
        await hub.handleHTTPRequest(HTTPRequest(
            method: method, path: path, rawTarget: path, queryItems: [:],
            headers: ["authorization": "Bearer \(token ?? self.token)"], body: body
        ))
    }

    func cleanup() async {
        for job in await hub.getJobs() where job.status == .queued || job.status == .running {
            _ = try? await hub.cancelJob(id: job.id)
        }
        await hub.stop()
        try? FileManager.default.removeItem(at: root)
    }
}

// MARK: - Tests

@Suite("Render PC in the hub")
struct RenderPCHubTests {
    @Test func finalsGetRenderPCTargetFromSettings() async throws {
        let fx = try await HubFixture.make()
        defer { Task { await fx.cleanup() } }
        let film = try await fx.openFilm()
        let finals = try await fx.hub.queueFinals(filmId: film.id)
        #expect(finals.count == 2)
        #expect(finals.allSatisfy { $0.target == .renderPC })
    }

    @Test func renderOnOverridesSetting() async throws {
        let fx = try await HubFixture.make()
        defer { Task { await fx.cleanup() } }
        let film = try await fx.openFilm()
        let onMac = try await fx.hub.queueFinals(filmId: film.id, shotIdentifiers: ["sh010"], renderOn: .thisMac)
        #expect(onMac.map(\.target) == [.thisMac])

        // Over HTTP the field is optional and spelled like the job's `renderedOn`.
        let body = try JSONSerialization.data(withJSONObject: ["shots": ["sh020"], "renderOn": "this-mac"])
        let response = await fx.call("POST", "/api/films/\(film.id.uuidString)/render", body: body)
        #expect(response.statusCode == 200)
        let queued = try ShotReviewJSON.makeDecoder().decode([RenderJob].self, from: response.body)
        #expect(queued.map(\.target) == [.thisMac])
    }

    @Test func previewsStayOnThisMacByDefault() async throws {
        let fx = try await HubFixture.make()
        defer { Task { await fx.cleanup() } }
        let film = try await fx.openFilm()
        let previews = try await fx.hub.queuePreviews(filmId: film.id)
        #expect(!previews.isEmpty)
        #expect(previews.allSatisfy { $0.target == .thisMac })
    }

    @Test func statusIncludesRenderPC() async throws {
        let fx = try await HubFixture.make()
        defer { Task { await fx.cleanup() } }

        // /status answers at once without a check; the check it starts fills the cache.
        let first = await fx.hub.status()
        #expect(first.renderPC == nil)
        #expect(await waitUntil { await fx.hub.status().renderPC?.state == .ready })

        // The route carries it too, and the cache serves repeats until a refresh is asked for.
        let response = await fx.call("GET", "/api/status")
        let status = try ShotReviewJSON.makeDecoder().decode(HubStatusResponse.self, from: response.body)
        #expect(status.renderPC?.state == .ready)
        let checks = fx.fake.calls.filter { $0 == "version" }.count
        _ = await fx.hub.renderPCStatus(refresh: false)
        #expect(fx.fake.calls.filter { $0 == "version" }.count == checks)
        _ = await fx.hub.renderPCStatus(refresh: true)
        #expect(fx.fake.calls.filter { $0 == "version" }.count == checks + 1)

        let route = await fx.call("GET", "/api/render-pc/status")
        #expect(route.statusCode == 200)
        #expect(try ShotReviewJSON.makeDecoder().decode(RenderPCStatus.self, from: route.body).state == .ready)
        #expect((await fx.call("GET", "/api/render-pc/status", token: "wrong")).statusCode == 401)
    }

    @Test func statusHasNoRenderPCWithoutAChecker() async throws {
        let fx = try await HubFixture.make(withRemote: false)
        defer { Task { await fx.cleanup() } }
        #expect(await fx.hub.status().renderPC == nil)
        #expect(await fx.hub.renderPCStatus(refresh: true) == nil)
        let film = try await fx.openFilm()
        // No remote executor: the queue keeps everything on this Mac.
        let finals = try await fx.hub.queueFinals(filmId: film.id)
        #expect(finals.allSatisfy { $0.target == .thisMac })
    }

    @Test func moveJobRouteRequeuesOnThisMac() async throws {
        let fx = try await HubFixture.make()
        defer { Task { await fx.cleanup() } }
        let film = try await fx.openFilm()
        let job = try #require(try await fx.hub.queueFinals(filmId: film.id, shotIdentifiers: ["sh010"]).first)
        #expect(await waitUntil { fx.pc.startedIds.contains(job.id) })

        let path = "/api/jobs/\(job.id.uuidString)/move-to-this-mac"
        #expect((await fx.call("POST", path, token: "wrong")).statusCode == 401)
        let response = await fx.call("POST", path)
        #expect(response.statusCode == 200)
        let moved = try ShotReviewJSON.makeDecoder().decode(RenderJob.self, from: response.body)
        #expect(moved.id == job.id)
        #expect(moved.target == .thisMac)
        #expect(await waitUntil { fx.mac.startedIds.contains(job.id) })

        let missing = await fx.call("POST", "/api/jobs/\(UUID().uuidString)/move-to-this-mac")
        #expect(missing.statusCode == 404)
        await #expect(throws: RenderQueueError.self) { _ = try await fx.hub.moveJobToThisMac(id: UUID()) }
    }

    @Test func changingTheAddressDropsTheCachedAndRunningCheck() async throws {
        // The old address hangs (so its check is still running), the new one answers at once.
        let oldPC = healthyPC()
        oldPC.hangVersion = true
        let newPC = healthyPC()
        let checker = RenderPCChecker(
            makeClient: { url in url.host == "new-pc" ? newPC : oldPC },
            mounter: StubMounter(),
            limit: .milliseconds(500)
        )
        let fx = try await HubFixture.make(checker: checker)
        defer { Task { await fx.cleanup() } }

        let oldCheck = Task { await fx.hub.renderPCStatus(refresh: true) }
        #expect(await waitUntil { oldPC.calls.contains("version") })

        _ = try await fx.hub.updateSettings(PatchSettingsRequest(renderPCAddress: "http://new-pc:8080"))
        // Not the old check's answer: a new check against the new address.
        #expect(await fx.hub.renderPCStatus(refresh: false)?.state == .ready)
        #expect(newPC.calls.contains("version"))

        // The old check ends later and must not overwrite the cache.
        #expect(await oldCheck.value?.state == .unreachable)
        let newChecks = newPC.calls.filter { $0 == "version" }.count
        #expect(await fx.hub.renderPCStatus(refresh: false)?.state == .ready)
        #expect(newPC.calls.filter { $0 == "version" }.count == newChecks)

        // A cached answer for the old share is dropped too; a patch that changes nothing keeps the cache.
        _ = try await fx.hub.updateSettings(PatchSettingsRequest(renderPCAddress: "http://new-pc:8080"))
        _ = await fx.hub.renderPCStatus(refresh: false)
        #expect(newPC.calls.filter { $0 == "version" }.count == newChecks)
        _ = try await fx.hub.updateSettings(PatchSettingsRequest(renderPCSharePath: "/Volumes/Other"))
        _ = await fx.hub.renderPCStatus(refresh: false)
        #expect(newPC.calls.filter { $0 == "version" }.count == newChecks + 1)
    }

    @Test func videoFilmsStillRefuseRenders() async throws {
        let fx = try await HubFixture.make()
        defer { Task { await fx.cleanup() } }
        let movie = fx.root.appendingPathComponent("Films/Test_v1.mov")
        try FileManager.default.createDirectory(at: movie.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: try await VideoTestFixtures.MovieCache.shared.movie(frames: 12), to: movie)
        let blend = movie.deletingLastPathComponent().appendingPathComponent("S4L.blend")
        try Data().write(to: blend)
        let map = VideoMap(segments: [
            VideoMapSegment(name: "S4L", videoStart: 1, videoEnd: 12, sources: [VideoMapSource(blend: blend.path, scene: "Scene", blendStart: 1)]),
        ])
        let film = try await fx.hub.openVideo(at: movie.path, map: map).film
        for run in [
            { try await fx.hub.queueFinals(filmId: film.id) },
            { try await fx.hub.queueFinals(filmId: film.id, renderOn: .renderPC) },
            { try await fx.hub.queuePreviews(filmId: film.id) },
        ] {
            do {
                _ = try await run()
                Issue.record("a video film accepted a render")
            } catch {
                #expect(error.localizedDescription == HubService.videoRefusal)
            }
        }
    }

    // MARK: Final review fixes

    @Test func aFilmOnADriveMountedAfterLaunchResolvesForTheRenderQueue() async throws {
        let fx = try await HubFixture.make()
        let film = try await fx.openFilm()
        await fx.hub.stop()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        // Relaunch with the film's drive unmounted: its film.json can't be read, so it isn't loaded.
        let filmDir = fx.blend.deletingLastPathComponent()
        let away = fx.root.appendingPathComponent("Unmounted", isDirectory: true)
        try FileManager.default.moveItem(at: filmDir, to: away)
        let relaunched = HubService(
            paths: AppPaths(appSupportDir: fx.root.appendingPathComponent("AppSupport", isDirectory: true)),
            detector: NoDetector(), executor: HoldingExecutor(), remoteExecutor: HoldingExecutor(), portRange: 0...0
        )
        await relaunched.loadStateWithoutHTTP(startRenderProcessing: false)
        #expect(await relaunched.getFilms().isEmpty)
        #expect(await relaunched.filmForRender(id: film.id) == nil)

        // The drive is back: the render queue's next look finds the film without a relaunch.
        try FileManager.default.moveItem(at: away, to: filmDir)
        let found = await relaunched.filmForRender(id: film.id)
        #expect(found?.id == film.id)
        #expect(found?.shots.count == 2)
        #expect(await relaunched.getFilms().map(\.id) == [film.id])
        // Asked again: the same film, not a second copy.
        #expect(await relaunched.filmForRender(id: film.id)?.id == film.id)
        #expect(await relaunched.getFilms().count == 1)
        await relaunched.stop()
    }

    @Test func aHungFilmVolumeNeverStallsTheHub() async throws {
        let fx = try await HubFixture.make()
        let film = try await fx.openFilm()
        await fx.hub.stop()
        defer { try? FileManager.default.removeItem(at: fx.root) }

        // Relaunched with the film's drive away, so the film isn't loaded; then the drive answers nothing at all.
        let filmDir = fx.blend.deletingLastPathComponent()
        let away = fx.root.appendingPathComponent("Unmounted", isDirectory: true)
        try FileManager.default.moveItem(at: filmDir, to: away)
        let relaunched = HubService(
            paths: AppPaths(appSupportDir: fx.root.appendingPathComponent("AppSupport", isDirectory: true)),
            detector: NoDetector(), executor: HoldingExecutor(), remoteExecutor: HoldingExecutor(), portRange: 0...0
        )
        await relaunched.loadStateWithoutHTTP(startRenderProcessing: false)
        #expect(await relaunched.getFilms().isEmpty)
        // The film read hangs until the test lets it go (its limit is far away, so only the test ends it).
        let release = DispatchSemaphore(value: 0)
        let reading = DispatchSemaphore(value: 0)
        await relaunched.setFilmReloadForTesting(timeout: .seconds(60)) { _, _ in
            reading.signal()
            release.wait()
            return nil
        }
        let lookupDone = OSAllocatedUnfairLock(initialState: false)
        let lookup = Task {
            let found = await relaunched.filmForRender(id: film.id)
            lookupDone.withLock { $0 = true }
            return found
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async { reading.wait(); done.resume() }
        }
        // While it hangs, an unrelated call answers well within a second, before the read is released.
        let asked = ContinuousClock.now
        _ = await relaunched.getSettings()
        #expect(asked.duration(to: .now) < .seconds(1))
        #expect(!lookupDone.withLock { $0 })
        release.signal()
        #expect(await lookup.value == nil)

        // A read that never returns is given up at the limit.
        await relaunched.setFilmReloadForTesting(timeout: .milliseconds(200)) { _, _ in
            release.wait()
            return nil
        }
        let started = ContinuousClock.now
        #expect(await relaunched.filmForRender(id: film.id) == nil)
        #expect(started.duration(to: .now) < .seconds(10))
        release.signal()
        await relaunched.stop()
    }

    @Test func housekeepingRunsAtLaunchAndAfterChecksThatFindThePC() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("shotreview-rpchk-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fake = healthyPC()
        let spy = HousekeepingSpy()
        let hub = HubService(
            paths: AppPaths(appSupportDir: root.appendingPathComponent("AppSupport", isDirectory: true)),
            detector: NoDetector(), executor: HoldingExecutor(), remoteExecutor: spy,
            renderPCChecker: RenderPCChecker(makeClient: { _ in fake }, mounter: StubMounter()), portRange: 0...0
        )
        await hub.loadStateWithoutHTTP(startRenderProcessing: false)
        #expect(await waitUntil { spy.calls == 1 })

        _ = await hub.renderPCStatus(refresh: true)
        #expect(await waitUntil { spy.calls == 2 })

        // Busy counts too; an unreachable PC doesn't.
        fake.jobList = [FlamencoJob(id: "theirs", name: "t", status: "active", type: "simple-blender-render")]
        #expect(await hub.renderPCStatus(refresh: true)?.state == .busy)
        #expect(await waitUntil { spy.calls == 3 })
        fake.versionError = FlamencoError.unreachable("Render PC not reachable.")
        #expect(await hub.renderPCStatus(refresh: true)?.state == .unreachable)
        try await Task.sleep(for: .milliseconds(200))
        #expect(spy.calls == 3)
        await hub.stop()
    }

    @Test func rendersRootMustBeAPlainDrivePath() async throws {
        let fx = try await HubFixture.make()
        defer { Task { await fx.cleanup() } }
        for bad in ["D:\\a,b", "D:/a;b", "D:/a=b", "D:/a&b", "renders", "D:/a/../b", "\\\\server\\share", "D:a"] {
            do {
                _ = try await fx.hub.updateSettings(PatchSettingsRequest(renderPCRendersRoot: bad))
                Issue.record("accepted \(bad)")
            } catch {
                #expect(error.localizedDescription == "Enter the render PC's renders folder like D:/Flamenco/renders.")
            }
        }
        #expect(await fx.hub.getSettings().renderPC.rendersRoot == "D:/Flamenco/renders")
        for good in ["D:/My Renders", "E:\\Flamenco\\renders", "D:/a..b/x_y-z.1"] {
            #expect(try await fx.hub.updateSettings(PatchSettingsRequest(renderPCRendersRoot: good)).renderPC.rendersRoot == good)
        }
    }

    @Test func settingsAcceptAnyRendersRootTheExecutorAccepts() async throws {
        let fx = try await HubFixture.make()
        defer { Task { await fx.cleanup() } }
        // `D:/` looks fine but the executor sends the normalized `D:`, which it refuses: so is it here.
        do {
            _ = try await fx.hub.updateSettings(PatchSettingsRequest(renderPCRendersRoot: "D:/"))
            Issue.record("accepted D:/")
        } catch {
            #expect(error.localizedDescription == "Enter the render PC's renders folder like D:/Flamenco/renders.")
        }
        #expect(try await fx.hub.updateSettings(PatchSettingsRequest(renderPCRendersRoot: "D:/x/")).renderPC.rendersRoot == "D:/x/")
        #expect(try await fx.hub.updateSettings(PatchSettingsRequest(renderPCRendersRoot: "D:/Flamenco/renders"))
            .renderPC.rendersRoot == "D:/Flamenco/renders")
        // One rule for both: whatever Settings accepts, the executor can clean up with.
        for root in ["D:/", "D:/x/", "D:\\", "D:/Flamenco/renders", RenderPCSettings().rendersRoot, "D:", "E:\\R\\", "D:/a,b"] {
            var settings = RenderPCSettings()
            settings.rendersRoot = root
            #expect(RenderPCSettings.isUsableRendersRoot(root)
                == RenderPCSettings.isValidRendersRoot(FlamencoRenderExecutor.rendersRoot(settings)), "\(root)")
        }
    }

    @Test func addressWithAUserOrPasswordIsRefused() async throws {
        let fx = try await HubFixture.make()
        defer { Task { await fx.cleanup() } }
        for bad in ["http://me:secret@render-pc:8080", "http://me@render-pc:8080"] {
            do {
                _ = try await fx.hub.updateSettings(PatchSettingsRequest(renderPCAddress: bad))
                Issue.record("accepted \(bad)")
            } catch {
                #expect(error.localizedDescription == "Enter the render PC's address like http://render-pc:8080.")
            }
        }
        #expect(await fx.hub.getSettings().renderPC.address == "http://render-pc:8080")
    }
}
