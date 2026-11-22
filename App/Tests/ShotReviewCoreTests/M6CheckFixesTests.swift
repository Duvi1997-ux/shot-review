import CoreGraphics
import Foundation
import ImageIO
import os
import ShotReviewCore
import Testing
import UniformTypeIdentifiers

// MARK: - M6 Test Doubles

private final class M6CountingDetector: ShotDetecting, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: 0)
    private let info: DetectedFilmInfo

    init(info: DetectedFilmInfo) {
        self.info = info
    }

    var callCount: Int { lock.withLock { $0 } }

    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo {
        lock.withLock { $0 += 1 }
        return info
    }
}

private actor M6MockBridge: BridgeCommunicating {
    var registration: BridgeRegistration?
    var execHandler: (@Sendable (String, String) -> BridgeExecResult)?
    var liveShotsInfo: DetectedFilmInfo?
    var shouldFailShots: Bool = false

    private(set) var snapshotCallCount: Int = 0
    private(set) var snapshotPaths: [String] = []
    private(set) var shotsCallCount: Int = 0

    init(registration: BridgeRegistration?, liveShotsInfo: DetectedFilmInfo? = nil) {
        self.registration = registration
        self.liveShotsInfo = liveShotsInfo
    }

    func setExecHandler(_ handler: @escaping @Sendable (String, String) -> BridgeExecResult) {
        self.execHandler = handler
    }

    func setLiveShotsInfo(_ info: DetectedFilmInfo?, shouldFail: Bool = false) {
        self.liveShotsInfo = info
        self.shouldFailShots = shouldFail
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
        .object(["detail": .string(detail), "filepath": .string(bridge.filepath)])
    }

    func exec(bridge: BridgeRegistration, code: String, label: String) async throws -> BridgeExecResult {
        if let execHandler {
            return execHandler(code, label)
        }
        return BridgeExecResult(ok: true, stdout: "ok", changedDatablocks: [])
    }

    func snapshot(bridge: BridgeRegistration, path: String) async throws -> BridgeSnapshotResult {
        snapshotCallCount += 1
        snapshotPaths.append(path)
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("BLENDER-LIVE-SNAPSHOT-\(snapshotCallCount)".utf8).write(to: url)
        return BridgeSnapshotResult(ok: true, path: path)
    }

    func look(bridge: BridgeRegistration, camera: String?, frame: Int, width: Int, path: String) async throws -> BridgeLookResult {
        BridgeLookResult(ok: true, path: path, camera: camera, frame: frame, width: width, source: "bridge")
    }

    func save(bridge: BridgeRegistration) async throws -> BridgeSaveResult {
        BridgeSaveResult(ok: true, filepath: bridge.filepath, dirty: false)
    }

    func shots(bridge: BridgeRegistration) async throws -> DetectedFilmInfo {
        shotsCallCount += 1
        if shouldFailShots {
            throw BridgeClientError.httpError(statusCode: 500, message: "Simulated live shots failure")
        }
        if let liveShotsInfo {
            return liveShotsInfo
        }
        return DetectedFilmInfo(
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

private final class M6ColorByRevisionExecutor: RenderExecutor, @unchecked Sendable {
    struct State {
        var executedShots: [(shotName: String, revision: Int, blendPath: String)] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let colorForRevision: @Sendable (Int) -> (UInt8, UInt8, UInt8)

    init(colorForRevision: @escaping @Sendable (Int) -> (UInt8, UInt8, UInt8)) {
        self.colorForRevision = colorForRevision
    }

    var executedShots: [(shotName: String, revision: Int, blendPath: String)] {
        lock.withLock { $0.executedShots }
    }

    func execute(
        request: RenderExecutionRequest,
        onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
        onOutputLine: @escaping @Sendable (String) -> Void
    ) async throws {
        lock.withLock { state in
            state.executedShots.append((request.shot.name, request.job.revision, request.blendPath))
        }

        let outDir = URL(fileURLWithPath: request.config.outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let rgb = colorForRevision(request.job.revision)
        for frame in request.config.frameStart...request.config.frameEnd {
            let pngURL = outDir.appendingPathComponent(String(format: "%04d.png", frame))
            try writeSolidM6PNG(width: 160, height: 90, rgb: rgb, to: pngURL)
            onOutputLine("Fra:\(frame) Mem:24.0M | Scene | Sample 16/16")
            onOutputLine("Saved: '\(pngURL.path)'")
        }
    }
}

private func writeSolidM6PNG(width: Int, height: Int, rgb: (UInt8, UInt8, UInt8), to url: URL) throws {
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
        throw NoteImageCompositorError.encodingFailed("Failed writing M6 test PNG")
    }
    CGImageDestinationAddImage(dest, img, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw NoteImageCompositorError.encodingFailed("Failed finalizing M6 test PNG")
    }
}

private func sampleCenterRGB(ofPNGAt url: URL) throws -> (r: Int, g: Int, b: Int) {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(src, 0, nil)
    else {
        throw NoteImageCompositorError.unreadableImage(url)
    }

    let width = image.width
    let height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    guard let ctx = CGContext(
        data: &bytes,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo.rawValue
    ) else {
        throw NoteImageCompositorError.graphicsContextFailed
    }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let cx = width / 2
    let cy = height / 2
    let idx = (cy * width + cx) * 4
    return (Int(bytes[idx]), Int(bytes[idx + 1]), Int(bytes[idx + 2]))
}

private func waitForJobsCompleted(
    hub: HubService,
    jobIds: [UUID],
    timeoutSeconds: TimeInterval = 15
) async throws {
    let idSet = Set(jobIds)
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
        let allJobs = await hub.getJobs()
        let matching = allJobs.filter { idSet.contains($0.id) }
        if matching.count == idSet.count && matching.allSatisfy({ $0.status == .completed }) {
            return
        }
        if let failed = matching.first(where: { $0.status == .failed }) {
            Issue.record("Render job failed unexpectedly: \(failed.errorMessage ?? "unknown")")
            return
        }
        try await Task.sleep(for: .milliseconds(25))
    }
    Issue.record("Timed out waiting for jobs \(jobIds) to complete")
}

// MARK: - M6 Test Suite

@Suite("ShotReviewCore M6 Re-render Touched Shots + Check Fixes Tests")
struct M6CheckFixesTests {

    @Test("Full M6 loop: targeted snapshot re-render, shared datablocks, before/after comparison, approve wakeup, and reopen")
    func targetedSnapshotRerenderAndCheckFixesLoop() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("shotreview-m6-loop-\(UUID().uuidString)", isDirectory: true)
        let appSupport = tempRoot.appendingPathComponent("AppSupport", isDirectory: true)
        let filmDir = tempRoot.appendingPathComponent("FilmProject", isDirectory: true)
        try fm.createDirectory(at: filmDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let blendURL = filmDir.appendingPathComponent("ProductSpot.blend")
        try Data("BLENDER-M6".utf8).write(to: blendURL)

        let detected = DetectedFilmInfo(
            blendFile: blendURL.path,
            fps: 24,
            fpsBase: 1.001,
            resolutionWidth: 160,
            resolutionHeight: 90,
            strategy: "camera_markers",
            blenderVersion: "5.2.2",
            shots: [
                DetectedShot(name: "sh010", scene: "Scene", camera: "Cam_sh010", frameStart: 1, frameEnd: 4),
                DetectedShot(name: "sh020", scene: "Scene", camera: "Cam_sh020", frameStart: 58, frameEnd: 62),
                DetectedShot(name: "sh030", scene: "Scene", camera: "Cam_sh030", frameStart: 97, frameEnd: 100),
            ]
        )

        let bridgeReg = BridgeRegistration(
            port: 9520,
            pid: ProcessInfo.processInfo.processIdentifier,
            blender: "5.2.2",
            filepath: blendURL.path,
            dirty: true
        )
        let mockBridge = M6MockBridge(registration: bridgeReg)
        await mockBridge.setExecHandler { _, _ in
            BridgeExecResult(
                ok: true,
                stdout: "Adjusted Cam_sh020 and BrushedMetal",
                changedDatablocks: [
                    "Camera \"Cam_sh020\"",
                    "Material \"BrushedMetal\"",
                ]
            )
        }

        // Rev 1 -> distinct cool blue (30, 80, 210); Rev 2+ -> distinct warm amber (230, 140, 40)
        let colorA: (UInt8, UInt8, UInt8) = (30, 80, 210)
        let colorB: (UInt8, UInt8, UInt8) = (230, 140, 40)
        let executor = M6ColorByRevisionExecutor { rev in
            rev <= 1 ? colorA : colorB
        }

        let paths = AppPaths(appSupportDir: appSupport)
        let hub = HubService(
            paths: paths,
            detector: M6CountingDetector(info: detected),
            executor: executor,
            bridgeClient: mockBridge,
            renderScriptURLOverride: tempRoot.appendingPathComponent("render_shot.py"),
            portRange: 17850...17869
        )
        _ = try await hub.start()
        defer { Task { await hub.stop() } }

        // 1. Open 3-shot film and render rev 1 previews for all 3 shots.
        let film = try await hub.openFilm(at: blendURL.path, focusUI: false)
        #expect(film.shots.count == 3)
        #expect(film.revision == 1)

        let rev1Jobs = try await hub.queuePreviews(filmId: film.id)
        #expect(rev1Jobs.count == 3)
        #expect(rev1Jobs.allSatisfy { $0.revision == 1 })
        try await waitForJobsCompleted(hub: hub, jobIds: rev1Jobs.map(\.id))

        // Verify ONE snapshot was captured for the 3-shot rev 1 batch.
        #expect(await mockBridge.snapshotCallCount == 1)
        let rev1Snap = AppPaths.snapshotURL(forMainBlendPath: blendURL.path, revision: 1)
        #expect(fm.fileExists(atPath: rev1Snap.path))

        let filmAfterRev1 = try #require(await hub.getFilm(id: film.id))
        let sh010 = try #require(filmAfterRev1.shots.first { $0.name == "sh010" })
        let sh020 = try #require(filmAfterRev1.shots.first { $0.name == "sh020" })
        let sh030 = try #require(filmAfterRev1.shots.first { $0.name == "sh030" })
        #expect(sh010.previewRev == 1 && !sh010.dirtyPreview)
        #expect(sh020.previewRev == 1 && !sh020.dirtyPreview)
        #expect(sh030.previewRev == 1 && !sh030.dirtyPreview)

        // 2. Create & send a note on sh020 frame 60 (madeOnRev == 1).
        let note = try await hub.createNote(
            filmId: film.id,
            shotId: sh020.id,
            blendFrame: 60,
            filmFrame: 6,
            text: "Raise rim specular highlight on brushed metal edge",
            drawing: [
                DrawingShape(kind: .pin, points: [NormalizedPoint(x: 0.5, y: 0.5)], color: .accent)
            ]
        )
        #expect(note.madeOnRev == 1)
        let sendResp = try await hub.sendNotes(filmId: film.id)
        #expect(sendResp.sentNotes.count == 1)

        // Claude receives the sent note via waitForEvents (drains inbox and marks note `.working`).
        let deliveredToClaude = await hub.waitForEvents(filmId: film.id, seconds: 2)
        #expect(deliveredToClaude.hasEvents == true)
        #expect(deliveredToClaude.notes.first?.id == note.id)
        #expect(deliveredToClaude.notes.first?.status == .working)

        // 3. Run bridgeExec changing Cam_sh020 + shared Material "BrushedMetal".
        let execRes = try await hub.bridgeExec(
            code: "D.objects['Cam_sh020'].location.z += 0.05",
            label: "Raise rim specular",
            noteId: note.id,
            filmIdentifier: film.id.uuidString
        )
        #expect(execRes.ok == true)
        #expect(execRes.shotsMarkedDirty == ["sh020"])
        #expect(execRes.sharedDatablocksChanged == ["Material \"BrushedMetal\""])

        // Also verify Light and Image are recognized as shared datablocks.
        let sharedCheck = BridgeDatablockAnalyzer.sharedDatablocks(from: [
            "Camera \"Cam_sh020\"",
            "World \"Studio\"",
            "Light \"Key_Area\"",
            "Image \"HDRI_Studio.exr\"",
            "NodeTree \"Compositor\"",
        ])
        #expect(sharedCheck == [
            "World \"Studio\"",
            "Light \"Key_Area\"",
            "Image \"HDRI_Studio.exr\"",
            "NodeTree \"Compositor\"",
        ])

        let filmAfterExec = try #require(await hub.getFilm(id: film.id))
        let dirtySh020AfterExec = try #require(filmAfterExec.shots.first { $0.id == sh020.id })
        #expect(dirtySh020AfterExec.dirtyPreview == true)
        #expect(dirtySh020AfterExec.dirtyFinal == true)
        #expect(filmAfterExec.pendingSharedDatablocks == ["Material \"BrushedMetal\""])

        // 4. Mark note fixed with shotsTouched: [sh020].
        let fixedNote = try await hub.updateNote(
            filmId: film.id,
            noteId: note.id,
            request: UpdateNoteRequest(
                status: .fixed,
                reply: "Raised rim specular",
                shotsTouched: [sh020.name]
            )
        )
        #expect(fixedNote.status == .fixed)

        // 5. Before re-render, FixComparisonResolver must report `.needsPreview(shotName: "sh020")`.
        let filmBeforeRev2 = try #require(await hub.getFilm(id: film.id))
        let sh020BeforeRev2 = try #require(filmBeforeRev2.shots.first { $0.id == sh020.id })
        let stateBeforeRev2 = FixComparisonResolver.resolve(
            note: fixedNote,
            shot: sh020BeforeRev2,
            film: filmBeforeRev2,
            activeJobs: [],
            paths: paths
        )
        #expect(stateBeforeRev2.status == .needsPreview(shotName: "sh020"))
        #expect(stateBeforeRev2.beforeImageURL != nil)
        #expect(stateBeforeRev2.afterImageURL == nil)

        // While a preview job for sh020 is running, FixComparisonResolver must report `.rendering`.
        let simulatedRunningJob = RenderJob(
            filmId: film.id,
            shotId: sh020.id,
            shotName: "sh020",
            kind: .preview,
            revision: 2,
            status: .running,
            totalFrames: 5,
            completedFrames: 2
        )
        let stateWhileRendering = FixComparisonResolver.resolve(
            note: fixedNote,
            shot: sh020BeforeRev2,
            film: filmBeforeRev2,
            activeJobs: [simulatedRunningJob],
            paths: paths
        )
        #expect(stateWhileRendering.status == .rendering(progress: 0.4, shotName: "sh020"))

        // 6. Queue targeted previews (shots == nil -> ONLY dirty sh020!).
        let snapshotCallsBeforeRev2 = await mockBridge.snapshotCallCount
        let rev2Jobs = try await hub.queuePreviews(filmId: film.id)
        #expect(rev2Jobs.count == 1)
        #expect(rev2Jobs[0].shotId == sh020.id)
        #expect(rev2Jobs[0].revision == 2)
        try await waitForJobsCompleted(hub: hub, jobIds: rev2Jobs.map(\.id))

        // Assert bridge /snapshot called ONCE for rev 2, snapshot exists, and executor used snapshot path.
        #expect(await mockBridge.snapshotCallCount == snapshotCallsBeforeRev2 + 1)
        let rev2Snap = AppPaths.snapshotURL(forMainBlendPath: blendURL.path, revision: 2)
        #expect(fm.fileExists(atPath: rev2Snap.path))
        let rev2Execution = try #require(executor.executedShots.last)
        #expect(rev2Execution.shotName == "sh020")
        #expect(rev2Execution.revision == 2)
        #expect(rev2Execution.blendPath == rev2Snap.path)

        // Assert ONLY sh020 updated to rev 2; sh010 and sh030 untouched at rev 1; dirtyFinal still true on sh020.
        let filmAfterRev2 = try #require(await hub.getFilm(id: film.id))
        let finalSh010 = try #require(filmAfterRev2.shots.first { $0.id == sh010.id })
        let finalSh020 = try #require(filmAfterRev2.shots.first { $0.id == sh020.id })
        let finalSh030 = try #require(filmAfterRev2.shots.first { $0.id == sh030.id })
        #expect(finalSh010.previewRev == 1)
        #expect(finalSh030.previewRev == 1)
        #expect(finalSh020.previewRev == 2)
        #expect(finalSh020.dirtyPreview == false)
        #expect(finalSh020.dirtyFinal == true)

        // 7. FixComparisonResolver must now report `.ready` with distinct rev 1 vs rev 2 RGB pixels!
        let readyState = FixComparisonResolver.resolve(
            note: fixedNote,
            shot: finalSh020,
            film: filmAfterRev2,
            activeJobs: await hub.getJobs(),
            paths: paths
        )
        guard case .ready(let beforeURLOpt, let afterURL, let beforeRev, let afterRev) = readyState.status else {
            Issue.record("Expected .ready comparison status, got \(readyState.status)")
            return
        }
        let beforeURL = try #require(beforeURLOpt)
        #expect(beforeRev == 1)
        #expect(afterRev == 2)
        #expect(beforeURL.path.contains("/1/0060.png"))
        #expect(afterURL.path.contains("/2/0060.png"))

        let beforeRGB = try sampleCenterRGB(ofPNGAt: beforeURL)
        let afterRGB = try sampleCenterRGB(ofPNGAt: afterURL)
        #expect(beforeRGB.r == Int(colorA.0) && beforeRGB.g == Int(colorA.1) && beforeRGB.b == Int(colorA.2))
        #expect(afterRGB.r == Int(colorB.0) && afterRGB.g == Int(colorB.1) && afterRGB.b == Int(colorB.2))
        #expect(beforeRGB != afterRGB)

        // Verify fallback to `notes/<noteId>-clean.png` when rev 1 preview PNG is removed.
        try fm.removeItem(at: beforeURL)
        let fallbackState = FixComparisonResolver.resolve(
            note: fixedNote,
            shot: finalSh020,
            film: filmAfterRev2,
            activeJobs: [],
            paths: paths
        )
        let expectedCleanURL = AppPaths.noteCleanPNGURL(forMainBlendPath: blendURL.path, noteId: fixedNote.id)
        #expect(fallbackState.beforeImageURL == expectedCleanURL)
        #expect(fallbackState.isReady)

        // 8. Approve transitions to `.approved` and wakes a concurrent `waitForEvents` waiter!
        let waitStarted = Date()
        let waitTask = Task {
            await hub.waitForEvents(filmId: film.id, seconds: 10)
        }
        try await Task.sleep(for: .milliseconds(60))

        let approvedNote = try await hub.updateNote(
            filmId: film.id,
            noteId: fixedNote.id,
            request: UpdateNoteRequest(status: .approved)
        )
        #expect(approvedNote.status == .approved)

        let waitResp = await waitTask.value
        #expect(Date().timeIntervalSince(waitStarted) < 2.0)
        #expect(waitResp.hasEvents == true)
        #expect(waitResp.events.contains { $0.kind == .noteApproved && $0.noteIds.contains(fixedNote.id) })

        // 9. Reopen with Duvan's reply transitions to `.reopened` and is picked up by next `sendNotes`.
        let secondNote = try await hub.createNote(
            filmId: film.id,
            shotId: sh020.id,
            blendFrame: 60,
            filmFrame: 6,
            text: "Soften shadow edge"
        )
        _ = try await hub.sendNotes(filmId: film.id)
        _ = try await hub.updateNote(
            filmId: film.id,
            noteId: secondNote.id,
            request: UpdateNoteRequest(status: .fixed, reply: "Softened key radius")
        )
        let reopened = try await hub.updateNote(
            filmId: film.id,
            noteId: secondNote.id,
            request: UpdateNoteRequest(status: .reopened, reply: "Still slightly harsh on top bevel")
        )
        #expect(reopened.status == .reopened)
        #expect(reopened.replies.last?.from == .duvan)
        #expect(reopened.replies.last?.text == "Still slightly harsh on top bevel")

        let resend = try await hub.sendNotes(filmId: film.id)
        #expect(resend.sentNotes.count == 1)
        #expect(resend.sentNotes[0].id == secondNote.id)
        #expect(resend.sentNotes[0].status == .sent)
    }

    @Test("Shared datablocks REST routes (dismiss & preview-all) and defensive legacy film.json decoding")
    func sharedDatablocksRoutesAndLegacyDecoding() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("shotreview-m6-shared-\(UUID().uuidString)", isDirectory: true)
        let appSupport = tempRoot.appendingPathComponent("AppSupport", isDirectory: true)
        let filmDir = tempRoot.appendingPathComponent("FilmProject", isDirectory: true)
        try fm.createDirectory(at: filmDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let blendURL = filmDir.appendingPathComponent("SharedSpot.blend")
        try Data("BLENDER-SHARED".utf8).write(to: blendURL)

        let detected = DetectedFilmInfo(
            blendFile: blendURL.path,
            fps: 24,
            fpsBase: 1.001,
            resolutionWidth: 160,
            resolutionHeight: 90,
            strategy: "camera_markers",
            blenderVersion: "5.2.2",
            shots: [
                DetectedShot(name: "sh010", scene: "Scene", camera: "Cam1", frameStart: 1, frameEnd: 2),
                DetectedShot(name: "sh020", scene: "Scene", camera: "Cam2", frameStart: 3, frameEnd: 4),
            ]
        )

        let bridgeReg = BridgeRegistration(
            port: 9521,
            pid: ProcessInfo.processInfo.processIdentifier,
            blender: "5.2.2",
            filepath: blendURL.path
        )
        let mockBridge = M6MockBridge(registration: bridgeReg)
        await mockBridge.setExecHandler { _, _ in
            BridgeExecResult(ok: true, changedDatablocks: ["World \"StudioWorld\"", "Material \"Glass\""])
        }

        let executor = M6ColorByRevisionExecutor { _ in (120, 140, 160) }
        let paths = AppPaths(appSupportDir: appSupport)
        let hub = HubService(
            paths: paths,
            detector: M6CountingDetector(info: detected),
            executor: executor,
            bridgeClient: mockBridge,
            renderScriptURLOverride: tempRoot.appendingPathComponent("render_shot.py"),
            portRange: 17870...17889
        )
        _ = try await hub.start()
        defer { Task { await hub.stop() } }

        let client = HubClient(paths: paths)
        let film = try await client.openFilm(path: blendURL.path)

        // Render initial previews so shots are clean at rev 1.
        let initialJobs = try await client.queuePreviews(filmId: film.id)
        try await waitForJobsCompleted(hub: hub, jobIds: initialJobs.map(\.id))

        // Trigger bridge exec modifying World + Material -> pendingSharedDatablocks populated.
        _ = try await client.bridgeExec(
            BridgeExecRequest(code: "pass", label: "Adjust world", film: film.id.uuidString)
        )
        let afterExec = try await client.getFilm(id: film.id).film
        #expect(afterExec.pendingSharedDatablocks == ["World \"StudioWorld\"", "Material \"Glass\""])

        // 1. Dismiss endpoint clears pendingSharedDatablocks without marking shots dirty.
        let dismissed = try await client.dismissSharedDatablocks(filmId: film.id)
        #expect(dismissed.pendingSharedDatablocks.isEmpty)
        #expect(dismissed.shots.allSatisfy { !$0.dirtyPreview })

        // 2. Trigger again and call POST /api/films/:id/preview-all -> marks all shots dirty, clears banner, queues all!
        _ = try await client.bridgeExec(
            BridgeExecRequest(code: "pass", label: "Adjust world again", film: film.id.uuidString)
        )
        let snapsBeforeAll = await mockBridge.snapshotCallCount
        let rerenderJobs = try await client.previewAllShots(filmId: film.id)
        #expect(rerenderJobs.count == 2)
        #expect(rerenderJobs.allSatisfy { $0.revision == 2 })
        try await waitForJobsCompleted(hub: hub, jobIds: rerenderJobs.map(\.id))
        #expect(await mockBridge.snapshotCallCount == snapsBeforeAll + 1)

        let afterAll = try await client.getFilm(id: film.id).film
        #expect(afterAll.pendingSharedDatablocks.isEmpty)
        #expect(afterAll.shots.allSatisfy { $0.previewRev == 2 && !$0.dirtyPreview })

        // 3. Defensive decoding of legacy film.json without `pendingSharedDatablocks`.
        let legacyJSON = """
        {
          "id": "\(UUID().uuidString)",
          "name": "LegacyFilm",
          "mainBlendPath": "/tmp/LegacyFilm.blend",
          "extraBlendFiles": [],
          "folder": "/tmp",
          "fps": 24,
          "fpsBase": 1.001,
          "resolution": { "width": 1920, "height": 1080 },
          "previewSettings": { "engine": "eevee", "percent": 50, "samples": 16 },
          "renderWithUserAddons": false,
          "revision": 1,
          "shots": [],
          "createdAt": "2026-11-21T00:00:00Z",
          "updatedAt": "2026-11-21T00:00:00Z"
        }
        """
        let decodedLegacy = try ShotReviewJSON.makeDecoder().decode(Film.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.name == "LegacyFilm")
        #expect(decodedLegacy.pendingSharedDatablocks.isEmpty)
    }

    @Test("Live bridge /shots is preferred during openFilm and redetectShots with clean fallback to ShotDetector")
    func liveBridgeShotDetectionPreferenceAndFallback() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("shotreview-m6-liveshots-\(UUID().uuidString)", isDirectory: true)
        let appSupport = tempRoot.appendingPathComponent("AppSupport", isDirectory: true)
        let filmDir = tempRoot.appendingPathComponent("FilmProject", isDirectory: true)
        try fm.createDirectory(at: filmDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let blendURL = filmDir.appendingPathComponent("LiveFilm.blend")
        try Data("BLENDER-LIVE".utf8).write(to: blendURL)

        let diskInfo = DetectedFilmInfo(
            blendFile: blendURL.path,
            fps: 24,
            fpsBase: 1.001,
            resolutionWidth: 1920,
            resolutionHeight: 1080,
            strategy: "camera_markers",
            blenderVersion: "5.2.2",
            shots: [
                DetectedShot(name: "disk_sh010", scene: "Scene", camera: "Cam1", frameStart: 1, frameEnd: 24),
                DetectedShot(name: "disk_sh020", scene: "Scene", camera: "Cam2", frameStart: 25, frameEnd: 48),
            ]
        )

        let liveInfo = DetectedFilmInfo(
            blendFile: blendURL.path,
            fps: 24,
            fpsBase: 1.001,
            resolutionWidth: 1920,
            resolutionHeight: 1080,
            strategy: "camera_markers_live",
            blenderVersion: "5.2.2",
            shots: [
                DetectedShot(name: "live_sh010", scene: "Scene", camera: "Cam1", frameStart: 1, frameEnd: 24),
                DetectedShot(name: "live_sh020", scene: "Scene", camera: "Cam2", frameStart: 25, frameEnd: 48),
                DetectedShot(name: "live_sh030_unsaved", scene: "Scene", camera: "Cam3", frameStart: 49, frameEnd: 72),
            ]
        )

        let countingDetector = M6CountingDetector(info: diskInfo)
        let bridgeReg = BridgeRegistration(
            port: 9522,
            pid: ProcessInfo.processInfo.processIdentifier,
            blender: "5.2.2",
            filepath: blendURL.path,
            dirty: true
        )
        let mockBridge = M6MockBridge(registration: bridgeReg, liveShotsInfo: liveInfo)

        let hub = HubService(
            paths: AppPaths(appSupportDir: appSupport),
            detector: countingDetector,
            bridgeClient: mockBridge,
            portRange: 0...0
        )
        await hub.loadStateWithoutHTTP(startRenderProcessing: false)

        // 1. openFilm prefers connected bridge `/shots` (including unsaved marker) without invoking ShotDetector.
        let opened = try await hub.openFilm(at: blendURL.path, focusUI: false)
        #expect(opened.shots.map(\.name) == ["live_sh010", "live_sh020", "live_sh030_unsaved"])
        #expect(await mockBridge.shotsCallCount == 1)
        #expect(countingDetector.callCount == 0)

        // 2. redetectShots picks up another live unsaved shot directly from the bridge.
        let updatedLive = DetectedFilmInfo(
            blendFile: blendURL.path,
            fps: 24,
            fpsBase: 1.001,
            resolutionWidth: 1920,
            resolutionHeight: 1080,
            strategy: "camera_markers_live",
            blenderVersion: "5.2.2",
            shots: liveInfo.shots + [
                DetectedShot(name: "live_sh040_new", scene: "Scene", camera: "Cam4", frameStart: 73, frameEnd: 96)
            ]
        )
        await mockBridge.setLiveShotsInfo(updatedLive, shouldFail: false)
        let redetectedLive = try await hub.redetectShots(filmId: opened.id)
        #expect(redetectedLive.shots.map(\.name) == ["live_sh010", "live_sh020", "live_sh030_unsaved", "live_sh040_new"])
        #expect(await mockBridge.shotsCallCount == 2)
        #expect(countingDetector.callCount == 0)

        // 3. When bridge `/shots` fails, redetectShots falls back cleanly to ShotDetector (`Blender -b`).
        await mockBridge.setLiveShotsInfo(nil, shouldFail: true)
        let fallbackRedetected = try await hub.redetectShots(filmId: opened.id)
        #expect(fallbackRedetected.shots.map(\.name) == ["disk_sh010", "disk_sh020"])
        #expect(await mockBridge.shotsCallCount == 3)
        #expect(countingDetector.callCount == 1)
    }
}
