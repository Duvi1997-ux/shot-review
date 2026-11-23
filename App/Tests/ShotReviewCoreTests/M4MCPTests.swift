import CoreGraphics
import Foundation
import ImageIO
import ShotReviewCore
import Testing
import UniformTypeIdentifiers

// MARK: - Test Doubles

private struct M4StubDetector: ShotDetecting {
    let info: DetectedFilmInfo

    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo {
        info
    }
}

private struct M4FastRenderExecutor: RenderExecutor {
    func execute(
        request: RenderExecutionRequest,
        onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
        onOutputLine: @escaping @Sendable (String) -> Void
    ) async throws {
        let outDir = URL(fileURLWithPath: request.config.outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        for frame in request.config.frameStart...request.config.frameEnd {
            let pngURL = outDir.appendingPathComponent(String(format: "%04d.png", frame))
            try writeTestPNG(width: 160, height: 90, rgb: (40, 120, 200), to: pngURL)
            onOutputLine("Fra:\(frame) Mem:10.00M")
            onOutputLine("Saved: '\(pngURL.path)'")
        }
    }
}

private actor M4MockBridge: BridgeCommunicating {
    var registration: BridgeRegistration?
    var scenePayload: JSONValue
    var execHandler: (@Sendable (String, String) -> BridgeExecResult)?
    var lookDimensions: (width: Int, height: Int) = (2000, 1125)
    var saveCallCount: Int = 0
    var snapshotCallCount: Int = 0
    var lastLookRequest: (camera: String?, frame: Int, width: Int, path: String)?

    init(registration: BridgeRegistration?, scenePayload: JSONValue = .object(["activeScene": .string("Scene")])) {
        self.registration = registration
        self.scenePayload = scenePayload
    }

    func setExecHandler(_ handler: @escaping @Sendable (String, String) -> BridgeExecResult) {
        self.execHandler = handler
    }

    func listBridges() async -> [BridgeRegistration] {
        registration.map { [$0] } ?? []
    }

    func findBridge(forFilmPath filmPath: String?) async -> BridgeRegistration? {
        guard let registration else { return nil }
        if let filmPath, !filmPath.isEmpty {
            return BridgeClient.normalizedPath(registration.filepath) == BridgeClient.normalizedPath(filmPath)
                ? registration
                : nil
        }
        return registration
    }

    func ping(bridge: BridgeRegistration) async throws -> BridgePingResponse {
        BridgePingResponse(ok: true, blender: bridge.blender, filepath: bridge.filepath, dirty: bridge.dirty, pid: bridge.pid)
    }

    func scene(bridge: BridgeRegistration, detail: String) async throws -> JSONValue {
        .object([
            "detail": .string(detail),
            "scene": scenePayload,
            "filepath": .string(bridge.filepath),
        ])
    }

    func exec(bridge: BridgeRegistration, code: String, label: String) async throws -> BridgeExecResult {
        if let execHandler {
            return execHandler(code, label)
        }
        return BridgeExecResult(ok: true, stdout: "executed: \(label)", changedDatablocks: [])
    }

    func snapshot(bridge: BridgeRegistration, path: String) async throws -> BridgeSnapshotResult {
        snapshotCallCount += 1
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("BLENDER-SNAPSHOT".utf8).write(to: url)
        return BridgeSnapshotResult(ok: true, path: path)
    }

    func look(bridge: BridgeRegistration, camera: String?, scene: String?, frame: Int, width: Int, path: String) async throws -> BridgeLookResult {
        lastLookRequest = (camera, frame, width, path)
        let url = URL(fileURLWithPath: path)
        try writeTestPNG(width: lookDimensions.width, height: lookDimensions.height, rgb: (220, 140, 60), to: url)
        return BridgeLookResult(ok: true, path: path, camera: camera, frame: frame, width: width, source: "bridge")
    }

    func save(bridge: BridgeRegistration) async throws -> BridgeSaveResult {
        saveCallCount += 1
        return BridgeSaveResult(ok: true, filepath: bridge.filepath, dirty: false)
    }

    func shots(bridge: BridgeRegistration) async throws -> DetectedFilmInfo {
        DetectedFilmInfo(
            blendFile: bridge.filepath,
            fps: 24,
            fpsBase: 1.001,
            resolutionWidth: 1920,
            resolutionHeight: 1080,
            strategy: "camera_markers",
            blenderVersion: bridge.blender,
            shots: []
        )
    }
}

private func writeTestPNG(width: Int, height: Int, rgb: (UInt8, UInt8, UInt8), to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo.rawValue
    ) else {
        throw NoteImageCompositorError.graphicsContextFailed
    }
    ctx.setFillColor(
        red: CGFloat(rgb.0) / 255.0,
        green: CGFloat(rgb.1) / 255.0,
        blue: CGFloat(rgb.2) / 255.0,
        alpha: 1.0
    )
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

    guard let img = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else {
        throw NoteImageCompositorError.encodingFailed("Failed writing PNG")
    }
    CGImageDestinationAddImage(dest, img, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw NoteImageCompositorError.encodingFailed("Failed finalizing PNG")
    }
}

private func decodeCGImage(from data: Data) throws -> CGImage {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
    else {
        throw NoteImageCompositorError.encodingFailed("Invalid image bytes")
    }
    return img
}

private func rpcCall(
    server: MCPServer,
    id: Int,
    method: String,
    params: JSONValue? = nil
) async throws -> JSONRPCResponse {
    let req = JSONRPCRequest(id: .int(id), method: method, params: params)
    let reqData = try ShotReviewJSON.makeEncoder(prettyPrinted: false).encode(req)
    let reqLine = try #require(String(data: reqData, encoding: .utf8))
    let replyLine = try #require(await server.handleLine(reqLine))
    return try ShotReviewJSON.makeDecoder().decode(JSONRPCResponse.self, from: Data(replyLine.utf8))
}

private func callMCPTool(
    server: MCPServer,
    id: Int,
    name: String,
    arguments: [String: JSONValue] = [:]
) async throws -> MCPToolCallResult {
    let resp = try await rpcCall(
        server: server,
        id: id,
        method: "tools/call",
        params: .object([
            "name": .string(name),
            "arguments": .object(arguments),
        ])
    )
    #expect(resp.error == nil)
    let result = try #require(resp.result)
    return try result.decode(MCPToolCallResult.self)
}

// MARK: - M4 MCP + Bridge Tests

@Suite("ShotReviewCore M4 MCP + Bridge Tests")
struct M4MCPTests {
    @Test("MCP protocol handshake, ping, notifications, and all 14 tool definitions")
    func protocolHandshakeAndToolCatalog() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("shotreview-m4-proto-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let hub = HubService(paths: AppPaths(appSupportDir: tmpRoot))
        await hub.loadStateWithoutHTTP(startRenderProcessing: false)
        let server = MCPServer(dispatcher: MCPToolDispatcher(transport: InProcessHubTransport(hub: hub)))

        // 1. initialize
        let initResp = try await rpcCall(
            server: server,
            id: 1,
            method: "initialize",
            params: .object([
                "protocolVersion": .string("2025-03-26"),
                "clientInfo": .object(["name": .string("test-client"), "version": .string("1.0")]),
            ])
        )
        #expect(initResp.error == nil)
        let initResult = try #require(initResp.result)
        #expect(initResult["protocolVersion"]?.stringValue == "2025-03-26")
        #expect(initResult["serverInfo"]?["name"]?.stringValue == "shot-review")
        #expect(initResult["serverInfo"]?["version"]?.stringValue == ShotReviewInfo.version)
        #expect(initResult["capabilities"]?["tools"]?["listChanged"]?.boolValue == false)
        let instructions = try #require(initResult["instructions"]?.stringValue)
        #expect(!instructions.isEmpty)
        #expect(instructions.contains("shot_wait"))
        #expect(instructions.contains("blender_exec"))

        // 2. notifications/initialized -> no reply
        let notifReply = await server.handleLine("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}")
        #expect(notifReply == nil)

        // 3. ping -> {}
        let pingResp = try await rpcCall(server: server, id: 2, method: "ping")
        #expect(pingResp.error == nil)
        #expect(pingResp.result == .object([:]))

        // 4. tools/list -> all 14 exact SPEC §11.1 tools
        let listResp = try await rpcCall(server: server, id: 3, method: "tools/list")
        #expect(listResp.error == nil)
        let toolsArray = try #require(listResp.result?["tools"]?.arrayValue)
        let names = toolsArray.compactMap { $0["name"]?.stringValue }
        let expectedNames = [
            "shot_status",
            "shot_open",
            "shot_film",
            "shot_wait",
            "shot_notes",
            "shot_note_update",
            "shot_ask",
            "blender_scene",
            "blender_exec",
            "blender_look",
            "blender_save",
            "shot_preview",
            "shot_render",
            "shot_job",
        ]
        #expect(names.count == 14)
        #expect(Set(names) == Set(expectedNames))

        for tool in toolsArray {
            #expect(tool["description"]?.stringValue?.isEmpty == false)
            #expect(tool["inputSchema"]?["type"]?.stringValue == "object")
            #expect(tool["inputSchema"]?["properties"]?.objectValue != nil)
        }

        // 5. unknown method -> -32601
        let unknownResp = try await rpcCall(server: server, id: 4, method: "does/not/exist")
        #expect(unknownResp.error?.code == JSONRPCError.methodNotFound)

        // 6. invalid JSON -> -32700
        let parseLine = try #require(await server.handleLine("{bad json"))
        let parseResp = try ShotReviewJSON.makeDecoder().decode(JSONRPCResponse.self, from: Data(parseLine.utf8))
        #expect(parseResp.error?.code == JSONRPCError.parseError)
    }

    @Test("MCP_TOOL_TIMEOUT budget calculation handles defaults, ms, seconds, and explicit overrides")
    func waitTimeoutBudgetCalculation() {
        #expect(MCPToolDispatcher.computeWaitBudgetSeconds(requestedSeconds: nil, environment: [:]) == 540)
        #expect(
            MCPToolDispatcher.computeWaitBudgetSeconds(
                requestedSeconds: nil,
                environment: ["MCP_TOOL_TIMEOUT": "600000"]
            ) == 540
        )
        #expect(
            MCPToolDispatcher.computeWaitBudgetSeconds(
                requestedSeconds: nil,
                environment: ["MCP_TOOL_TIMEOUT": "100000"]
            ) == 90
        )
        #expect(
            MCPToolDispatcher.computeWaitBudgetSeconds(
                requestedSeconds: nil,
                environment: ["MCP_TOOL_TIMEOUT": "200"]
            ) == 180
        )
        #expect(
            MCPToolDispatcher.computeWaitBudgetSeconds(
                requestedSeconds: 42,
                environment: ["MCP_TOOL_TIMEOUT": "600000"]
            ) == 42
        )
    }

    @Test("Full scripted MCP workflow with inline images, note fixes, questions, previews, and Blender Bridge")
    func fullScriptedMCPWorkflow() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("shotreview-m4-flow-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let filmDir = tmpRoot.appendingPathComponent("FilmDir", isDirectory: true)
        try FileManager.default.createDirectory(at: filmDir, withIntermediateDirectories: true)
        let blendURL = filmDir.appendingPathComponent("HeroProduct.blend")
        try Data("BLENDER-DUMMY".utf8).write(to: blendURL)

        let detected = DetectedFilmInfo(
            blendFile: blendURL.path,
            fps: 24,
            fpsBase: 1.001,
            resolutionWidth: 1920,
            resolutionHeight: 1080,
            strategy: "camera_markers",
            blenderVersion: "5.2.2 LTS",
            shots: [
                DetectedShot(name: "sh010", scene: "Scene", camera: "Cam_sh010", frameStart: 1, frameEnd: 4),
                DetectedShot(name: "sh020", scene: "Scene", camera: "Cam_sh020", frameStart: 5, frameEnd: 8),
                DetectedShot(name: "sh030", scene: "Scene", camera: "Cam_sh030", frameStart: 9, frameEnd: 12),
            ]
        )

        let bridgeReg = BridgeRegistration(
            port: 9520,
            pid: ProcessInfo.processInfo.processIdentifier,
            blender: "5.2.2 LTS",
            filepath: blendURL.path,
            dirty: false
        )
        let mockBridge = M4MockBridge(registration: bridgeReg)
        await mockBridge.setExecHandler { code, label in
            if code.contains("Cam_sh010") {
                return BridgeExecResult(
                    ok: true,
                    stdout: "Moved Cam_sh010",
                    changedDatablocks: ["Camera \"Cam_sh010\"", "Material \"Aluminium\""]
                )
            }
            return BridgeExecResult(
                ok: true,
                stdout: "Ran \(label)",
                changedDatablocks: ["Light \"RimLight\""]
            )
        }

        let hub = HubService(
            paths: AppPaths(appSupportDir: tmpRoot.appendingPathComponent("AppSupport", isDirectory: true)),
            detector: M4StubDetector(info: detected),
            executor: M4FastRenderExecutor(),
            bridgeClient: mockBridge,
            renderScriptURLOverride: tmpRoot.appendingPathComponent("render_shot.py")
        )
        await hub.loadStateWithoutHTTP(startRenderProcessing: true)
        defer { Task { await hub.stop() } }

        let dispatcher = MCPToolDispatcher(
            transport: InProcessHubTransport(hub: hub),
            jobPollIntervalMilliseconds: 30
        )
        let server = MCPServer(dispatcher: dispatcher)

        // 1. shot_status
        let statusCall = try await callMCPTool(server: server, id: 10, name: "shot_status")
        #expect(statusCall.isError == nil)
        guard case .text(let statusText) = statusCall.content.first else {
            Issue.record("Expected JSON text from shot_status")
            return
        }
        let statusResp = try ShotReviewJSON.makeDecoder().decode(HubStatusResponse.self, from: Data(statusText.utf8))
        #expect(statusResp.ok == true)
        #expect(statusResp.bridges.count == 1)
        #expect(statusResp.bridges[0].blender == "5.2.2 LTS")

        // 2. shot_open -> detects 3 shots & queues previews for shots without previewRev
        let openCall = try await callMCPTool(
            server: server,
            id: 11,
            name: "shot_open",
            arguments: ["path": .string(blendURL.path)]
        )
        #expect(openCall.isError == nil)
        guard case .text(let openText) = openCall.content.first else {
            Issue.record("Expected JSON text from shot_open")
            return
        }
        let openJSON = try ShotReviewJSON.makeDecoder().decode(JSONValue.self, from: Data(openText.utf8))
        let filmIdStr = try #require(openJSON["filmId"]?.stringValue)
        let filmId = try #require(UUID(uuidString: filmIdStr))
        #expect(openJSON["shots"]?.arrayValue?.count == 3)
        #expect(openJSON["queuedPreviewJobs"]?.arrayValue?.count == 3)

        // Verify resolveFilm matches by UUID, exact path, filename, and stem.
        #expect(await hub.resolveFilm(filmIdStr)?.id == filmId)
        #expect(await hub.resolveFilm(blendURL.path)?.id == filmId)
        #expect(await hub.resolveFilm("HeroProduct.blend")?.id == filmId)
        #expect(await hub.resolveFilm("heroproduct")?.id == filmId)

        // Wait briefly for initial fast mock preview jobs to finish so shots have previewRev.
        if let firstJobId = openJSON["queuedPreviewJobs"]?[2]?["id"]?.stringValue {
            _ = try await callMCPTool(
                server: server,
                id: 12,
                name: "shot_job",
                arguments: ["job": .string(firstJobId), "wait_seconds": .int(5)]
            )
        }

        // 3. Create & send a note with drawing shapes on sh020
        let filmAfterOpen = try #require(await hub.getFilm(id: filmId))
        let sh010 = try #require(filmAfterOpen.shots.first { $0.name == "sh010" })
        let sh020 = try #require(filmAfterOpen.shots.first { $0.name == "sh020" })

        let basePNG = AppPaths.shotFramePNGURL(
            forMainBlendPath: blendURL.path,
            shotId: sh020.id,
            kind: .preview,
            revision: sh020.previewRev ?? 1,
            blendFrame: 6
        )
        try writeTestPNG(width: 1920, height: 1080, rgb: (24, 28, 36), to: basePNG)

        let createdNote = try await hub.createNote(
            filmId: filmId,
            shotId: sh020.id,
            blendFrame: 6,
            filmFrame: 5,
            text: "Rim light is too flat on the logo",
            drawing: [
                DrawingShape(
                    kind: .arrow,
                    points: [NormalizedPoint(x: 0.25, y: 0.35), NormalizedPoint(x: 0.55, y: 0.45)],
                    color: .accent
                )
            ]
        )
        _ = try await hub.sendNotes(filmId: filmId)

        // 4. shot_wait returns delivered note JSON + inline MCP image content (<= 1568px, <= 1.5 MB)
        let waitCall = try await callMCPTool(
            server: server,
            id: 13,
            name: "shot_wait",
            arguments: ["film": .string("HeroProduct"), "seconds": .int(3)]
        )
        #expect(waitCall.isError == nil)
        #expect(waitCall.content.count == 2)
        guard case .text(let waitText) = waitCall.content[0],
              case .image(let imgBase64, let imgMime) = waitCall.content[1]
        else {
            Issue.record("Expected text + image content from shot_wait")
            return
        }
        let waitResp = try ShotReviewJSON.makeDecoder().decode(WaitResponse.self, from: Data(waitText.utf8))
        #expect(waitResp.hasEvents == true)
        #expect(waitResp.notes.count == 1)
        #expect(waitResp.notes[0].id == createdNote.id)
        #expect(waitResp.notes[0].status == .working)

        #expect(imgMime == "image/png" || imgMime == "image/jpeg")
        let imgData = try #require(Data(base64Encoded: imgBase64))
        #expect(imgData.count <= 1_500_000)
        let decodedImg = try decodeCGImage(from: imgData)
        #expect(max(decodedImg.width, decodedImg.height) <= 1568)

        // 5. shot_wait when inbox is empty returns timeout message
        let emptyWait = try await callMCPTool(
            server: server,
            id: 14,
            name: "shot_wait",
            arguments: ["film": .string(filmIdStr), "seconds": .int(1)]
        )
        guard case .text(let emptyWaitText) = emptyWait.content.first else {
            Issue.record("Expected JSON text on wait timeout")
            return
        }
        let emptyWaitResp = try ShotReviewJSON.makeDecoder().decode(WaitResponse.self, from: Data(emptyWaitText.utf8))
        #expect(emptyWaitResp.hasEvents == false)
        #expect(emptyWaitResp.message == "Nothing from Duvan yet; call shot_wait again.")

        // 6. shot_notes also includes inline image
        let notesCall = try await callMCPTool(
            server: server,
            id: 15,
            name: "shot_notes",
            arguments: ["film": .string(blendURL.path)]
        )
        #expect(notesCall.content.count == 2)

        // 7. blender_scene
        let sceneCall = try await callMCPTool(
            server: server,
            id: 16,
            name: "blender_scene",
            arguments: ["film": .string("HeroProduct"), "detail": .string("summary")]
        )
        #expect(sceneCall.isError == nil)
        guard case .text(let sceneText) = sceneCall.content.first else {
            Issue.record("Expected JSON text from blender_scene")
            return
        }
        let sceneJSON = try ShotReviewJSON.makeDecoder().decode(JSONValue.self, from: Data(sceneText.utf8))
        #expect(sceneJSON["detail"]?.stringValue == "summary")

        // 8. blender_exec changing sh010 camera + shared Material -> marks sh010 dirty & appends datablocks to note
        let execCall = try await callMCPTool(
            server: server,
            id: 17,
            name: "blender_exec",
            arguments: [
                "code": .string("D.objects['Cam_sh010'].location.x += 0.1"),
                "label": .string("Nudge Cam_sh010 drift"),
                "note": .string(createdNote.id.uuidString),
            ]
        )
        #expect(execCall.isError == nil)
        guard case .text(let execText) = execCall.content.first else {
            Issue.record("Expected JSON text from blender_exec")
            return
        }
        let execRes = try ShotReviewJSON.makeDecoder().decode(BridgeExecResult.self, from: Data(execText.utf8))
        #expect(execRes.ok == true)
        #expect(execRes.shotsMarkedDirty == ["sh010"])
        #expect(execRes.sharedDatablocksChanged == ["Material \"Aluminium\""])

        let updatedFilmAfterExec = try #require(await hub.getFilm(id: filmId))
        let updatedSh010 = try #require(updatedFilmAfterExec.shots.first { $0.id == sh010.id })
        #expect(updatedSh010.dirtyPreview == true)
        #expect(updatedSh010.dirtyFinal == true)
        #expect(updatedSh010.dirtyReason == "Nudge Cam_sh010 drift (Camera \"Cam_sh010\" changed)")

        let notesAfterExec = await hub.getNotes(filmId: filmId)
        let noteAfterExec = try #require(notesAfterExec.first { $0.id == createdNote.id })
        #expect(noteAfterExec.changedDatablocks?.contains("Camera \"Cam_sh010\"") == true)
        #expect(noteAfterExec.changedDatablocks?.contains("Material \"Aluminium\"") == true)

        // 9. blender_exec refuses forbidden calls
        let refusedCall = try await callMCPTool(
            server: server,
            id: 18,
            name: "blender_exec",
            arguments: [
                "code": .string("bpy.ops.wm.open_mainfile(filepath='/tmp/other.blend')"),
                "label": .string("Bad open"),
            ]
        )
        guard case .text(let refusedText) = refusedCall.content.first else {
            Issue.record("Expected JSON text from refused blender_exec")
            return
        }
        let refusedRes = try ShotReviewJSON.makeDecoder().decode(BridgeExecResult.self, from: Data(refusedText.utf8))
        #expect(refusedRes.ok == false)
        #expect(refusedRes.error?.contains("open_mainfile") == true)

        // 10. blender_look returns JSON + downscaled inline MCP image content
        let lookCall = try await callMCPTool(
            server: server,
            id: 19,
            name: "blender_look",
            arguments: ["shot": .string("sh020")]
        )
        #expect(lookCall.isError == nil)
        #expect(lookCall.content.count == 2)
        guard case .text(let lookText) = lookCall.content[0],
              case .image(let lookB64, let lookMime) = lookCall.content[1]
        else {
            Issue.record("Expected text + image from blender_look")
            return
        }
        let lookRes = try ShotReviewJSON.makeDecoder().decode(BridgeLookResult.self, from: Data(lookText.utf8))
        #expect(lookRes.ok == true)
        #expect(lookRes.source == "bridge")
        #expect(lookRes.frame == 6) // midpoint of 5...8
        #expect(lookMime == "image/png" || lookMime == "image/jpeg")
        let lookBytes = try #require(Data(base64Encoded: lookB64))
        #expect(lookBytes.count <= 1_500_000)
        let lookImg = try decodeCGImage(from: lookBytes)
        #expect(max(lookImg.width, lookImg.height) <= 1568)

        // 11. shot_note_update marks note fixed and sh020 dirty
        let updateCall = try await callMCPTool(
            server: server,
            id: 20,
            name: "shot_note_update",
            arguments: [
                "note": .string(createdNote.id.uuidString),
                "status": .string("fixed"),
                "reply": .string("Raised rim light intensity and warmed key fill."),
                "shots_touched": .array([.string("sh020")]),
            ]
        )
        #expect(updateCall.isError == nil)
        guard case .text(let updateText) = updateCall.content.first else {
            Issue.record("Expected JSON text from shot_note_update")
            return
        }
        let updatedNote = try ShotReviewJSON.makeDecoder().decode(Note.self, from: Data(updateText.utf8))
        #expect(updatedNote.status == .fixed)
        #expect(updatedNote.replies.last?.from == .claude)

        let filmAfterFix = try #require(await hub.getFilm(id: filmId))
        let fixedSh020 = try #require(filmAfterFix.shots.first { $0.id == sh020.id })
        #expect(fixedSh020.dirtyPreview == true)
        #expect(fixedSh020.dirtyFinal == true)

        // 12. shot_ask creates clickable question card
        let askCall = try await callMCPTool(
            server: server,
            id: 21,
            name: "shot_ask",
            arguments: [
                "film": .string(filmIdStr),
                "question": .string("Which rim warmth do you prefer?"),
                "options": .array([
                    .object(["label": .string("Cooler 6500K")]),
                    .object(["label": .string("Warmer 4500K"), "image": .string(lookRes.path)]),
                ]),
                "multi": .bool(false),
            ]
        )
        #expect(askCall.isError == nil)
        guard case .text(let askText) = askCall.content.first else {
            Issue.record("Expected JSON text from shot_ask")
            return
        }
        let question = try ShotReviewJSON.makeDecoder().decode(ClaudeQuestion.self, from: Data(askText.utf8))
        #expect(question.options.count == 2)
        #expect(question.options[1].imagePath == lookRes.path)

        // 13. blender_save
        let saveCall = try await callMCPTool(server: server, id: 22, name: "blender_save")
        #expect(saveCall.isError == nil)
        #expect(await mockBridge.saveCallCount == 1)

        // 14. shot_preview & shot_job
        let previewCall = try await callMCPTool(
            server: server,
            id: 23,
            name: "shot_preview",
            arguments: [
                "film": .string(filmIdStr),
                "shots": .array([.string("sh020")]),
            ]
        )
        #expect(previewCall.isError == nil)
        guard case .text(let previewText) = previewCall.content.first else {
            Issue.record("Expected JSON text from shot_preview")
            return
        }
        let previewJSON = try ShotReviewJSON.makeDecoder().decode(JSONValue.self, from: Data(previewText.utf8))
        let previewJobId = try #require(previewJSON["jobIds"]?[0]?.stringValue)

        let jobCall = try await callMCPTool(
            server: server,
            id: 24,
            name: "shot_job",
            arguments: [
                "job": .string(previewJobId),
                "wait_seconds": .int(5),
            ]
        )
        #expect(jobCall.isError == nil)
        guard case .text(let jobText) = jobCall.content.first else {
            Issue.record("Expected JSON text from shot_job")
            return
        }
        let finishedJob = try ShotReviewJSON.makeDecoder().decode(RenderJob.self, from: Data(jobText.utf8))
        #expect(finishedJob.status == .completed)
        #expect(await mockBridge.snapshotCallCount >= 1)
    }

    @Test("BridgeClient prunes stale PIDs, prunes old snapshots, and Hub HTTP proxies bridge routes")
    func bridgeDiscoveryPruningAndHTTPProxy() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("shotreview-m4-bridge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let paths = AppPaths(appSupportDir: tmpRoot)
        try FileManager.default.createDirectory(at: paths.bridgesDir, withIntermediateDirectories: true)

        let alivePID = ProcessInfo.processInfo.processIdentifier
        let deadPID: Int32 = 999_999

        let aliveReg = BridgeRegistration(port: 9521, pid: alivePID, blender: "5.2.2", filepath: "/tmp/Alive.blend")
        let deadReg = BridgeRegistration(port: 9522, pid: deadPID, blender: "5.2.2", filepath: "/tmp/Dead.blend")
        let aliveURL = paths.bridgesDir.appendingPathComponent("\(alivePID).json")
        let deadURL = paths.bridgesDir.appendingPathComponent("\(deadPID).json")

        try AtomicStore.encodeAndWriteAtomic(aliveReg, to: aliveURL)
        try AtomicStore.encodeAndWriteAtomic(deadReg, to: deadURL)

        let bridgeClient = BridgeClient(paths: paths)
        let listed = await bridgeClient.listBridges()
        #expect(listed.count == 1)
        #expect(listed[0].pid == alivePID)
        #expect(FileManager.default.fileExists(atPath: aliveURL.path))
        #expect(!FileManager.default.fileExists(atPath: deadURL.path))

        // Matching by path & sole fallback
        let byPath = await bridgeClient.findBridge(forFilmPath: "/tmp/Alive.blend")
        #expect(byPath?.pid == alivePID)
        let sole = await bridgeClient.findBridge(forFilmPath: nil)
        #expect(sole?.pid == alivePID)

        // Snapshot retention keeps newest 3
        let snapDir = tmpRoot.appendingPathComponent("snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: snapDir, withIntermediateDirectories: true)
        for rev in 1...5 {
            try Data("rev\(rev)".utf8).write(to: snapDir.appendingPathComponent("\(rev).blend"))
        }
        SnapshotRetention.prune(in: snapDir, keepNewest: 3)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: snapDir.path).sorted()
        #expect(remaining == ["3.blend", "4.blend", "5.blend"])

        // Live HTTP Hub bridge proxy routes
        let mockBridge = M4MockBridge(registration: aliveReg)
        let hub = HubService(
            paths: paths,
            bridgeClient: mockBridge,
            portRange: 17820...17829
        )
        _ = try await hub.start()
        defer { Task { await hub.stop() } }

        let client = HubClient(paths: paths)
        let sceneResp = try await client.bridgeScene(detail: "full")
        #expect(sceneResp["detail"]?.stringValue == "full")

        let execResp = try await client.bridgeExec(BridgeExecRequest(code: "print('hi')", label: "Test"))
        #expect(execResp.ok == true)

        let saveResp = try await client.bridgeSave()
        #expect(saveResp.ok == true)
        #expect(await mockBridge.saveCallCount == 1)
    }
}
