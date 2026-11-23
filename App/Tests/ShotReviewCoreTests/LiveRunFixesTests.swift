import CoreGraphics
import Foundation
import ImageIO
import os
import ShotReviewCore
import Testing
import UniformTypeIdentifiers

// Tests for the problems found in the first live run (HANDOFF.md, 2026-11-22).

// MARK: - Test Doubles

private struct LRStubDetector: ShotDetecting {
    let info: DetectedFilmInfo

    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo {
        info
    }
}

private struct LRPNGExecutor: RenderExecutor {
    func execute(
        request: RenderExecutionRequest,
        onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
        onOutputLine: @escaping @Sendable (String) -> Void
    ) async throws {
        let outDir = URL(fileURLWithPath: request.config.outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        for frame in request.config.frameStart...request.config.frameEnd {
            let pngURL = outDir.appendingPathComponent(String(format: "%04d.png", frame))
            try writeLRPNG(to: pngURL)
            onOutputLine("Fra:\(frame) Mem:10.00M")
            onOutputLine("Saved: '\(pngURL.path)'")
        }
    }
}

private func writeLRPNG(to url: URL) throws {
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
    ctx.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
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

/// A bridge that reports affected shots like the 1.1.0 Blender extension does.
private actor LRBridge: BridgeCommunicating {
    let registration: BridgeRegistration
    var result: BridgeExecResult = BridgeExecResult(ok: true)
    private(set) var receivedShots: [BridgeShotRef] = []

    init(registration: BridgeRegistration) {
        self.registration = registration
    }

    func setResult(_ result: BridgeExecResult) {
        self.result = result
    }

    func listBridges() async -> [BridgeRegistration] { [registration] }

    func findBridge(forFilmPath filmPath: String?) async -> BridgeRegistration? { registration }

    func ping(bridge: BridgeRegistration) async throws -> BridgePingResponse { BridgePingResponse() }

    func scene(bridge: BridgeRegistration, detail: String) async throws -> JSONValue { .object([:]) }

    func exec(bridge: BridgeRegistration, code: String, label: String) async throws -> BridgeExecResult {
        Issue.record("Hub should pass the film's shots to the bridge")
        return result
    }

    func exec(bridge: BridgeRegistration, code: String, label: String, shots: [BridgeShotRef]) async throws -> BridgeExecResult {
        receivedShots = shots
        return result
    }

    func snapshot(bridge: BridgeRegistration, path: String) async throws -> BridgeSnapshotResult {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("SNAPSHOT".utf8).write(to: url)
        return BridgeSnapshotResult(ok: true, path: path)
    }

    func look(bridge: BridgeRegistration, camera: String?, scene: String?, frame: Int, width: Int, path: String) async throws -> BridgeLookResult {
        BridgeLookResult(ok: true, path: path)
    }

    func save(bridge: BridgeRegistration) async throws -> BridgeSaveResult { BridgeSaveResult(ok: true, dirty: false) }

    func shots(bridge: BridgeRegistration) async throws -> DetectedFilmInfo {
        throw BridgeClientError.httpError(statusCode: 404, message: "use the detector")
    }
}

private struct LRFixture {
    let root: URL
    let blendURL: URL
    let hub: HubService
    let bridge: LRBridge
    let film: Film

    static func make(_ label: String) async throws -> LRFixture {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("shotreview-\(label)-\(UUID().uuidString)", isDirectory: true)
        let filmDir = root.appendingPathComponent("Film", isDirectory: true)
        try fm.createDirectory(at: filmDir, withIntermediateDirectories: true)
        let blendURL = filmDir.appendingPathComponent("TestFilm.blend")
        try Data("BLEND".utf8).write(to: blendURL)

        let info = DetectedFilmInfo(
            blendFile: blendURL.path,
            fps: 24,
            fpsBase: 1.001,
            resolutionWidth: 32,
            resolutionHeight: 18,
            strategy: "camera_markers",
            blenderVersion: "5.2.2",
            shots: [
                DetectedShot(name: "sh010", scene: "Scene", camera: "Cam_sh010", frameStart: 1, frameEnd: 3),
                DetectedShot(name: "sh020", scene: "Scene", camera: "Cam_sh020", frameStart: 4, frameEnd: 6),
                DetectedShot(name: "sh030", scene: "Scene", camera: "Cam_sh030", frameStart: 7, frameEnd: 9),
            ]
        )
        let bridge = LRBridge(
            registration: BridgeRegistration(port: 9520, pid: 1, blender: "5.2.2", filepath: blendURL.path, dirty: true)
        )
        let hub = HubService(
            paths: AppPaths(appSupportDir: root.appendingPathComponent("AppSupport", isDirectory: true)),
            detector: LRStubDetector(info: info),
            executor: LRPNGExecutor(),
            bridgeClient: bridge,
            renderScriptURLOverride: root.appendingPathComponent("render_shot.py")
        )
        await hub.loadStateWithoutHTTP(startRenderProcessing: true)
        let film = try await hub.openFilm(at: blendURL.path, focusUI: false)
        return LRFixture(root: root, blendURL: blendURL, hub: hub, bridge: bridge, film: film)
    }

    func shot(_ name: String) async throws -> Shot {
        let film = try #require(await hub.getFilm(id: film.id))
        return try #require(film.shots.first { $0.name == name })
    }

    func renderPreviews() async throws {
        let jobs = try await hub.queuePreviews(filmId: film.id)
        let ids = Set(jobs.map(\.id))
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            let done = await hub.getJobs().filter { ids.contains($0.id) && $0.status == .completed }
            if done.count == ids.count { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for previews")
    }

    func cleanup() async {
        await hub.stop()
        try? FileManager.default.removeItem(at: root)
    }
}

// MARK: - Tests

@Suite("First live run fixes")
struct LiveRunFixesTests {

    @Test("An object edit marks every shot the bridge reports, and only those")
    func bridgeAffectedShotsMarkShotsDirty() async throws {
        let fx = try await LRFixture.make("affected")
        defer { Task { await fx.cleanup() } }
        try await fx.renderPreviews()

        let sh010 = try await fx.shot("sh010")
        let sh030 = try await fx.shot("sh030")
        await fx.bridge.setResult(
            BridgeExecResult(
                ok: true,
                changedDatablocks: ["Object \"BrushedCylinder\""],
                sharedDatablocksChanged: [],
                affectedShots: [
                    BridgeAffectedShot(id: sh010.id.uuidString, reason: "Object \"BrushedCylinder\" is in shot"),
                    BridgeAffectedShot(id: sh030.id.uuidString, reason: "Object \"BrushedCylinder\" is in shot"),
                ],
                undoStep: true
            )
        )

        let result = try await fx.hub.bridgeExec(code: "...", label: "Shrink top cylinder", filmIdentifier: fx.film.id.uuidString)

        let sent = await fx.bridge.receivedShots
        #expect(sent.map(\.name) == ["sh010", "sh020", "sh030"])
        #expect(sent.first?.camera == "Cam_sh010" && sent.first?.frameStart == 1 && sent.first?.frameEnd == 3)
        #expect(result.shotsMarkedDirty == ["sh010", "sh030"])
        #expect(result.sharedDatablocksChanged.isEmpty)
        #expect(try await fx.shot("sh010").dirtyPreview)
        #expect(try await fx.shot("sh010").dirtyReason == "Shrink top cylinder (Object \"BrushedCylinder\" is in shot)")
        #expect(try await fx.shot("sh020").dirtyPreview == false)
        #expect(try await fx.shot("sh030").dirtyPreview)
        // A bridge that reports shots is trusted for shared changes too: no Material/Light prefix guessing.
        #expect(try #require(await fx.hub.getFilm(id: fx.film.id)).pendingSharedDatablocks.isEmpty)
    }

    @Test("A read-only exec changes nothing in Shot Review")
    func readOnlyExecMarksNothing() async throws {
        let fx = try await LRFixture.make("readonly")
        defer { Task { await fx.cleanup() } }
        try await fx.renderPreviews()
        await fx.bridge.setResult(BridgeExecResult(ok: true, result: "[1.0, 2.0]", affectedShots: [], undoStep: false))

        let result = try await fx.hub.bridgeExec(code: "...", label: "Read camera positions", filmIdentifier: fx.film.id.uuidString)

        #expect(result.shotsMarkedDirty.isEmpty)
        #expect(result.undoStep == false)
        let film = try #require(await fx.hub.getFilm(id: fx.film.id))
        #expect(film.shots.allSatisfy { !$0.dirtyPreview })
        #expect(film.pendingSharedDatablocks.isEmpty)
    }

    @Test("fixedInRev is the first preview queued after the fix, and Check Fixes compares against it")
    func fixedInRevIsTheRevisionThatShowsTheFix() async throws {
        let fx = try await LRFixture.make("fixedrev")
        defer { Task { await fx.cleanup() } }
        try await fx.renderPreviews()  // rev 1

        let sh010 = try await fx.shot("sh010")
        let note = try await fx.hub.createNote(filmId: fx.film.id, shotId: sh010.id, blendFrame: 2, filmFrame: 1, text: "Make the top smaller")
        #expect(note.madeOnRev == 1)
        _ = try await fx.hub.sendNotes(filmId: fx.film.id)
        _ = await fx.hub.waitForEvents(filmId: fx.film.id, seconds: 1)

        let fixed = try await fx.hub.updateNote(
            filmId: fx.film.id,
            noteId: note.id,
            request: UpdateNoteRequest(status: .fixed, reply: "Shrank it to 75%.")
        )
        #expect(fixed.fixedInRev == nil)  // not rendered yet

        try await fx.renderPreviews()  // rev 2 for sh010 only
        let afterRender = try #require(await fx.hub.getNotes(filmId: fx.film.id).first { $0.id == note.id })
        #expect(afterRender.fixedInRev == 2)

        // A later re-render of the shot doesn't move the fix's revision.
        _ = try await fx.hub.markAllShotsDirtyAndPreview(filmId: fx.film.id)
        let deadline = Date().addingTimeInterval(15)
        while try await fx.shot("sh010").previewRev != 3, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let latest = try #require(await fx.hub.getNotes(filmId: fx.film.id).first { $0.id == note.id })
        #expect(latest.fixedInRev == 2)

        let film = try #require(await fx.hub.getFilm(id: fx.film.id))
        let state = FixComparisonResolver.resolve(note: latest, shot: try await fx.shot("sh010"), film: film, activeJobs: [])
        guard case .ready(_, let afterURL, let beforeRev, let afterRev) = state.status else {
            Issue.record("Expected a ready comparison, got \(state.status)")
            return
        }
        #expect(beforeRev == 1)
        #expect(afterRev == 2)
        #expect(afterURL.path.contains("/2/0002.png"))
    }

    @Test("A preview queued before the fix doesn't count as showing it")
    func previewQueuedBeforeFixIsIgnored() async throws {
        let fx = try await LRFixture.make("fixedrev-early")
        defer { Task { await fx.cleanup() } }
        try await fx.renderPreviews()

        let sh010 = try await fx.shot("sh010")
        let note = try await fx.hub.createNote(filmId: fx.film.id, shotId: sh010.id, blendFrame: 2, filmFrame: 1, text: "Warmer")
        _ = try await fx.hub.sendNotes(filmId: fx.film.id)
        _ = await fx.hub.waitForEvents(filmId: fx.film.id, seconds: 1)

        // Queue a preview first (it snapshots the scene now), then mark the note fixed.
        _ = try await fx.hub.markAllShotsDirtyAndPreview(filmId: fx.film.id)
        try await Task.sleep(for: .milliseconds(5))
        _ = try await fx.hub.updateNote(
            filmId: fx.film.id,
            noteId: note.id,
            request: UpdateNoteRequest(status: .fixed, reply: "Warmed the key light.")
        )
        let deadline = Date().addingTimeInterval(15)
        while try await fx.shot("sh010").previewRev != 2, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let latest = try #require(await fx.hub.getNotes(filmId: fx.film.id).first { $0.id == note.id })
        #expect(latest.fixedInRev == nil)
    }

    @Test("A praise note can be closed as 'noted' without marking shots or sounding like a refusal")
    func notedStatusClosesNoteWithoutDirtyingShots() async throws {
        let fx = try await LRFixture.make("noted")
        defer { Task { await fx.cleanup() } }
        try await fx.renderPreviews()

        let sh020 = try await fx.shot("sh020")
        let note = try await fx.hub.createNote(filmId: fx.film.id, shotId: sh020.id, blendFrame: 5, filmFrame: 4, text: "good finish")
        _ = try await fx.hub.sendNotes(filmId: fx.film.id)
        _ = await fx.hub.waitForEvents(filmId: fx.film.id, seconds: 1)

        let noted = try await fx.hub.updateNote(
            filmId: fx.film.id,
            noteId: note.id,
            request: UpdateNoteRequest(status: .noted, reply: "Thanks, keeping the finish as is.")
        )
        #expect(noted.status == .noted)
        #expect(noted.replies.last?.from == .claude)
        #expect(try await fx.shot("sh020").dirtyPreview == false)

        // Through MCP too.
        let dispatcher = MCPToolDispatcher(transport: InProcessHubTransport(hub: fx.hub))
        let mcp = await dispatcher.callTool(
            name: "shot_note_update",
            arguments: ["note": .string(note.id.uuidString), "status": .string("noted"), "reply": .string("Thanks!")]
        )
        #expect(mcp.isError != true)
        let schema = MCPToolDispatcher.allTools.first { $0.name == "shot_note_update" }
        #expect(String(describing: schema).contains("noted"))
    }

    @Test("A newer shot_wait replaces an older one from the same Claude session")
    func newerWaitSupersedesOlder() async throws {
        let fx = try await LRFixture.make("supersede")
        defer { Task { await fx.cleanup() } }
        let hub = fx.hub
        let filmId = fx.film.id

        let older = Task { await hub.waitForEvents(filmId: filmId, seconds: 20, client: WaitClient(id: "chat-A", seq: 1)) }
        try await Task.sleep(for: .milliseconds(50))
        let started = Date()
        let newer = Task { await hub.waitForEvents(filmId: filmId, seconds: 20, client: WaitClient(id: "chat-A", seq: 2)) }
        // Another Claude chat's wait is left alone.
        let otherChat = Task { await hub.waitForEvents(filmId: filmId, seconds: 20, client: WaitClient(id: "chat-B", seq: 1)) }

        let olderResult = await older.value
        #expect(olderResult.hasEvents == false)
        #expect(olderResult.endReason == "superseded")
        #expect(Date().timeIntervalSince(started) < 2)

        // A late chunk of the older call ends at once instead of taking events.
        let lateChunk = await hub.waitForEvents(filmId: filmId, seconds: 20, client: WaitClient(id: "chat-A", seq: 1))
        #expect(lateChunk.endReason == "superseded")

        let sh010 = try await fx.shot("sh010")
        _ = try await hub.createNote(filmId: filmId, shotId: sh010.id, blendFrame: 2, filmFrame: 1, text: "Brighter")
        _ = try await hub.sendNotes(filmId: filmId)

        let newerResult = await newer.value
        #expect(newerResult.hasEvents)
        #expect(newerResult.notes.count == 1)
        #expect(await otherChat.value.hasEvents)
    }

    @Test("Cancelling a shot_wait leaves Duvan's notes for the next wait")
    func cancelledWaitKeepsEvents() async throws {
        let fx = try await LRFixture.make("cancel")
        defer { Task { await fx.cleanup() } }
        let hub = fx.hub
        let filmId = fx.film.id
        let client = WaitClient(id: "chat-A", seq: 7)

        let waiting = Task { await hub.waitForEvents(filmId: filmId, seconds: 20, client: client) }
        try await Task.sleep(for: .milliseconds(50))
        await hub.cancelWait(client: client)
        let cancelled = await waiting.value
        #expect(cancelled.endReason == "cancelled")

        let sh010 = try await fx.shot("sh010")
        _ = try await hub.createNote(filmId: filmId, shotId: sh010.id, blendFrame: 2, filmFrame: 1, text: "Brighter")
        _ = try await hub.sendNotes(filmId: filmId)

        // A chunk of the cancelled call arriving late doesn't take them...
        #expect(await hub.waitForEvents(filmId: filmId, seconds: 5, client: client).endReason == "superseded")
        // ...the next call does.
        let next = await hub.waitForEvents(filmId: filmId, seconds: 5, client: WaitClient(id: "chat-A", seq: 8))
        #expect(next.hasEvents)
        #expect(next.notes.count == 1)
    }

    @Test("The MCP server answers other calls while shot_wait runs, and drops a cancelled wait's reply")
    func mcpServerRunsRequestsConcurrently() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("shotreview-mcp-concurrency-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = HubService(paths: AppPaths(appSupportDir: root))
        await hub.loadStateWithoutHTTP(startRenderProcessing: false)
        let server = MCPServer(dispatcher: MCPToolDispatcher(transport: InProcessHubTransport(hub: hub)))

        let stdin = Pipe()
        let stdout = Pipe()
        let loop = Task { await server.runStdioLoop(input: stdin.fileHandleForReading, output: stdout.fileHandleForWriting) }

        func send(_ json: String) throws {
            try stdin.fileHandleForWriting.write(contentsOf: Data((json + "\n").utf8))
        }

        var lines = stdout.fileHandleForReading.bytes.lines.makeAsyncIterator()
        func nextId() async throws -> Int? {
            guard let line = try await lines.next(),
                  let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            else { return nil }
            return object["id"] as? Int
        }

        let started = Date()
        try send(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"shot_wait","arguments":{"seconds":30}}}"#)
        try send(#"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#)
        #expect(try await nextId() == 3)
        #expect(Date().timeIntervalSince(started) < 5)

        try send(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":2,"reason":"user interrupt"}}"#)
        try send(#"{"jsonrpc":"2.0","id":4,"method":"ping"}"#)
        #expect(try await nextId() == 4)

        try stdin.fileHandleForWriting.close()
        await loop.value
        #expect(Date().timeIntervalSince(started) < 10)  // the cancelled 30 s wait ended early
        try stdout.fileHandleForWriting.close()
        var rest: [Int] = []
        while let id = try await nextId() {
            rest.append(id)
        }
        #expect(rest.isEmpty)  // no reply for the cancelled request
    }

    @Test("Settings flags an installed Blender add-on that is older than the bundled one")
    func outdatedAddonNeedsUpdate() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shotreview-manifest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let manifest = dir.appendingPathComponent("blender_manifest.toml")
        try Data("schema_version = \"1.0.0\"\n\nid = \"shot_review_bridge\"\nversion = \"1.0.0\"\n".utf8).write(to: manifest)
        #expect(ClaudeSetup.manifestVersion(at: manifest) == "1.0.0")

        let bundled = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("BlenderAddon/shot_review_bridge/blender_manifest.toml")
        #expect(ClaudeSetup.manifestVersion(at: bundled) == ShotReviewInfo.bridgeVersion)
    }
}
