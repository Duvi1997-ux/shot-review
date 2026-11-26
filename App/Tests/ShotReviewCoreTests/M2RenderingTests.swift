import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import os
import ShotReviewCore
import Testing

// MARK: - Helpers

private func sampleCenterPixelRGB(of image: CGImage) -> (r: Int, g: Int, b: Int) {
    let width = image.width
    let height = image.height
    let cx = width / 2
    let cy = height / 2

    var pixel: [UInt8] = [0, 0, 0, 0]
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    guard let ctx = CGContext(
        data: &pixel,
        width: 1,
        height: 1,
        bitsPerComponent: 8,
        bytesPerRow: 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo.rawValue
    ) else {
        return (0, 0, 0)
    }

    ctx.draw(
        image,
        in: CGRect(x: -CGFloat(cx), y: -CGFloat(cy), width: CGFloat(width), height: CGFloat(height))
    )
    return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
}

private func isColorClose(_ actual: (r: Int, g: Int, b: Int), _ expected: (UInt8, UInt8, UInt8), tolerance: Int = 35) -> Bool {
    abs(actual.r - Int(expected.0)) <= tolerance &&
    abs(actual.g - Int(expected.1)) <= tolerance &&
    abs(actual.b - Int(expected.2)) <= tolerance
}

private struct StubDetector: ShotDetecting {
    let info: DetectedFilmInfo
    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo { info }
}

private final class CancellationFlag: RenderRunningProcess, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: false)
    private let onTerminate: (@Sendable () -> Void)?

    init(onTerminate: (@Sendable () -> Void)? = nil) {
        self.onTerminate = onTerminate
    }

    var isTerminated: Bool {
        lock.withLock { $0 }
    }

    func terminate() {
        let shouldFire = lock.withLock { flag -> Bool in
            if flag { return false }
            flag = true
            return true
        }
        if shouldFire {
            onTerminate?()
        }
    }
}

private final class MockRenderExecutor: RenderExecutor, @unchecked Sendable {
    struct State {
        var activeCount = 0
        var maxConcurrent = 0
        var executionOrder: [String] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let frameDelayMs: UInt64
    private let pauseOnFirstFinalShotName: String?
    private let onFinalRunning: (@Sendable (UUID) -> Void)?

    init(
        frameDelayMs: UInt64 = 5,
        pauseOnFirstFinalShotName: String? = nil,
        onFinalRunning: (@Sendable (UUID) -> Void)? = nil
    ) {
        self.frameDelayMs = frameDelayMs
        self.pauseOnFirstFinalShotName = pauseOnFirstFinalShotName
        self.onFinalRunning = onFinalRunning
    }

    var maxConcurrent: Int { lock.withLock { $0.maxConcurrent } }
    var executionOrder: [String] { lock.withLock { $0.executionOrder } }

    func execute(
        request: RenderExecutionRequest,
        onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
        onOutputLine: @escaping @Sendable (String) -> Void
    ) async throws {
        lock.withLock { state in
            state.activeCount += 1
            if state.activeCount > state.maxConcurrent {
                state.maxConcurrent = state.activeCount
            }
            state.executionOrder.append("\(request.job.kind.rawValue):\(request.shot.name)")
        }
        defer {
            lock.withLock { state in
                state.activeCount -= 1
            }
        }

        let cancelFlag = CancellationFlag()
        onStarted(cancelFlag)

        let outDir = URL(fileURLWithPath: request.config.outputDir, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let palette: [(UInt8, UInt8, UInt8)] = [
            (220, 40, 40),
            (40, 200, 70),
            (50, 100, 230),
            (230, 190, 40),
        ]

        let total = request.config.frameEnd - request.config.frameStart + 1
        for offset in 0..<total {
            if cancelFlag.isTerminated {
                throw RenderQueueError.blenderExited(code: 15, detail: "Terminated by pause/cancel")
            }

            let frameNum = request.config.frameStart + offset
            let pngURL = outDir.appendingPathComponent(String(format: "%04d.png", frameNum))

            // In final mode, skip existing completed frames to mimic Blender's use_overwrite=False.
            if request.job.kind == .final && FileManager.default.fileExists(atPath: pngURL.path) {
                continue
            }

            onOutputLine("Fra:\(frameNum) Mem:42.0M | Scene | Sample 8/16")
            try VideoEncoder.renderSyntheticPNGFrame(
                frameNumber: frameNum,
                width: 160,
                height: 90,
                rgb: palette[offset % palette.count],
                outputURL: pngURL
            )
            onOutputLine("Saved: '\(pngURL.path)'")

            if request.job.kind == .final,
               let target = pauseOnFirstFinalShotName,
               request.shot.name == target,
               offset == 0 {
                onFinalRunning?(request.job.id)
                // Wait briefly for pause/preview queueing while still running.
                for _ in 0..<80 {
                    if cancelFlag.isTerminated {
                        throw RenderQueueError.blenderExited(code: 15, detail: "Paused final")
                    }
                    try? await Task.sleep(for: .milliseconds(15))
                }
            } else if frameDelayMs > 0 {
                try? await Task.sleep(for: .milliseconds(frameDelayMs))
            }
        }
    }
}

// MARK: - 1. BlenderProgressParser Tests

@Suite("BlenderProgressParser Tests")
struct BlenderProgressParserTests {
    @Test("Parses Fra, Saved, Sample lines and calculates ETA accurately")
    func parsesLinesAndComputesETA() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        var parser = BlenderProgressParser(totalFrames: 10, startedAt: t0)

        let u1 = parser.ingest(
            line: "Fra:12 Mem:45.2M (Peak 48.1M) | Time:00:01.20 | Scene | Sample 8/16",
            at: t0.addingTimeInterval(1.0)
        )
        #expect(u1.parsedFrame == 12)
        #expect(u1.sampleDone == 8)
        #expect(u1.sampleTotal == 16)
        #expect(u1.snapshot.currentFrame == 12)
        #expect(u1.snapshot.completedFrames == 0)
        #expect(u1.snapshot.etaSeconds == nil)

        // Frame 1 saved 2s after first frame started (t0 + 3.0)
        let u2 = parser.ingest(
            line: "Saved: '/tmp/previews/sh010/1/0012.png'",
            at: t0.addingTimeInterval(3.0)
        )
        #expect(u2.savedPath == "/tmp/previews/sh010/1/0012.png")
        #expect(u2.snapshot.completedFrames == 1)
        #expect(abs((u2.snapshot.averageSecondsPerFrame ?? 0) - 2.0) < 1e-6)
        #expect(abs((u2.snapshot.etaSeconds ?? 0) - 18.0) < 1e-6)

        // Duplicate Saved line must not double-count
        let dup = parser.ingest(
            line: "Saved: '/tmp/previews/sh010/1/0012.png'",
            at: t0.addingTimeInterval(3.1)
        )
        #expect(dup.snapshot.completedFrames == 1)

        // Frame 2 saved at t0 + 6.0 -> elapsed 5.0s across 2 frames -> 2.5s/frame, 8 remaining -> 20s ETA
        let u3 = parser.ingest(
            line: "Saved: '/tmp/previews/sh010/1/0013.png'",
            at: t0.addingTimeInterval(6.0)
        )
        #expect(u3.snapshot.completedFrames == 2)
        #expect(abs((u3.snapshot.averageSecondsPerFrame ?? 0) - 2.5) < 1e-6)
        #expect(abs((u3.snapshot.etaSeconds ?? 0) - 20.0) < 1e-6)

        #expect(BlenderProgressParser.formatETAProse(360) == "about 6 min")
        #expect(BlenderProgressParser.formatETAProse(45) == "about 45 s")
        #expect(BlenderProgressParser.formatETACompact(84) == "~1m 24s")
    }

    @Test("Accounts for initially completed frames when resuming a final render")
    func resumedInitialCompletedFrames() {
        let t0 = Date(timeIntervalSince1970: 2_000)
        var parser = BlenderProgressParser(totalFrames: 10, initiallyCompletedFrames: 6, startedAt: t0)
        #expect(parser.snapshot.completedFrames == 6)

        let update = parser.ingest(line: "Saved: '/tmp/finals/0007.png'", at: t0.addingTimeInterval(4.0))
        #expect(update.snapshot.completedFrames == 7)
        // 3 remaining * 4.0s/frame = 12s
        #expect(abs((update.snapshot.etaSeconds ?? 0) - 12.0) < 1e-6)
    }
}

// MARK: - 2. VideoEncoder & ShotTimelineMap Tests

@Suite("VideoEncoder and ShotTimelineMap Tests")
struct VideoEncoderTests {
    @Test("Encodes 6-frame H.264 mov at exact 24/1.001 and verifies frame-accurate RGB pixels")
    func encodeAndVerifyFrameAccuracy() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("shotreview-m2-enc-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let colors: [(UInt8, UInt8, UInt8)] = [
            (230, 30, 30),   // Frame 0: Red
            (30, 220, 40),   // Frame 1: Green
            (30, 60, 235),   // Frame 2: Blue
            (235, 220, 30),  // Frame 3: Yellow
            (30, 220, 225),  // Frame 4: Cyan
            (225, 35, 215),  // Frame 5: Magenta
        ]

        var pngURLs: [URL] = []
        for (idx, rgb) in colors.enumerated() {
            let pngURL = tempDir.appendingPathComponent(String(format: "%04d.png", idx + 1))
            try VideoEncoder.renderSyntheticPNGFrame(
                frameNumber: idx + 1,
                width: 320,
                height: 180,
                rgb: rgb,
                outputURL: pngURL
            )
            pngURLs.append(pngURL)
        }

        let movURL = tempDir.appendingPathComponent("shot.mov")
        let rate = RationalFrameRate.ntsc23976
        try await VideoEncoder.encodePNGSequence(
            pngURLs: pngURLs,
            outputURL: movURL,
            frameRate: rate,
            codec: .h264
        )

        #expect(fm.fileExists(atPath: movURL.path))

        let asset = AVURLAsset(url: movURL)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        #expect(tracks.count == 1)

        let videoTrack = try #require(tracks.first)
        let minFrameDuration = try await videoTrack.load(.minFrameDuration)
        #expect(minFrameDuration == CMTime(value: 1001, timescale: 24_000))

        let assetDuration = try await asset.load(.duration)
        let expectedDuration = CMTime(value: 6 * 1001, timescale: 24_000)
        #expect(abs(assetDuration.seconds - expectedDuration.seconds) < 0.001)

        // Frame-accurate extraction at frames 0, 2, 5 with zero tolerance
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.appliesPreferredTrackTransform = true

        for frameIndex in [0, 2, 5] {
            let targetTime = rate.time(forFrameIndex: frameIndex)
            let (cgImage, _) = try await generator.image(at: targetTime)
            let sampled = sampleCenterPixelRGB(of: cgImage)
            #expect(
                isColorClose(sampled, colors[frameIndex]),
                "Frame \(frameIndex) sampled RGB \(sampled) did not match expected \(colors[frameIndex])"
            )
        }
    }

    @Test("ShotTimelineMap maps 3 shots cleanly and builds stitched AVMutableComposition + ProRes export")
    func timelineMapAndStitchedComposition() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("shotreview-m2-comp-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let blendURL = tempDir.appendingPathComponent("TestFilm.blend")
        try Data("BLENDER".utf8).write(to: blendURL)

        let sh010 = Shot(name: "sh010", order: 0, blendFile: "TestFilm.blend", scene: "Scene", camera: "Cam1", frameStart: 1, frameEnd: 48, previewRev: 1, dirtyPreview: false)
        let sh020 = Shot(name: "sh020", order: 1, blendFile: "TestFilm.blend", scene: "Scene", camera: "Cam2", frameStart: 49, frameEnd: 96, previewRev: 1, dirtyPreview: false)
        let sh030 = Shot(name: "sh030", order: 2, blendFile: "TestFilm.blend", scene: "Scene", camera: "Cam3", frameStart: 97, frameEnd: 144, previewRev: 1, dirtyPreview: false)

        let map = ShotTimelineMap(shots: [sh010, sh020, sh030], frameRate: .ntsc23976)
        #expect(map.totalFrames == 144)
        #expect(map.entries.count == 3)

        // Exact round-tripping across shot boundaries
        let loc0 = try #require(map.location(forFilmFrame: 0))
        #expect(loc0.shotId == sh010.id && loc0.blendFrame == 1 && loc0.localFrameIndex == 0)

        let loc47 = try #require(map.location(forFilmFrame: 47))
        #expect(loc47.shotId == sh010.id && loc47.blendFrame == 48 && loc47.localFrameIndex == 47)

        let loc48 = try #require(map.location(forFilmFrame: 48))
        #expect(loc48.shotId == sh020.id && loc48.blendFrame == 49 && loc48.localFrameIndex == 0)

        let loc143 = try #require(map.location(forFilmFrame: 143))
        #expect(loc143.shotId == sh030.id && loc143.blendFrame == 144 && loc143.localFrameIndex == 47)

        #expect(map.filmFrame(forShotId: sh020.id, blendFrame: 60) == 59)
        #expect(map.filmFrame(forTime: map.time(forFilmFrame: 96)) == 96)
        #expect(map.nextShotStartFrame(after: 10) == 48)
        #expect(map.previousShotStartFrame(before: 96) == 48)

        // Build 3 short real shot.mov files (4 frames each) and stitch into composition + ProRes export
        let shortS1 = Shot(name: "sh010", order: 0, blendFile: "TestFilm.blend", scene: "Scene", camera: "Cam1", frameStart: 1, frameEnd: 4, previewRev: 1, dirtyPreview: false)
        let shortS2 = Shot(name: "sh020", order: 1, blendFile: "TestFilm.blend", scene: "Scene", camera: "Cam2", frameStart: 5, frameEnd: 8, previewRev: 1, dirtyPreview: false)
        let shortS3 = Shot(name: "sh030", order: 2, blendFile: "TestFilm.blend", scene: "Scene", camera: "Cam3", frameStart: 9, frameEnd: 12, previewRev: 1, dirtyPreview: false)

        let film = Film(
            name: "TestFilm",
            mainBlendPath: blendURL.path,
            folder: tempDir.path,
            fps: 24,
            fpsBase: 1.001,
            resolution: Resolution(width: 160, height: 90),
            shots: [shortS1, shortS2, shortS3]
        )

        let shotColors: [(Shot, (UInt8, UInt8, UInt8))] = [
            (shortS1, (220, 35, 35)),
            (shortS2, (35, 215, 50)),
            (shortS3, (35, 70, 230)),
        ]

        var shotMovs: [URL] = []
        for (shot, color) in shotColors {
            let dir = AppPaths.shotFramesDir(forMainBlendPath: film.mainBlendPath, shotId: shot.id, kind: .preview, revision: 1)
            var pngs: [URL] = []
            for f in shot.frameStart...shot.frameEnd {
                let u = dir.appendingPathComponent(String(format: "%04d.png", f))
                try VideoEncoder.renderSyntheticPNGFrame(frameNumber: f, width: 160, height: 90, rgb: color, outputURL: u)
                pngs.append(u)
            }
            let mov = AppPaths.shotMovieURL(forMainBlendPath: film.mainBlendPath, shotId: shot.id, kind: .preview, revision: 1)
            try await VideoEncoder.encodePNGSequence(pngURLs: pngs, outputURL: mov, frameRate: film.frameRate, codec: .h264)
            shotMovs.append(mov)
        }

        let (composition, builtMap) = try await VideoEncoder.buildComposition(for: film, mode: .preview)
        #expect(builtMap.totalFrames == 12)
        #expect(builtMap.hasAnyRenderedMovie)

        let compDuration = try await composition.load(.duration)
        let expectedCompDuration = CMTime(value: 12 * 1001, timescale: 24_000)
        #expect(abs(compDuration.seconds - expectedCompDuration.seconds) < 0.002)

        // Verify frame colors across all 3 stitched shots
        let compGen = AVAssetImageGenerator(asset: composition)
        compGen.requestedTimeToleranceBefore = .zero
        compGen.requestedTimeToleranceAfter = .zero

        let (imgS1, _) = try await compGen.image(at: builtMap.time(forFilmFrame: 1))
        let (imgS2, _) = try await compGen.image(at: builtMap.time(forFilmFrame: 5))
        let (imgS3, _) = try await compGen.image(at: builtMap.time(forFilmFrame: 9))
        #expect(isColorClose(sampleCenterPixelRGB(of: imgS1), (220, 35, 35)))
        #expect(isColorClose(sampleCenterPixelRGB(of: imgS2), (35, 215, 50)))
        #expect(isColorClose(sampleCenterPixelRGB(of: imgS3), (35, 70, 230)))

        // Verify ProRes 422 HQ stitched film export preserves exact rational 24/1.001
        let stitchedURL = tempDir.appendingPathComponent("TestFilm_film_v001.mov")
        try await VideoEncoder.exportStitchedFilm(
            shotMovies: shotMovs,
            outputURL: stitchedURL,
            frameRate: .ntsc23976,
            codec: .proRes422HQ
        )
        #expect(fm.fileExists(atPath: stitchedURL.path))
        let stitchedAsset = AVURLAsset(url: stitchedURL)
        let stitchedTrack = try #require(try await stitchedAsset.loadTracks(withMediaType: .video).first)
        let stitchedMinDur = try await stitchedTrack.load(.minFrameDuration)
        #expect(stitchedMinDur == CMTime(value: 1001, timescale: 24_000))
    }
}

// MARK: - 3. RenderQueue & Hub Integration Tests

@Suite("RenderQueue Tests")
struct RenderQueueTests {
    @Test("Builds exact Blender CLI commands for normal/background priority and factory-startup")
    func launchCommandBuilder() {
        let film = Film(name: "F", mainBlendPath: "/tmp/F.blend", folder: "/tmp")
        let shot = Shot(name: "sh010", order: 0, blendFile: "F.blend", scene: "Scene", camera: "Cam", frameStart: 1, frameEnd: 10)
        let job = RenderJob(filmId: film.id, shotId: shot.id, shotName: shot.name, kind: .preview, revision: 1, totalFrames: 10)
        let cfg = RenderExecutionConfig(mode: .preview, scene: "Scene", camera: "Cam", frameStart: 1, frameEnd: 10, outputDir: "/tmp/out", engine: .eevee, percent: 50, samples: 16)
        let scriptURL = URL(fileURLWithPath: "/tmp/render_shot.py")
        let configURL = URL(fileURLWithPath: "/tmp/cfg.json")

        let normalReq = RenderExecutionRequest(
            job: job, film: film, shot: shot, blendPath: "/tmp/F.blend",
            blenderPath: "/Applications/Blender.app/Contents/MacOS/Blender",
            scriptURL: scriptURL, useFactoryStartup: true, priority: .normal,
            config: cfg, logURL: URL(fileURLWithPath: "/tmp/job.log")
        )
        let normalCmd = BlenderRenderExecutor.buildLaunchCommand(request: normalReq, configURL: configURL)
        #expect(normalCmd.executablePath == "/Applications/Blender.app/Contents/MacOS/Blender")
        #expect(normalCmd.arguments.contains("--factory-startup"))

        let bgReq = RenderExecutionRequest(
            job: job, film: film, shot: shot, blendPath: "/tmp/F.blend",
            blenderPath: "/Applications/Blender.app/Contents/MacOS/Blender",
            scriptURL: scriptURL, useFactoryStartup: false, priority: .background,
            config: cfg, logURL: URL(fileURLWithPath: "/tmp/job.log")
        )
        let bgCmd = BlenderRenderExecutor.buildLaunchCommand(request: bgReq, configURL: configURL, taskpolicyPath: "/usr/sbin/taskpolicy")
        #expect(bgCmd.executablePath == "/usr/sbin/taskpolicy")
        #expect(bgCmd.arguments.prefix(2) == ["-b", "/Applications/Blender.app/Contents/MacOS/Blender"])
        #expect(!bgCmd.arguments.contains("--factory-startup"))
    }

    @Test("Enforces single concurrency, preview priority over queued finals, pause/resume, and film.json updates")
    func queuePriorityPauseResumeAndPersistence() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("shotreview-m2-queue-\(UUID().uuidString)", isDirectory: true)
        let dataDir = tempRoot.appendingPathComponent("AppSupport", isDirectory: true)
        let filmDir = tempRoot.appendingPathComponent("Film", isDirectory: true)
        try fm.createDirectory(at: filmDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let blendURL = filmDir.appendingPathComponent("TestFilm.blend")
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
                DetectedShot(name: "sh010", scene: "Scene", camera: "Cam1", frameStart: 1, frameEnd: 3),
                DetectedShot(name: "sh020", scene: "Scene", camera: "Cam2", frameStart: 4, frameEnd: 6),
                DetectedShot(name: "sh030", scene: "Scene", camera: "Cam3", frameStart: 7, frameEnd: 9),
            ]
        )

        let finalStartedGate = OSAllocatedUnfairLock(initialState: false)
        let mockExecutor = MockRenderExecutor(
            frameDelayMs: 5,
            pauseOnFirstFinalShotName: "sh030",
            onFinalRunning: { _ in
                finalStartedGate.withLock { $0 = true }
            }
        )

        let paths = AppPaths(appSupportDir: dataDir)
        let hub = HubService(
            paths: paths,
            detector: StubDetector(info: detected),
            executor: mockExecutor,
            portRange: 0...0
        )
        let discovery = try await hub.start()
        let film = try await hub.openFilm(at: blendURL.path, focusUI: false)

        // 1. Queue final renders for sh030 and sh020 -> sh030 starts running first.
        let finalJobs = try await hub.queueFinals(filmId: film.id, shotIdentifiers: ["sh030", "sh020"])
        #expect(finalJobs.count == 2)

        // Wait until sh030 final is actively running
        for _ in 0..<100 {
            if finalStartedGate.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(finalStartedGate.withLock { $0 })

        // 2. While sh030 final is running, queue preview for sh010.
        // Preview must NOT interrupt running sh030 final, and waitingOnFinalDescription must explain why.
        let previewJobs = try await hub.queuePreviews(filmId: film.id, shotIdentifiers: ["sh010"])
        #expect(previewJobs.count == 1)

        let waitingBanner = await hub.waitingOnFinalDescription()
        #expect(waitingBanner?.contains("sh030") == true)

        // 3. Pause running final -> sh030 becomes .paused (keeping its PNGs), sh010 preview jumps ahead of queued sh020 final!
        let pausedJob = try await hub.pauseRunningFinal()
        #expect(pausedJob.shotName == "sh030")
        #expect(pausedJob.status == .paused)

        // Wait until sh010 preview AND sh020 final complete (sh030 stays paused)
        let deadline1 = Date().addingTimeInterval(15)
        while Date() < deadline1 {
            let current = await hub.getJobs()
            let pDone = current.first(where: { $0.id == previewJobs[0].id })?.status == .completed
            let f2Done = current.first(where: { $0.shotName == "sh020" && $0.kind == .final })?.status == .completed
            if pDone && f2Done { break }
            try await Task.sleep(for: .milliseconds(25))
        }

        let midJobs = await hub.getJobs()
        let sh010Preview = try #require(midJobs.first(where: { $0.id == previewJobs[0].id }))
        let sh020Final = try #require(midJobs.first(where: { $0.shotName == "sh020" && $0.kind == .final }))
        let sh030Paused = try #require(midJobs.first(where: { $0.id == pausedJob.id }))
        #expect(sh010Preview.status == .completed)
        #expect(sh020Final.status == .completed)
        #expect(sh030Paused.status == .paused)

        // Verify execution order: sh030 final started first, then preview sh010 jumped ahead of queued final sh020!
        #expect(mockExecutor.executionOrder.prefix(3) == ["final:sh030", "preview:sh010", "final:sh020"])
        #expect(mockExecutor.maxConcurrent == 1)

        // Verify sh010 preview outputMovPath exists and film.json updated previewRev + dirtyPreview=false
        let movPath = try #require(sh010Preview.outputMovPath)
        #expect(fm.fileExists(atPath: movPath))
        let updatedFilm = try #require(await hub.getFilm(id: film.id))
        let updatedSh010 = try #require(updatedFilm.shots.first(where: { $0.name == "sh010" }))
        #expect(updatedSh010.previewRev != nil)
        #expect(updatedSh010.dirtyPreview == false)

        // 4. Resume paused sh030 final and verify it completes cleanly
        let resumed = try await hub.resumeJob(id: pausedJob.id)
        #expect(resumed.status == .queued)

        let deadline2 = Date().addingTimeInterval(15)
        while Date() < deadline2 {
            let job = await hub.getJob(id: pausedJob.id)
            if job?.status == .completed { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let finishedSh030 = try #require(await hub.getJob(id: pausedJob.id))
        #expect(finishedSh030.status == .completed)
        #expect(mockExecutor.maxConcurrent == 1)

        // 5. Verify HTTP endpoints for jobs work with bearer token
        let req = HTTPRequest(
            method: "GET",
            path: "/api/jobs",
            rawTarget: "/api/jobs",
            queryItems: [:],
            headers: ["authorization": "Bearer \(discovery.token)"],
            body: Data()
        )
        let resp = await hub.handleHTTPRequest(req)
        #expect(resp.statusCode == 200)
        let apiJobs = try ShotReviewJSON.makeDecoder().decode([RenderJob].self, from: resp.body)
        #expect(apiJobs.count == 3)

        await hub.stop()
    }

    @Test("Persisted running job resets to queued on relaunch recovery")
    func relaunchRecoversRunningJobToQueued() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("shotreview-m2-recover-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let paths = AppPaths(appSupportDir: tempDir)
        let store = FilmStore(paths: paths)

        let crashedJob = RenderJob(
            filmId: UUID(),
            shotId: UUID(),
            shotName: "sh020",
            kind: .final,
            revision: 2,
            status: .running,
            totalFrames: 48,
            completedFrames: 17,
            etaSeconds: 120,
            startedAt: Date()
        )
        try store.saveJobs([crashedJob])

        let queue = RenderQueue(paths: paths, executor: MockRenderExecutor())
        let recovered = await queue.loadPersistedJobs(startProcessing: false)
        #expect(recovered.count == 1)
        #expect(recovered[0].id == crashedJob.id)
        #expect(recovered[0].status == .queued)
        #expect(recovered[0].completedFrames == 17)
        #expect(recovered[0].startedAt == nil)

        // Verify persisted jobs.json was updated to .queued too
        let onDisk = store.loadJobs()
        #expect(onDisk.first?.status == .queued)
    }
}
