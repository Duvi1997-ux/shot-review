import AVFoundation
import CoreMedia
import Foundation
import os
import ShotReviewCore
import Testing

// MARK: - Test Helpers

private struct M7StubDetector: ShotDetecting {
    let info: DetectedFilmInfo
    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo { info }
}

private final class M7CancelHandle: RenderRunningProcess, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: false)

    var isTerminated: Bool { lock.withLock { $0 } }

    func terminate() {
        lock.withLock { $0 = true }
    }
}

private struct M7ExecutedCall: Sendable {
    let shotName: String
    let outputDir: String
    let revision: Int
    let useFactoryStartup: Bool
    let framesRendered: [Int]
    let skippedExistingFrames: [Int]
    let sawZeroBytePlaceholderAtLaunch: Bool
}

private final class M7MockRenderExecutor: RenderExecutor, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [M7ExecutedCall]())
    private let pauseAfterFrameCountOnFirstRun: Int?
    private let createZeroBytePlaceholderFrameOnPause: Int?
    private let onPausedPointReached: (@Sendable (UUID) -> Void)?
    private let runCounter = OSAllocatedUnfairLock(initialState: 0)

    init(
        pauseAfterFrameCountOnFirstRun: Int? = nil,
        createZeroBytePlaceholderFrameOnPause: Int? = nil,
        onPausedPointReached: (@Sendable (UUID) -> Void)? = nil
    ) {
        self.pauseAfterFrameCountOnFirstRun = pauseAfterFrameCountOnFirstRun
        self.createZeroBytePlaceholderFrameOnPause = createZeroBytePlaceholderFrameOnPause
        self.onPausedPointReached = onPausedPointReached
    }

    var calls: [M7ExecutedCall] {
        lock.withLock { $0 }
    }

    func execute(
        request: RenderExecutionRequest,
        onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
        onOutputLine: @escaping @Sendable (String) -> Void
    ) async throws {
        let runIndex = runCounter.withLock { count -> Int in
            count += 1
            return count
        }

        let handle = M7CancelHandle()
        onStarted(handle)

        let fm = FileManager.default
        let outDir = URL(fileURLWithPath: request.config.outputDir, isDirectory: true)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)

        // Check if any 0-byte placeholder PNG remained when executor launched.
        let sawZeroByte: Bool = {
            guard let items = try? fm.contentsOfDirectory(
                at: outDir,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else {
                return false
            }
            return items.contains { url in
                guard url.pathExtension.lowercased() == "png" else { return false }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return size == 0
            }
        }()

        let palette: [(UInt8, UInt8, UInt8)] = [
            (225, 65, 35),
            (45, 200, 85),
            (55, 110, 235),
            (235, 195, 45),
        ]

        var framesRendered: [Int] = []
        var skippedExisting: [Int] = []

        defer {
            let record = M7ExecutedCall(
                shotName: request.shot.name,
                outputDir: request.config.outputDir,
                revision: request.job.revision,
                useFactoryStartup: request.useFactoryStartup,
                framesRendered: framesRendered,
                skippedExistingFrames: skippedExisting,
                sawZeroBytePlaceholderAtLaunch: sawZeroByte
            )
            lock.withLock { $0.append(record) }
        }

        for frameNum in request.config.frameStart...request.config.frameEnd {
            if handle.isTerminated {
                throw RenderQueueError.blenderExited(code: 15, detail: "Paused/Cancelled")
            }

            let pngURL = outDir.appendingPathComponent(String(format: "%04d.png", frameNum))

            // Mimic Blender `render.use_overwrite = False` in final mode: skip existing files.
            if request.job.kind == .final && fm.fileExists(atPath: pngURL.path) {
                skippedExisting.append(frameNum)
                continue
            }

            onOutputLine("Fra:\(frameNum) Mem:64.0M | Scene | Sample 16/16")
            try VideoEncoder.renderSyntheticPNGFrame(
                frameNumber: frameNum,
                width: 160,
                height: 90,
                rgb: palette[(frameNum + request.job.revision) % palette.count],
                outputURL: pngURL
            )
            framesRendered.append(frameNum)
            onOutputLine("Saved: '\(pngURL.path)'")
            try? await Task.sleep(for: .milliseconds(5))

            if runIndex == 1,
               let pauseAfter = pauseAfterFrameCountOnFirstRun,
               framesRendered.count == pauseAfter {
                if let placeholderFrame = createZeroBytePlaceholderFrameOnPause {
                    let placeholderURL = outDir.appendingPathComponent(String(format: "%04d.png", placeholderFrame))
                    fm.createFile(atPath: placeholderURL.path, contents: Data())
                }
                onPausedPointReached?(request.job.id)
                for _ in 0..<200 {
                    if handle.isTerminated {
                        throw RenderQueueError.blenderExited(code: 15, detail: "Paused on command")
                    }
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
        }
    }
}

private func inspectProRes422HQMovie(at url: URL) async throws -> (
    fourCC: FourCharCode,
    minFrameDuration: CMTime,
    assetDuration: CMTime,
    frameCount: Int
) {
    let asset = AVURLAsset(url: url)
    let tracks = try await asset.loadTracks(withMediaType: .video)
    let track = try #require(tracks.first)
    let formatDescriptions = try await track.load(.formatDescriptions)
    let desc = try #require(formatDescriptions.first)
    let fourCC = CMFormatDescriptionGetMediaSubType(desc)
    let minFrameDuration = try await track.load(.minFrameDuration)
    let assetDuration = try await asset.load(.duration)

    // Count actual frames via AVAssetReader
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(
        track: track,
        outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
    )
    reader.add(output)
    #expect(reader.startReading())
    var count = 0
    while output.copyNextSampleBuffer() != nil {
        count += 1
    }
    return (fourCC, minFrameDuration, assetDuration, count)
}

private func waitForJobTerminal(
    hub: HubService,
    jobId: UUID,
    timeoutSeconds: TimeInterval = 20
) async throws -> RenderJob {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
        if let job = await hub.getJob(id: jobId),
           job.status == .completed || job.status == .failed || job.status == .cancelled || job.status == .paused {
            return job
        }
        try await Task.sleep(for: .milliseconds(20))
    }
    let last = await hub.getJob(id: jobId)
    Issue.record("Timed out waiting for job \(jobId); last status=\(last?.status.rawValue ?? "nil")")
    return try #require(last)
}

// MARK: - M7 Test Suite

@Suite("ShotReviewCore M7 Final Delivery Tests")
struct M7FinalDeliveryTests {
    @Test("sanitizedFilenameComponent and nextDeliveryURL increment _vNNN cleanly and never overwrite")
    func deliveryVersioningAndSanitization() throws {
        #expect(AppPaths.sanitizedFilenameComponent("Blowzer_Gift_Ad_all_shots") == "Blowzer_Gift_Ad_all_shots")
        #expect(AppPaths.sanitizedFilenameComponent("01_sleeve_front") == "01_sleeve_front")
        #expect(AppPaths.sanitizedFilenameComponent("Shot 01 / Front: Hero") == "Shot_01_Front_Hero")
        #expect(AppPaths.sanitizedFilenameComponent("sh-010") == "sh-010")
        #expect(AppPaths.sanitizedFilenameComponent("   ///  ") == "item")

        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("shotreview-m7-ver-\(UUID().uuidString)", isDirectory: true)
        let rendersDir = tempDir.appendingPathComponent("renders", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }

        // Directory doesn't exist yet -> _v001
        let v1 = AppPaths.nextDeliveryURL(in: rendersDir, prefix: "Blowzer_Gift_Ad_all_shots_01_sleeve_front")
        #expect(v1.lastPathComponent == "Blowzer_Gift_Ad_all_shots_01_sleeve_front_v001.mov")

        try fm.createDirectory(at: rendersDir, withIntermediateDirectories: true)
        try Data("v1".utf8).write(to: v1)

        // Unrelated prefix with high version must NOT affect this prefix
        let unrelated = rendersDir.appendingPathComponent("Blowzer_Gift_Ad_all_shots_01_sleeve_front_alt_v099.mov")
        try Data("other".utf8).write(to: unrelated)

        let v2 = AppPaths.nextDeliveryURL(in: rendersDir, prefix: "Blowzer_Gift_Ad_all_shots_01_sleeve_front")
        #expect(v2.lastPathComponent == "Blowzer_Gift_Ad_all_shots_01_sleeve_front_v002.mov")
        try Data("v2".utf8).write(to: v2)

        let v3 = AppPaths.nextDeliveryURL(in: rendersDir, prefix: "Blowzer_Gift_Ad_all_shots_01_sleeve_front")
        #expect(v3.lastPathComponent == "Blowzer_Gift_Ad_all_shots_01_sleeve_front_v003.mov")

        // Gap handling & >= 1000 padding
        let v999 = rendersDir.appendingPathComponent("Blowzer_Gift_Ad_all_shots_film_v999.mov")
        try Data("v999".utf8).write(to: v999)
        let v1000 = AppPaths.nextDeliveryURL(in: rendersDir, prefix: "Blowzer_Gift_Ad_all_shots_film")
        #expect(v1000.lastPathComponent == "Blowzer_Gift_Ad_all_shots_film_v1000.mov")
    }

    @Test("End-to-end 2-shot ProRes 422 HQ delivery, automatic film assembly, and non-overwriting _v002 re-render")
    func endToEndTwoShotProResDeliveryAndVersioning() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("shotreview-m7-e2e-\(UUID().uuidString)", isDirectory: true)
        let dataDir = tempRoot.appendingPathComponent("AppSupport", isDirectory: true)
        let filmDir = tempRoot.appendingPathComponent("Film", isDirectory: true)
        try fm.createDirectory(at: filmDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let blendURL = filmDir.appendingPathComponent("Blowzer_Gift_Ad_all_shots.blend")
        try Data("BLENDER".utf8).write(to: blendURL)

        let detected = DetectedFilmInfo(
            blendFile: blendURL.path,
            fps: 24,
            fpsBase: 1.001,
            resolutionWidth: 160,
            resolutionHeight: 90,
            strategy: "camera_markers",
            blenderVersion: "5.2.2 LTS",
            shots: [
                DetectedShot(name: "sh010", scene: "Scene", camera: "Cam1", frameStart: 1, frameEnd: 4),
                DetectedShot(name: "sh020", scene: "Scene", camera: "Cam2", frameStart: 5, frameEnd: 8),
            ]
        )

        let mockExecutor = M7MockRenderExecutor()
        let paths = AppPaths(appSupportDir: dataDir)
        let hub = HubService(
            paths: paths,
            detector: M7StubDetector(info: detected),
            executor: mockExecutor,
            portRange: 0...0
        )
        let discovery = try await hub.start()
        defer { Task { await hub.stop() } }

        let film = try await hub.openFilm(at: blendURL.path, focusUI: false)
        let rendersDir = AppPaths.rendersDir(for: film)

        // 1. Final render ONLY sh010 first -> sh010_v001.mov created, NO film_v001.mov yet.
        let jobs1 = try await hub.queueFinals(filmId: film.id, shotIdentifiers: ["sh010"])
        #expect(jobs1.count == 1)
        let completedSh010V1 = try await waitForJobTerminal(hub: hub, jobId: jobs1[0].id)
        #expect(completedSh010V1.status == .completed)

        let sh010V1Path = try #require(completedSh010V1.finalExportPath)
        let sh010V1URL = URL(fileURLWithPath: sh010V1Path)
        #expect(sh010V1URL.lastPathComponent == "Blowzer_Gift_Ad_all_shots_sh010_v001.mov")
        #expect(sh010V1URL.deletingLastPathComponent().standardizedFileURL == rendersDir.standardizedFileURL)
        #expect(fm.fileExists(atPath: sh010V1Path))

        let sh010V1Info = try await inspectProRes422HQMovie(at: sh010V1URL)
        #expect(sh010V1Info.fourCC == kCMVideoCodecType_AppleProRes422HQ)
        #expect(sh010V1Info.minFrameDuration == CMTime(value: 1001, timescale: 24_000))
        #expect(sh010V1Info.frameCount == 4)
        #expect(abs(sh010V1Info.assetDuration.seconds - CMTime(value: 4 * 1001, timescale: 24_000).seconds) < 0.001)

        // Verify film hasn't assembled yet because sh020 has no final.
        let filmAfterSh010 = try #require(await hub.getFilm(id: film.id))
        let sh010State = try #require(filmAfterSh010.shots.first(where: { $0.name == "sh010" }))
        #expect(sh010State.finalRev == 1)
        #expect(sh010State.dirtyFinal == false)
        #expect(filmAfterSh010.lastFinalFilmExportPath == nil)
        #expect(!fm.fileExists(atPath: rendersDir.appendingPathComponent("Blowzer_Gift_Ad_all_shots_film_v001.mov").path))

        // 2. Final render sh020 -> sh020_v001.mov created AND film_v001.mov auto-assembled (8 frames)!
        let jobs2 = try await hub.queueFinals(filmId: film.id, shotIdentifiers: ["sh020"])
        #expect(jobs2.count == 1)
        let completedSh020V1 = try await waitForJobTerminal(hub: hub, jobId: jobs2[0].id)
        #expect(completedSh020V1.status == .completed)

        let sh020V1Path = try #require(completedSh020V1.finalExportPath)
        let sh020V1URL = URL(fileURLWithPath: sh020V1Path)
        #expect(sh020V1URL.lastPathComponent == "Blowzer_Gift_Ad_all_shots_sh020_v001.mov")
        #expect(fm.fileExists(atPath: sh020V1Path))

        let filmAfterSh020 = try #require(await hub.getFilm(id: film.id))
        let filmV1Path = try #require(filmAfterSh020.lastFinalFilmExportPath)
        let filmV1URL = URL(fileURLWithPath: filmV1Path)
        #expect(filmV1URL.lastPathComponent == "Blowzer_Gift_Ad_all_shots_film_v001.mov")
        #expect(fm.fileExists(atPath: filmV1Path))

        let filmV1Info = try await inspectProRes422HQMovie(at: filmV1URL)
        #expect(filmV1Info.fourCC == kCMVideoCodecType_AppleProRes422HQ)
        #expect(filmV1Info.minFrameDuration == CMTime(value: 1001, timescale: 24_000))
        #expect(filmV1Info.frameCount == 8)
        #expect(abs(filmV1Info.assetDuration.seconds - CMTime(value: 8 * 1001, timescale: 24_000).seconds) < 0.001)

        let sh010V1BytesBefore = try Data(contentsOf: sh010V1URL)
        let filmV1BytesBefore = try Data(contentsOf: filmV1URL)

        // 3. Mark ONLY sh010 dirty and re-render finals (all: false) -> renders only sh010,
        // creates sh010_v002.mov AND film_v002.mov while _v001 files stay intact!
        _ = try await hub.patchShot(
            filmId: film.id,
            shotId: sh010State.id,
            patch: PatchShotRequest(dirtyFinal: true, dirtyReason: "Tweaked rim light")
        )
        let jobs3 = try await hub.queueFinals(filmId: film.id, all: false)
        #expect(jobs3.count == 1)
        #expect(jobs3[0].shotName == "sh010")
        let completedSh010V2 = try await waitForJobTerminal(hub: hub, jobId: jobs3[0].id)
        #expect(completedSh010V2.status == .completed)

        let sh010V2Path = try #require(completedSh010V2.finalExportPath)
        let sh010V2URL = URL(fileURLWithPath: sh010V2Path)
        #expect(sh010V2URL.lastPathComponent == "Blowzer_Gift_Ad_all_shots_sh010_v002.mov")
        #expect(fm.fileExists(atPath: sh010V2Path))

        let filmAfterV2 = try #require(await hub.getFilm(id: film.id))
        let filmV2Path = try #require(filmAfterV2.lastFinalFilmExportPath)
        let filmV2URL = URL(fileURLWithPath: filmV2Path)
        #expect(filmV2URL.lastPathComponent == "Blowzer_Gift_Ad_all_shots_film_v002.mov")
        #expect(fm.fileExists(atPath: filmV2Path))

        let filmV2Info = try await inspectProRes422HQMovie(at: filmV2URL)
        #expect(filmV2Info.fourCC == kCMVideoCodecType_AppleProRes422HQ)
        #expect(filmV2Info.minFrameDuration == CMTime(value: 1001, timescale: 24_000))
        #expect(filmV2Info.frameCount == 8)

        // Confirm _v001 files were NEVER overwritten or modified
        #expect(try Data(contentsOf: sh010V1URL) == sh010V1BytesBefore)
        #expect(try Data(contentsOf: filmV1URL) == filmV1BytesBefore)

        // 4. Manual re-assembly REST endpoint POST /api/films/:id/assemble-final creates _v003.mov
        let assembleReq = HTTPRequest(
            method: "POST",
            path: "/api/films/\(film.id.uuidString)/assemble-final",
            rawTarget: "/api/films/\(film.id.uuidString)/assemble-final",
            queryItems: [:],
            headers: ["authorization": "Bearer \(discovery.token)"],
            body: Data()
        )
        let assembleResp = await hub.handleHTTPRequest(assembleReq)
        #expect(assembleResp.statusCode == 200)
        let assembled = try ShotReviewJSON.makeDecoder().decode(AssembleFinalFilmResponse.self, from: assembleResp.body)
        #expect(URL(fileURLWithPath: assembled.outputPath).lastPathComponent == "Blowzer_Gift_Ad_all_shots_film_v003.mov")
        #expect(assembled.shotCount == 2)
        #expect(assembled.totalFrames == 8)
        #expect(fm.fileExists(atPath: assembled.outputPath))
    }

    @Test("Stop + Resume skips finished frames, deletes 0-byte placeholder, reports accurate progress, and delivers ProRes 422 HQ")
    func pauseAndResumeSkipsFinishedFramesAndCleansZeroBytePlaceholder() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("shotreview-m7-resume-\(UUID().uuidString)", isDirectory: true)
        let dataDir = tempRoot.appendingPathComponent("AppSupport", isDirectory: true)
        let filmDir = tempRoot.appendingPathComponent("Film", isDirectory: true)
        try fm.createDirectory(at: filmDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let blendURL = filmDir.appendingPathComponent("ResumeTest.blend")
        try Data("BLENDER".utf8).write(to: blendURL)

        let detected = DetectedFilmInfo(
            blendFile: blendURL.path,
            fps: 24,
            fpsBase: 1.001,
            resolutionWidth: 160,
            resolutionHeight: 90,
            strategy: "single_scene",
            blenderVersion: "5.2.2 LTS",
            shots: [
                DetectedShot(name: "sh010", scene: "Scene", camera: "Cam1", frameStart: 1, frameEnd: 4),
            ]
        )

        let pauseGate = OSAllocatedUnfairLock(initialState: false)
        let mockExecutor = M7MockRenderExecutor(
            pauseAfterFrameCountOnFirstRun: 2,
            createZeroBytePlaceholderFrameOnPause: 3,
            onPausedPointReached: { _ in
                pauseGate.withLock { $0 = true }
            }
        )

        let paths = AppPaths(appSupportDir: dataDir)
        let hub = HubService(
            paths: paths,
            detector: M7StubDetector(info: detected),
            executor: mockExecutor,
            portRange: 0...0
        )
        _ = try await hub.start()
        defer { Task { await hub.stop() } }

        let film = try await hub.openFilm(at: blendURL.path, focusUI: false)
        let shot = try #require(film.shots.first)

        // Track observed completedFrames snapshots during the resumed run
        let progressSnapshots = OSAllocatedUnfairLock(initialState: [Int]())
        let eventStream = await hub.events()
        let observerTask = Task {
            for await event in eventStream {
                if case .jobsChanged(let jobs, _) = event,
                   let j = jobs.first(where: { $0.shotId == shot.id && $0.kind == .final && $0.status == .running }) {
                    progressSnapshots.withLock { $0.append(j.completedFrames) }
                }
            }
        }
        defer { observerTask.cancel() }

        let queued = try await hub.queueFinals(filmId: film.id, shotIdentifiers: ["sh010"])
        let jobId = try #require(queued.first?.id)

        // Wait until mock executor has written frames 1-2 and 0-byte placeholder frame 3
        for _ in 0..<200 {
            if pauseGate.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(pauseGate.withLock { $0 })

        let paused = try await hub.pauseRunningFinal()
        #expect(paused.id == jobId)
        #expect(paused.status == .paused)

        // Wait briefly for executor termination cleanup to settle
        let settledPaused = try await waitForJobTerminal(hub: hub, jobId: jobId)
        #expect(settledPaused.status == .paused)
        let pausedRevision = settledPaused.revision

        let framesDir = AppPaths.shotFramesDir(
            forMainBlendPath: film.mainBlendPath,
            shotId: shot.id,
            kind: .final,
            revision: pausedRevision
        )
        let frame1URL = framesDir.appendingPathComponent("0001.png")
        let frame2URL = framesDir.appendingPathComponent("0002.png")
        let frame3URL = framesDir.appendingPathComponent("0003.png")

        #expect(fm.fileExists(atPath: frame1URL.path))
        #expect(fm.fileExists(atPath: frame2URL.path))
        #expect(fm.fileExists(atPath: frame3URL.path))
        let frame3SizeBefore = try Data(contentsOf: frame3URL).count
        #expect(frame3SizeBefore == 0)

        let frame1BytesBefore = try Data(contentsOf: frame1URL)
        let frame2BytesBefore = try Data(contentsOf: frame2URL)

        // Reset progress snapshot collector before resume so we assert resumed progress starts at 2
        progressSnapshots.withLock { $0.removeAll() }

        // Resume the paused job
        let resumed = try await hub.resumeJob(id: jobId)
        #expect(resumed.status == .queued)
        #expect(resumed.revision == pausedRevision)

        let completed = try await waitForJobTerminal(hub: hub, jobId: jobId)
        #expect(completed.status == .completed)
        #expect(completed.revision == pausedRevision)

        // Verify executor was called twice on the EXACT SAME directory:
        // Run 1 rendered [1, 2]; Run 2 saw NO 0-byte placeholder, skipped [1, 2], and rendered ONLY [3, 4]!
        let calls = mockExecutor.calls
        try #require(calls.count == 2)
        #expect(calls[0].outputDir == framesDir.path)
        #expect(calls[1].outputDir == framesDir.path)
        #expect(calls[0].revision == pausedRevision)
        #expect(calls[1].revision == pausedRevision)
        #expect(calls[0].framesRendered == [1, 2])
        #expect(calls[1].sawZeroBytePlaceholderAtLaunch == false)
        #expect(calls[1].skippedExistingFrames == [1, 2])
        #expect(calls[1].framesRendered == [3, 4])

        // Frames 1-2 untouched on disk, frame 3 now non-empty valid PNG
        #expect(try Data(contentsOf: frame1URL) == frame1BytesBefore)
        #expect(try Data(contentsOf: frame2URL) == frame2BytesBefore)
        let frame3SizeAfter = try Data(contentsOf: frame3URL).count
        #expect(frame3SizeAfter > 0)

        // Resumed progress started from 2 (never dropped to 0 or 1) and climbed to 3..4
        let resumedObserved = progressSnapshots.withLock { $0 }
        #expect(!resumedObserved.isEmpty)
        #expect(resumedObserved.allSatisfy { $0 >= 2 })
        #expect(resumedObserved.contains(2))

        // Valid 4-frame ProRes 422 HQ delivered to renders/
        let deliveredPath = try #require(completed.finalExportPath)
        let info = try await inspectProRes422HQMovie(at: URL(fileURLWithPath: deliveredPath))
        #expect(info.fourCC == kCMVideoCodecType_AppleProRes422HQ)
        #expect(info.minFrameDuration == CMTime(value: 1001, timescale: 24_000))
        #expect(info.frameCount == 4)
    }

    @Test("Per-film custom rendersFolder and renderWithUserAddons persist via REST and route final exports")
    func perFilmCustomRendersFolderAndSettingsPersistence() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("shotreview-m7-cfg-\(UUID().uuidString)", isDirectory: true)
        let dataDir = tempRoot.appendingPathComponent("AppSupport", isDirectory: true)
        let filmDir = tempRoot.appendingPathComponent("Film", isDirectory: true)
        let customDeliveryDir = tempRoot.appendingPathComponent("CustomDelivery", isDirectory: true)
        try fm.createDirectory(at: filmDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let blendURL = filmDir.appendingPathComponent("CustomOut.blend")
        try Data("BLENDER".utf8).write(to: blendURL)

        let detected = DetectedFilmInfo(
            blendFile: blendURL.path,
            fps: 24,
            fpsBase: 1.001,
            resolutionWidth: 160,
            resolutionHeight: 90,
            strategy: "single_scene",
            blenderVersion: "5.2.2 LTS",
            shots: [
                DetectedShot(name: "sh010", scene: "Scene", camera: "Cam1", frameStart: 1, frameEnd: 3),
            ]
        )

        let mockExecutor = M7MockRenderExecutor()
        let paths = AppPaths(appSupportDir: dataDir)
        let hub = HubService(
            paths: paths,
            detector: M7StubDetector(info: detected),
            executor: mockExecutor,
            portRange: 0...0
        )
        let discovery = try await hub.start()
        defer { Task { await hub.stop() } }

        let film = try await hub.openFilm(at: blendURL.path, focusUI: false)

        // Update per-film settings via PATCH /api/films/:id/settings
        let patch = PatchFilmSettingsRequest(
            rendersFolder: customDeliveryDir.path,
            previewSettings: PreviewSettings(engine: .cycles, percent: 75, samples: 32),
            renderWithUserAddons: true
        )
        let bodyData = try ShotReviewJSON.makeEncoder(prettyPrinted: false).encode(patch)
        let req = HTTPRequest(
            method: "PATCH",
            path: "/api/films/\(film.id.uuidString)/settings",
            rawTarget: "/api/films/\(film.id.uuidString)/settings",
            queryItems: [:],
            headers: ["authorization": "Bearer \(discovery.token)"],
            body: bodyData
        )
        let resp = await hub.handleHTTPRequest(req)
        #expect(resp.statusCode == 200)
        let updated = try ShotReviewJSON.makeDecoder().decode(Film.self, from: resp.body)
        #expect(updated.rendersFolder == customDeliveryDir.standardizedFileURL.path)
        #expect(updated.previewSettings == PreviewSettings(engine: .cycles, percent: 75, samples: 32))
        #expect(updated.renderWithUserAddons == true)

        // Reload film.json directly from disk to verify persistence
        let store = FilmStore(paths: paths)
        let reloaded = try #require(try store.loadFilm(mainBlendPath: blendURL.path))
        #expect(reloaded.rendersFolder == customDeliveryDir.standardizedFileURL.path)
        #expect(reloaded.renderWithUserAddons == true)
        #expect(reloaded.previewSettings.engine == .cycles)

        // Render final -> must route both shot and assembled film into customDeliveryDir
        // and pass useFactoryStartup == false because renderWithUserAddons == true!
        let jobs = try await hub.queueFinals(filmId: film.id)
        #expect(jobs.count == 1)
        let finished = try await waitForJobTerminal(hub: hub, jobId: jobs[0].id)
        #expect(finished.status == .completed)

        let shotExportURL = URL(fileURLWithPath: try #require(finished.finalExportPath))
        #expect(shotExportURL.deletingLastPathComponent().standardizedFileURL == customDeliveryDir.standardizedFileURL)
        #expect(shotExportURL.lastPathComponent == "CustomOut_sh010_v001.mov")
        #expect(fm.fileExists(atPath: shotExportURL.path))

        let reloadedAfterRender = try #require(try store.loadFilm(mainBlendPath: blendURL.path))
        let filmExportURL = URL(fileURLWithPath: try #require(reloadedAfterRender.lastFinalFilmExportPath))
        #expect(filmExportURL.deletingLastPathComponent().standardizedFileURL == customDeliveryDir.standardizedFileURL)
        #expect(filmExportURL.lastPathComponent == "CustomOut_film_v001.mov")
        #expect(fm.fileExists(atPath: filmExportURL.path))

        // Default `<film.folder>/renders` should NOT have been created
        let defaultRendersDir = filmDir.appendingPathComponent("renders", isDirectory: true)
        #expect(!fm.fileExists(atPath: defaultRendersDir.path))

        // Verify executor respected renderWithUserAddons == true (--factory-startup dropped)
        let call = try #require(mockExecutor.calls.first)
        #expect(call.useFactoryStartup == false)
    }

    @Test("Film decodes defensively when lastFinalFilmExportPath is absent in legacy film.json")
    func defensiveLegacyFilmDecoding() throws {
        let legacyJSON = """
        {
          "id": "11111111-2222-3333-4444-555555555555",
          "name": "LegacyFilm",
          "mainBlendPath": "/tmp/LegacyFilm.blend",
          "folder": "/tmp",
          "fps": 24,
          "fpsBase": 1.001,
          "resolution": { "width": 1920, "height": 1080 },
          "createdAt": "2026-11-20T00:00:00Z",
          "updatedAt": "2026-11-20T00:00:00Z"
        }
        """
        let decoded = try ShotReviewJSON.makeDecoder().decode(Film.self, from: Data(legacyJSON.utf8))
        #expect(decoded.name == "LegacyFilm")
        #expect(decoded.lastFinalFilmExportPath == nil)
        #expect(decoded.rendersFolder == nil)
        #expect(decoded.renderWithUserAddons == false)
    }
}
