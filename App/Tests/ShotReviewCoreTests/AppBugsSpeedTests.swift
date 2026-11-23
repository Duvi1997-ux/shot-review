import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import os
@testable import ShotReviewCore
import Testing
import UniformTypeIdentifiers

// Regression tests for the app-side findings in FINISH-REVIEW.md that live in (or were moved to)
// ShotReviewCore: B10, B18, S1 (send count), P2, P3, P4, P5.

// MARK: - Test Doubles

private struct ABStubDetector: ShotDetecting {
    let shots: [DetectedShot]

    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo {
        DetectedFilmInfo(
            blendFile: blendPath,
            fps: 24,
            fpsBase: 1.001,
            resolutionWidth: 32,
            resolutionHeight: 18,
            strategy: "camera_markers",
            blenderVersion: "5.2.2",
            shots: shots
        )
    }
}

/// Writes one tiny PNG per frame and reports each one like Blender does.
private struct ABPNGExecutor: RenderExecutor {
    func execute(
        request: RenderExecutionRequest,
        onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
        onOutputLine: @escaping @Sendable (String) -> Void
    ) async throws {
        let outDir = URL(fileURLWithPath: request.config.outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        for frame in request.config.frameStart...request.config.frameEnd {
            let pngURL = outDir.appendingPathComponent(String(format: "%04d.png", frame))
            try abWritePNG(to: pngURL)
            onOutputLine("Fra:\(frame) Mem:10.00M")
            onOutputLine("Saved: '\(pngURL.path)'")
        }
    }
}

private func abWritePNG(to url: URL) throws {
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
    ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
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

/// Collects hub events in the background.
private final class ABEventLog: @unchecked Sendable {
    private let events = OSAllocatedUnfairLock<[HubEvent]>(initialState: [])
    private var task: Task<Void, Never>?

    init(hub: HubService) async {
        let stream = await hub.events()
        let events = self.events
        task = Task {
            for await event in stream {
                events.withLock { $0.append(event) }
            }
        }
    }

    func snapshot() -> [HubEvent] {
        events.withLock { $0 }
    }

    func clear() {
        events.withLock { $0.removeAll() }
    }

    func stop() {
        task?.cancel()
    }
}

private extension HubEvent {
    var isFilmsChanged: Bool {
        if case .filmsChanged = self { return true }
        return false
    }

    var updatedFilmId: UUID? {
        if case .filmUpdated(let film) = self { return film.id }
        return nil
    }
}

// MARK: - Fixture

private func abTempDir(_ label: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("shotreview-ab-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func abMakeBlend(in root: URL, name: String = "TestFilm") throws -> URL {
    let dir = root.appendingPathComponent("Film", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let blend = dir.appendingPathComponent("\(name).blend")
    try Data("BLEND".utf8).write(to: blend)
    return blend
}

private func abHub(
    root: URL,
    shots: [DetectedShot] = [
        DetectedShot(name: "sh010", scene: "Scene", camera: "Cam_sh010", frameStart: 1, frameEnd: 3),
        DetectedShot(name: "sh020", scene: "Scene", camera: "Cam_sh020", frameStart: 4, frameEnd: 6),
    ],
    startRenders: Bool = false
) async -> HubService {
    let hub = HubService(
        paths: AppPaths(appSupportDir: root.appendingPathComponent("AppSupport", isDirectory: true)),
        detector: ABStubDetector(shots: shots),
        executor: ABPNGExecutor(),
        renderScriptURLOverride: root.appendingPathComponent("render_shot.py"),
        portRange: 0...0
    )
    await hub.loadStateWithoutHTTP(startRenderProcessing: startRenders)
    return hub
}

private func abSettle() async throws {
    try await Task.sleep(for: .milliseconds(150))
}

// MARK: - Tests

@Suite("App bugs and speed fixes")
struct AppBugsSpeedTests {

    // MARK: B18

    @Test("B18: Reopen is offered for Fixed, Noted and Won't fix notes, not for open ones or unconfirmed imports")
    func reopenRules() {
        let reopenable: Set<NoteStatus> = [.fixed, .noted, .wontfix]
        for status in NoteStatus.allCases {
            #expect(status.canBeReopened == reopenable.contains(status), "\(status)")
            let note = Note(shotId: UUID(), blendFrame: 1, filmFrame: 0, text: "x", status: status)
            #expect(note.canBeReopened == reopenable.contains(status), "\(status)")
            var imported = note
            imported.imported = true
            #expect(imported.canBeReopened == false, "\(status) imported")
        }
    }

    @Test("B18: a note Claude marked Noted can be reopened and goes out with the next Send")
    func reopenNotedNote() async throws {
        let root = try abTempDir("reopen")
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = await abHub(root: root)
        let film = try await hub.openFilm(at: abMakeBlend(in: root).path, focusUI: false)
        let shot = try #require(film.shots.first)
        let note = try await hub.createNote(filmId: film.id, shotId: shot.id, blendFrame: 2, filmFrame: 1, text: "Too dark")
        _ = try await hub.sendNotes(filmId: film.id)
        _ = await hub.waitForEvents(filmId: film.id, seconds: 1)
        _ = try await hub.updateNote(noteId: note.id, request: UpdateNoteRequest(status: .noted, reply: "Thanks!"), allowImported: false)

        let noted = try #require(await hub.getNotes(filmId: film.id).first)
        #expect(noted.status == .noted)
        #expect(noted.canBeReopened)
        #expect(!noted.isAwaitingSend)

        _ = try await hub.updateNote(filmId: film.id, noteId: note.id, request: UpdateNoteRequest(status: .reopened, reply: "Still too dark"))
        let reopened = try #require(await hub.getNotes(filmId: film.id).first)
        #expect(reopened.status == .reopened)
        #expect(reopened.isAwaitingSend)

        let sent = try await hub.sendNotes(filmId: film.id)
        #expect(sent.sentNotes.count == 1)
        let delivered = await hub.waitForEvents(filmId: film.id, seconds: 1)
        #expect(delivered.notes.map(\.id) == [note.id])
        await hub.stop()
    }

    // MARK: S1 (app side)

    @Test("S1: unconfirmed imported notes are left out of the Send count")
    func importedNotesNotCountedForSend() {
        let shotId = UUID()
        var draft = Note(shotId: shotId, blendFrame: 1, filmFrame: 0, text: "mine", status: .draft)
        let reopened = Note(shotId: shotId, blendFrame: 1, filmFrame: 0, text: "again", status: .reopened)
        let sent = Note(shotId: shotId, blendFrame: 1, filmFrame: 0, text: "sent", status: .sent)
        #expect(draft.isAwaitingSend)
        #expect(reopened.isAwaitingSend)
        #expect(!sent.isAwaitingSend)
        draft.imported = true
        #expect(draft.isUnconfirmedImport)
        #expect(!draft.isAwaitingSend)
    }

    // MARK: B10

    @Test("B10: pausing lands on the frame that is on screen, not the nearest frame boundary")
    func displayedFrameRoundsDown() {
        let shot = Shot(name: "sh010", order: 0, blendFile: "f.blend", scene: "Scene", frameStart: 1, frameEnd: 48)
        let map = ShotTimelineMap(shots: [shot], frameRate: .ntsc23976)
        let dur = map.frameDuration
        func time(frames: Double) -> CMTime {
            CMTime(seconds: frames * dur.seconds, preferredTimescale: 600_000)
        }
        // 80 % of the way through frame 5, frame 5 is still on screen; the rounding used by the
        // playback observer says 6.
        #expect(map.displayedFilmFrame(forTime: time(frames: 5.8)) == 5)
        #expect(map.filmFrame(forTime: time(frames: 5.8)) == 6)
        // Exactly on a frame start (and a hair before it, from timescale conversion) is that frame.
        #expect(map.displayedFilmFrame(forTime: map.time(forFilmFrame: 7)) == 7)
        #expect(map.displayedFilmFrame(forTime: time(frames: 6.9999)) == 7)
        // Clamped to the film.
        #expect(map.displayedFilmFrame(forTime: time(frames: 500)) == 47)
        #expect(map.displayedFilmFrame(forTime: .invalid) == 0)
    }

    // MARK: P2

    @Test("P2: changing one film sends .filmUpdated for it, not .filmsChanged; opening a film still sends .filmsChanged")
    func singleFilmChangesSendFilmUpdated() async throws {
        let root = try abTempDir("events")
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = await abHub(root: root)
        let log = await ABEventLog(hub: hub)
        defer { log.stop() }

        let film = try await hub.openFilm(at: abMakeBlend(in: root).path, focusUI: false)
        try await abSettle()
        #expect(log.snapshot().contains { $0.isFilmsChanged })

        let shot = try #require(film.shots.first)
        log.clear()
        _ = try await hub.patchShot(filmId: film.id, shotId: shot.id, patch: PatchShotRequest(name: "Opening"))
        _ = try await hub.updateFilmSettings(filmId: film.id, renderWithUserAddons: true)
        _ = try await hub.redetectShots(filmId: film.id)
        _ = try await hub.dismissSharedDatablocks(filmId: film.id)  // no change: no event
        let current = try #require(await hub.getFilm(id: film.id)?.shots.first)  // re-detect may re-id shots
        let fixNote = try await hub.createNote(filmId: film.id, shotId: current.id, blendFrame: 2, filmFrame: 1, text: "Fix")
        _ = try await hub.updateNote(noteId: fixNote.id, request: UpdateNoteRequest(status: .fixed, reply: "Done"))
        try await abSettle()

        let events = log.snapshot()
        #expect(!events.contains { $0.isFilmsChanged })
        let updated = events.compactMap(\.updatedFilmId)
        #expect(updated.count == 4)
        #expect(updated.allSatisfy { $0 == film.id })
        await hub.stop()
    }

    @Test("P2: a finished preview render sends .filmUpdated for its film only")
    func renderCompletionSendsFilmUpdated() async throws {
        let root = try abTempDir("render-event")
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = await abHub(root: root, startRenders: true)
        let film = try await hub.openFilm(at: abMakeBlend(in: root).path, focusUI: false)
        let log = await ABEventLog(hub: hub)
        defer { log.stop() }

        let jobs = try await hub.queuePreviews(filmId: film.id)
        let ids = Set(jobs.map(\.id))
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            let done = await hub.getJobs().filter { ids.contains($0.id) && $0.status == .completed }
            if done.count == ids.count { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await abSettle()

        let events = log.snapshot()
        #expect(!events.contains { $0.isFilmsChanged })
        #expect(events.contains { $0.updatedFilmId == film.id })
        let rendered = try #require(await hub.getFilm(id: film.id))
        #expect(rendered.shots.allSatisfy { $0.previewRev != nil })
        await hub.stop()
    }

    // MARK: P3

    @Test("P3: jobs.json is written on status changes, not on every rendered frame, while progress is still broadcast")
    func jobsJSONNotWrittenOnProgressTicks() async throws {
        let root = try abTempDir("jobs-json")
        defer { try? FileManager.default.removeItem(at: root) }
        let frames = 60
        let hub = await abHub(
            root: root,
            shots: [DetectedShot(name: "sh010", scene: "Scene", camera: "Cam", frameStart: 1, frameEnd: frames)],
            startRenders: true
        )
        let film = try await hub.openFilm(at: abMakeBlend(in: root).path, focusUI: false)
        let log = await ABEventLog(hub: hub)
        defer { log.stop() }
        let savesBefore = await hub.renderQueue.jobsSaveCount

        let jobs = try await hub.queuePreviews(filmId: film.id)
        let jobId = try #require(jobs.first?.id)
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, await hub.getJobs().first(where: { $0.id == jobId })?.status != .completed {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await abSettle()

        let saves = await hub.renderQueue.jobsSaveCount - savesBefore
        // Queued, running, completed (plus slack); the old code saved once per frame (60+).
        #expect(saves <= 6, "jobs.json written \(saves) times for \(frames) frames")

        let progressTicks = log.snapshot().filter { event in
            if case .jobsChanged(let all, _) = event,
               let job = all.first(where: { $0.id == jobId }),
               job.status == .running, job.completedFrames > 0 {
                return true
            }
            return false
        }
        #expect(progressTicks.count >= 10)

        // What is on disk is the finished job with its final counts.
        let onDisk = FilmStore(paths: hub.paths).loadJobs()
        let saved = try #require(onDisk.first { $0.id == jobId })
        #expect(saved.status == .completed)
        #expect(saved.completedFrames == frames)
        await hub.stop()
    }

    // MARK: P4

    @Test("P4: shared date formatters still read both ISO 8601 forms and name log files by UTC day")
    func sharedDateFormatters() throws {
        struct Stamp: Codable { let at: Date }
        let decoder = ShotReviewJSON.makeDecoder()
        let plain = try decoder.decode(Stamp.self, from: Data(#"{"at":"2026-11-22T10:15:30Z"}"#.utf8))
        let fractional = try decoder.decode(Stamp.self, from: Data(#"{"at":"2026-11-22T10:15:30.250Z"}"#.utf8))
        #expect(fractional.at.timeIntervalSince(plain.at) == 0.25)
        #expect(throws: DecodingError.self) {
            try decoder.decode(Stamp.self, from: Data(#"{"at":"yesterday"}"#.utf8))
        }

        let encoded = try ShotReviewJSON.makeEncoder().encode(Stamp(at: plain.at))
        #expect(try decoder.decode(Stamp.self, from: encoded).at == plain.at)

        // 23:30 at UTC-5 is already the next day in UTC.
        var components = DateComponents()
        components.year = 2026; components.month = 11; components.day = 22
        components.hour = 23; components.minute = 30
        components.timeZone = TimeZone(secondsFromGMT: -5 * 3600)
        let date = try #require(Calendar(identifier: .gregorian).date(from: components))
        #expect(RotatingLogger.dayString(from: date) == "2026-11-23")

        // Many threads at once (the formatters are shared).
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            let json = Data(#"{"at":"2026-11-22T10:15:\#(String(format: "%02d", i % 60)).5Z"}"#.utf8)
            _ = try? ShotReviewJSON.makeDecoder().decode(Stamp.self, from: json)
        }
    }

    // MARK: P5

    @Test("P5: calls go straight to the hub; only when no hub is running is the app launched, once, and the call retried")
    func transportLaunchesOnlyWhenHubIsMissing() async throws {
        let root = try abTempDir("transport")
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = await abHub(root: root)
        let film = try await hub.openFilm(at: abMakeBlend(in: root).path, focusUI: false)

        let launches = OSAllocatedUnfairLock(initialState: 0)
        let transport = HTTPHubTransport(
            paths: hub.paths,
            session: .shared,
            launchTimeoutSeconds: 10,
            environment: ["SHOTREVIEW_APP_PATH": root.path],
            launchApp: { _ in
                launches.withLock { $0 += 1 }
                _ = try await hub.start()  // stands in for `open -g -a "Shot Review.app"`
            }
        )

        // No hub.json yet: the first call launches the "app" and is retried once.
        #expect(!FileManager.default.fileExists(atPath: hub.paths.hubJSONURL.path))
        let films = try await transport.listFilms()
        #expect(films.map(\.id) == [film.id])
        #expect(launches.withLock { $0 } == 1)

        // Hub running: no launch, no retry, for any number of calls.
        for _ in 0..<5 {
            _ = try await transport.status()
        }
        #expect(launches.withLock { $0 } == 1)

        // A hub error is passed on as is: nothing is launched or retried.
        await #expect(throws: HubClientError.self) {
            _ = try await transport.listNotes(filmId: UUID(), status: nil)
        }
        #expect(launches.withLock { $0 } == 1)
        await hub.stop()
    }

    @Test("P5: only errors that prove no hub was reached trigger a launch")
    func hubNotRunningClassification() {
        #expect(HTTPHubTransport.isHubNotRunning(HubAuthError.discoveryNotFound(URL(fileURLWithPath: "/tmp/hub.json"))))
        #expect(HTTPHubTransport.isHubNotRunning(URLError(.cannotConnectToHost)))
        // The request may have reached the hub: never resend (an edit in Blender would run twice).
        #expect(!HTTPHubTransport.isHubNotRunning(URLError(.timedOut)))
        #expect(!HTTPHubTransport.isHubNotRunning(URLError(.networkConnectionLost)))
        #expect(!HTTPHubTransport.isHubNotRunning(HubClientError.httpError(statusCode: 500, message: "x")))
    }

    @Test("P5: SHOTREVIEW_NO_AUTOLAUNCH still refuses to launch when no hub is running")
    func noAutolaunchStillHonoured() async throws {
        let root = try abTempDir("no-autolaunch")
        defer { try? FileManager.default.removeItem(at: root) }
        let launches = OSAllocatedUnfairLock(initialState: 0)
        let transport = HTTPHubTransport(
            paths: AppPaths(appSupportDir: root),
            session: .shared,
            launchTimeoutSeconds: 1,
            environment: ["SHOTREVIEW_NO_AUTOLAUNCH": "1", "SHOTREVIEW_APP_PATH": root.path],
            launchApp: { _ in launches.withLock { $0 += 1 } }
        )
        await #expect(throws: HubTransportError.self) {
            _ = try await transport.status()
        }
        #expect(launches.withLock { $0 } == 0)
    }

    @Test("P5: a tools/call reply is encoded once and matches the JSON-RPC response format")
    func toolCallReplyEncodedOnce() async throws {
        let root = try abTempDir("mcp-encode")
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = await abHub(root: root)
        _ = try await hub.openFilm(at: abMakeBlend(in: root).path, focusUI: false)
        let server = MCPServer(dispatcher: MCPToolDispatcher(transport: InProcessHubTransport(hub: hub)))

        let line = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"shot_status","arguments":{}}}"#
        let reply = try #require(await server.handleLine(line))
        #expect(!reply.contains("\n"))

        // Same bytes as the old path (result -> JSONValue -> JSONRPCResponse).
        let decoded = try ShotReviewJSON.makeDecoder().decode(JSONRPCResponse.self, from: Data(reply.utf8))
        #expect(decoded.id == .int(7))
        #expect(decoded.error == nil)
        let encoder = ShotReviewJSON.makeEncoder(prettyPrinted: false)
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let reencoded = try #require(String(data: try encoder.encode(decoded), encoding: .utf8))
        #expect(reencoded == reply)
        let text = try #require(decoded.result?["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(text.contains("TestFilm"))
        await hub.stop()
    }
}
