import Foundation
@testable import ShotReviewCore
import Testing

private struct VMNoDetector: ShotDetecting {
    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo {
        throw HubServiceError.validationError("detector called for \(blendPath)")
    }
}

/// A 12-frame colour movie is built once and copied into each test's own folder.
/// The build is shared as a task so parallel tests re-entering the actor wait for it instead of each building one.
private actor VMMovieCache {
    static let shared = VMMovieCache()
    private var build: Task<URL, any Error>?
    func movie() async throws -> URL {
        if let build { return try await build.value }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoMCPTests-shared-\(UUID().uuidString)", isDirectory: true)
        let task = Task { try await VideoTestFixtures.makeColorMovie(frames: 12, fps: 24, fpsBase: 1.001, in: dir) }
        build = task
        return try await task.value
    }
}

/// A bridge double with several Blender windows open; it records where edits and looks went.
private actor VMBridge: BridgeCommunicating {
    private(set) var registrations: [BridgeRegistration]
    private(set) var execPorts: [Int] = []
    private(set) var looks: [(port: Int, camera: String?, scene: String?, frame: Int)] = []

    init(registrations: [BridgeRegistration]) { self.registrations = registrations }

    func setRegistrations(_ new: [BridgeRegistration]) { registrations = new }
    func listBridges() async -> [BridgeRegistration] { registrations }
    func findBridge(forFilmPath filmPath: String?) async -> BridgeRegistration? {
        BridgeClient.match(in: registrations, forFilmPath: filmPath)
    }
    func ping(bridge: BridgeRegistration) async throws -> BridgePingResponse { BridgePingResponse() }
    func scene(bridge: BridgeRegistration, detail: String) async throws -> JSONValue { .object([:]) }
    func exec(bridge: BridgeRegistration, code: String, label: String) async throws -> BridgeExecResult {
        execPorts.append(bridge.port)
        return BridgeExecResult(ok: true)
    }
    func exec(bridge: BridgeRegistration, code: String, label: String, shots: [BridgeShotRef]) async throws -> BridgeExecResult {
        execPorts.append(bridge.port)
        return BridgeExecResult(ok: true)
    }
    func snapshot(bridge: BridgeRegistration, path: String) async throws -> BridgeSnapshotResult {
        BridgeSnapshotResult(ok: true, path: path)
    }
    func look(bridge: BridgeRegistration, camera: String?, scene: String?, frame: Int, width: Int, path: String) async throws -> BridgeLookResult {
        looks.append((bridge.port, camera, scene, frame))
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("PNG".utf8).write(to: url)
        return BridgeLookResult(ok: true, path: path, camera: camera, frame: frame, width: width, source: "bridge")
    }
    func save(bridge: BridgeRegistration) async throws -> BridgeSaveResult { BridgeSaveResult(ok: true, dirty: false) }
    func shots(bridge: BridgeRegistration) async throws -> DetectedFilmInfo {
        throw BridgeClientError.httpError(statusCode: 404, message: "unused")
    }
}

private struct VMFixture {
    let root: URL
    let hub: HubService
    let dispatcher: MCPToolDispatcher
    let movie: URL
    let blends: [URL]

    static func make(bridge: VMBridge? = nil) async throws -> VMFixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoMCPTests-\(UUID().uuidString)", isDirectory: true)
        let films = root.appendingPathComponent("Films", isDirectory: true)
        try FileManager.default.createDirectory(at: films, withIntermediateDirectories: true)
        let movie = films.appendingPathComponent("Voltik_test_v1.mov")
        try FileManager.default.copyItem(at: try await VMMovieCache.shared.movie(), to: movie)
        let blends = ["S4L.blend", "S4R.blend", "ONER_final.blend"].map { films.appendingPathComponent($0) }
        for blend in blends { try Data().write(to: blend) }
        let hub = HubService(
            paths: AppPaths(appSupportDir: root.appendingPathComponent("AppSupport", isDirectory: true)),
            detector: VMNoDetector(),
            bridgeClient: bridge,
            portRange: 0...0,
            trashItem: { try FileManager.default.removeItem(at: $0) }
        )
        await hub.loadStateWithoutHTTP(startRenderProcessing: false)
        return VMFixture(
            root: root, hub: hub,
            dispatcher: MCPToolDispatcher(transport: InProcessHubTransport(hub: hub)),
            movie: movie, blends: blends
        )
    }

    /// Three segments of four frames each.
    var mapJSON: JSONValue {
        func segment(_ name: String, _ start: Int, _ end: Int, _ blend: URL) -> JSONValue {
            .object([
                "name": .string(name), "videoStart": .int(start), "videoEnd": .int(end),
                "sources": .array([.object(["blend": .string(blend.path), "scene": .string("Scene"), "blendStart": .int(1)])]),
            ])
        }
        return .object([
            "version": .int(1),
            "segments": .array([
                segment("S4L", 1, 4, blends[0]), segment("S4R", 5, 8, blends[1]), segment("ONER", 9, 12, blends[2]),
            ]),
        ])
    }

    var sidecar: URL { AppPaths.sidecarMapURL(forVideoPath: movie.path) }

    func text(_ result: MCPToolCallResult) -> String {
        for item in result.content { if case .text(let t) = item { return t } }
        return ""
    }

    func json(_ result: MCPToolCallResult) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(text(result).utf8)) as? [String: Any])
    }

    /// The message of an error result (the tool wraps it as `{"error": "..."}`).
    func errorMessage(_ result: MCPToolCallResult) -> String {
        (try? json(result))?["error"] as? String ?? text(result)
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

private func registration(port: Int, blend: URL) -> BridgeRegistration {
    BridgeRegistration(port: port, pid: ProcessInfo.processInfo.processIdentifier, blender: "5.2.2", filepath: blend.path)
}

@Suite("Video MCP tools and bridge look by source")
struct VideoMCPTests {
    @Test func testShotOpenVideoPayload() async throws {
        let f = try await VMFixture.make()
        defer { f.cleanup() }
        let result = await f.dispatcher.callTool(
            name: "shot_open", arguments: ["path": .string(f.movie.path), "map": f.mapJSON]
        )
        #expect(result.isError != true)
        let payload = try f.json(result)
        #expect(payload["kind"] as? String == "video")
        #expect((payload["segments"] as? [Any])?.count == 3)
        #expect(payload["mappingVerified"] as? Bool == true)
        #expect((payload["warnings"] as? [Any])?.isEmpty == true)
        #expect(payload["queuedPreviewJobs"] == nil)
        #expect(FileManager.default.fileExists(atPath: f.sidecar.path))
        let status = await f.hub.status()
        #expect(status.queue.queued == 0 && status.queue.running == 0)
    }

    @Test func testShotOpenRefusesBadMap() async throws {
        let f = try await VMFixture.make()
        defer { f.cleanup() }
        let result = await f.dispatcher.callTool(
            name: "shot_open",
            arguments: ["path": .string(f.movie.path), "map": .object(["version": .int(1), "segments": .array([])])]
        )
        #expect(result.isError == true)
        #expect(f.errorMessage(result).contains("no segments"))
        #expect(!FileManager.default.fileExists(atPath: f.sidecar.path))
        let status = await f.hub.status()
        #expect(status.films.isEmpty)
    }

    @Test func testBlenderLookSourceWithoutBridgeErrors() async throws {
        let f = try await VMFixture.make()
        defer { f.cleanup() }
        let result = await f.dispatcher.callTool(
            name: "blender_look",
            arguments: ["source": .object(["blend": .string(f.blends[2].path), "frame": .int(3)])]
        )
        #expect(result.isError == true)
        #expect(f.errorMessage(result) == "ONER_final.blend isn't open in Blender. Ask Duvan to open it, then look again.")
    }

    @Test func testBlenderLookSourceUsesTheBridgeWithThatBlend() async throws {
        let bridge = VMBridge(registrations: [
            registration(port: 9001, blend: URL(fileURLWithPath: "/tmp/other.blend")),
        ])
        let f = try await VMFixture.make(bridge: bridge)
        defer { f.cleanup() }
        // Not open anywhere: still an error, and nothing is rendered in the background.
        let missing = await f.dispatcher.callTool(
            name: "blender_look",
            arguments: ["source": .object(["blend": .string(f.blends[2].path), "frame": .int(3)])]
        )
        #expect(missing.isError == true)
        #expect(await bridge.looks.isEmpty)

        await bridge.setRegistrations([
            registration(port: 9001, blend: f.blends[0]),
            registration(port: 9002, blend: f.blends[2]),
        ])
        let g = f
        let open = bridge
        let result = await g.dispatcher.callTool(
            name: "blender_look",
            arguments: ["source": .object([
                "blend": .string(g.blends[2].path), "scene": .string("Scene.002"),
                "camera": .string("Cam_oner"), "frame": .int(7),
            ])]
        )
        #expect(result.isError != true)
        let looks = await open.looks
        #expect(looks.count == 1)
        #expect(looks.first?.port == 9002 && looks.first?.scene == "Scene.002")
        #expect(looks.first?.camera == "Cam_oner" && looks.first?.frame == 7)
        let payload = try g.json(result)
        #expect(payload["source"] as? String == "bridge" && payload["frame"] as? Int == 7)
    }

    @Test func testBlenderLookNeedsShotOrSource() async throws {
        let f = try await VMFixture.make()
        defer { f.cleanup() }
        let result = await f.dispatcher.callTool(name: "blender_look", arguments: [:])
        #expect(result.isError == true)
        #expect(f.text(result).contains("'shot' or 'source'"))
    }

    @Test func testShotRenderOnVideoErrors() async throws {
        let f = try await VMFixture.make()
        defer { f.cleanup() }
        _ = await f.dispatcher.callTool(name: "shot_open", arguments: ["path": .string(f.movie.path), "map": f.mapJSON])
        for tool in ["shot_render", "shot_preview"] {
            let result = await f.dispatcher.callTool(name: tool, arguments: ["film": .string(f.movie.path)])
            #expect(result.isError == true, "\(tool)")
            #expect(f.errorMessage(result) == HubService.videoRefusal, "\(tool)")
        }
    }

    @Test func testExecWithVideoNoteTargetsSourceBlend() async throws {
        let bridge = VMBridge(registrations: [
            registration(port: 9001, blend: URL(fileURLWithPath: "/tmp/other.blend")),
        ])
        let g = try await VMFixture.make(bridge: bridge)
        defer { g.cleanup() }
        await bridge.setRegistrations([
            registration(port: 9001, blend: g.blends[0]),
            registration(port: 9002, blend: g.blends[2]),
        ])
        let film = try await g.hub.openVideo(at: g.movie.path, map: try JSONDecoder().decode(VideoMap.self, from: JSONEncoder().encode(g.mapJSON))).film
        let oner = try #require(film.shots.first { $0.name == "ONER" })
        let note = try await g.hub.createNote(filmId: film.id, shotId: oner.id, blendFrame: 10, filmFrame: 10, text: "make it warmer")

        let result = await g.dispatcher.callTool(
            name: "blender_exec",
            arguments: ["code": .string("result = 1"), "label": .string("Warm"), "note": .string(note.id.uuidString)]
        )
        #expect(result.isError != true, "\(g.text(result))")
        #expect(await bridge.execPorts == [9002])

        // Without a note there is no .blend to go to.
        let bare = await g.dispatcher.callTool(
            name: "blender_exec",
            arguments: ["code": .string("result = 1"), "label": .string("Warm"), "film": .string(g.movie.path)]
        )
        #expect(bare.isError == true)
        #expect(g.errorMessage(bare) == "This is a video. Pass the note's source .blend path as 'film'.")
        #expect(await bridge.execPorts == [9002])
    }

    /// A v1 note carried to v2: Claude sees v2's path as the note's video and passes it as `film`.
    @Test func testExecWithCarriedNoteAndNewerVideoFindsTheNote() async throws {
        let bridge = VMBridge(registrations: [])
        let g = try await VMFixture.make(bridge: bridge)
        defer { g.cleanup() }
        await bridge.setRegistrations([registration(port: 9002, blend: g.blends[2])])
        let map = try JSONDecoder().decode(VideoMap.self, from: JSONEncoder().encode(g.mapJSON))
        let v1 = try await g.hub.openVideo(at: g.movie.path, map: map).film
        let oner = try #require(v1.shots.first { $0.name == "ONER" })
        let note = try await g.hub.createNote(filmId: v1.id, shotId: oner.id, blendFrame: 10, filmFrame: 10, text: "warmer")
        _ = try await g.hub.updateNote(noteId: note.id, request: UpdateNoteRequest(status: .fixed, reply: "done"))

        let v2Path = g.root.appendingPathComponent("Films/Voltik_test_v2.mov")
        try FileManager.default.copyItem(at: g.movie, to: v2Path)
        var map2 = map
        map2.previous = "Voltik_test_v1.mov"
        let v2 = try await g.hub.openVideo(at: v2Path.path, map: map2).film
        #expect(await g.hub.carriedNotes(for: v2.id).map(\.note.id) == [note.id])

        let result = await g.dispatcher.callTool(
            name: "blender_exec",
            arguments: [
                "code": .string("result = 1"), "label": .string("Warm"),
                "note": .string(note.id.uuidString), "film": .string(v2Path.path),
            ]
        )
        #expect(result.isError != true, "\(g.text(result))")
        #expect(await bridge.execPorts == [9002])
    }

    /// Split halves share a scene and a frame: their looks must not write the same file.
    @Test func testLooksOfSplitHalvesDoNotCollide() async throws {
        let bridge = VMBridge(registrations: [])
        let f = try await VMFixture.make(bridge: bridge)
        defer { f.cleanup() }
        await bridge.setRegistrations([registration(port: 9002, blend: f.blends[2])])
        func look(_ camera: String) async throws -> String {
            let result = await f.dispatcher.callTool(
                name: "blender_look",
                arguments: ["source": .object([
                    "blend": .string(f.blends[2].path), "scene": .string("Scene"),
                    "camera": .string(camera), "frame": .int(600),
                ])]
            )
            #expect(result.isError != true, "\(f.text(result))")
            return try #require(try f.json(result)["path"] as? String)
        }
        let left = try await look("Cam_S4L")
        let right = try await look("Cam_S4R")
        #expect(left != right)
        #expect(left.hasSuffix("Scene_Cam_S4L-f600.png") && right.hasSuffix("Scene_Cam_S4R-f600.png"))
    }
}
