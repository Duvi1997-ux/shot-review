import AVFoundation
import CoreGraphics
import Foundation
@testable import ShotReviewCore

/// The one folder this test run's video fixtures live in, inside `$TMPDIR`. It is deleted when the run
/// ends; a folder left by a run that crashed is deleted when the next run starts.
private let videoTestRunRoot: URL = {
    let fm = FileManager.default
    let prefix = "ShotReviewVideoTests-"
    let tmp = fm.temporaryDirectory
    for name in (try? fm.contentsOfDirectory(atPath: tmp.path)) ?? [] where name.hasPrefix(prefix) {
        // "ShotReviewVideoTests-<pid>-<uuid>": only a folder whose test process is gone is removed.
        guard let pid = name.dropFirst(prefix.count).split(separator: "-").first.flatMap({ Int32($0) }),
              pid != getpid(), kill(pid, 0) == -1, errno == ESRCH
        else { continue }
        try? fm.removeItem(at: tmp.appendingPathComponent(name))
    }
    let root = tmp.appendingPathComponent("\(prefix)\(getpid())-\(UUID().uuidString)", isDirectory: true)
    try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    atexit(removeVideoTestRunRoot)
    return root
}()

private func removeVideoTestRunRoot() {
    try? FileManager.default.removeItem(at: videoTestRunRoot)
}

/// Shared helpers that build tiny real movies for the video-review tests.
enum VideoTestFixtures {
    /// A fresh folder for one test, inside this run's folder (so nothing is left in `$TMPDIR` afterwards).
    static func testRoot(_ label: String) -> URL {
        videoTestRunRoot.appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
    }

    /// Colour movies built once per run and copied into each test's own folder.
    /// A build is shared as a task: tests run in parallel and the actor is re-entered while the first
    /// build is still encoding, so caching only the finished URL would let every test build its own copy.
    /// A build that failed is forgotten, so the next test tries again.
    actor MovieCache {
        static let shared = MovieCache()
        private var builds: [String: Task<URL, any Error>] = [:]

        func movie(frames: Int, fps: Int = 24, fpsBase: Double = 1.001) async throws -> URL {
            let key = "\(frames)_\(fps)_\(fpsBase)"
            if let build = builds[key] { return try await build.value }
            let dir = videoTestRunRoot.appendingPathComponent("shared-movies", isDirectory: true)
            let task = Task { try await VideoTestFixtures.makeColorMovie(frames: frames, fps: fps, fpsBase: fpsBase, in: dir) }
            builds[key] = task
            do {
                return try await task.value
            } catch {
                if builds[key] == task { builds[key] = nil }
                throw error
            }
        }
    }

    /// Writes an H.264 `.mov` of `frames` solid-colour frames at the exact rate `fps / fpsBase`
    /// (e.g. 24 / 1.001 = 23.976). Frame n (1-based) has red = n * 20, green = blue = 0 (so up to 12 frames
    /// stay inside 0...255). The picture is 64 x 48 and the file is named after the rate inside `dir`.
    static func makeColorMovie(frames: Int, fps: Int, fpsBase: Double, in dir: URL) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let stem = "color_\(fps)_\(fpsBase)_\(frames)"
        let pngDir = dir.appendingPathComponent("\(stem)_png", isDirectory: true)
        var pngs: [URL] = []
        for n in 1...frames {
            let png = pngDir.appendingPathComponent(String(format: "frame_%04d.png", n))
            try VideoEncoder.renderSyntheticPNGFrame(
                frameNumber: n,
                width: 64,
                height: 48,
                rgb: (UInt8(min(255, n * 20)), 0, 0),
                outputURL: png
            )
            pngs.append(png)
        }
        let movie = dir.appendingPathComponent("\(stem).mov")
        try? fm.removeItem(at: movie)
        try await VideoEncoder.encodePNGSequence(
            pngURLs: pngs,
            outputURL: movie,
            frameRate: RationalFrameRate(fps: fps, fpsBase: fpsBase),
            codec: .h264
        )
        try? fm.removeItem(at: pngDir)
        return movie
    }

    /// Red channel (0...255) of the centre pixel of `image`.
    static func centreRed(of image: CGImage) -> Int {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            ctx.draw(image, in: CGRect(x: -image.width / 2, y: -image.height / 2,
                                       width: image.width, height: image.height))
        }
        return Int(pixel[0])
    }

    /// The 1-based frame a decoded picture shows: red is n * 20 plus about 10 of H.264 shift, so
    /// the nearest frame is exact and a neighbouring frame can never pass.
    static func frameNumber(fromRed red: Int) -> Int {
        Int((Double(red - 10) / 20).rounded())
    }

    /// Like `makeColorMovie`, but the file also carries a silent audio track `audioSeconds` long, so the
    /// asset's duration is longer than the video track's. Used to prove frame counts come from the video track.
    static func makeColorMovieWithLongAudio(
        frames: Int, fps: Int, fpsBase: Double, audioSeconds: Double, in dir: URL
    ) async throws -> URL {
        let video = try await makeColorMovie(frames: frames, fps: fps, fpsBase: fpsBase, in: dir)
        let audioURL = dir.appendingPathComponent("silence_\(UUID().uuidString).caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let file = try AVAudioFile(forWriting: audioURL, settings: format.settings)
        let length = AVAudioFrameCount(audioSeconds * 44_100)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: length)!
        buffer.frameLength = length
        try file.write(from: buffer)

        let videoAsset = AVURLAsset(url: video)
        let audioAsset = AVURLAsset(url: audioURL)
        let composition = AVMutableComposition()
        let sourceVideo = try await videoAsset.loadTracks(withMediaType: .video)[0]
        let sourceAudio = try await audioAsset.loadTracks(withMediaType: .audio)[0]
        let videoRange = try await sourceVideo.load(.timeRange)
        let audioRange = try await sourceAudio.load(.timeRange)
        try composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
            .insertTimeRange(videoRange, of: sourceVideo, at: .zero)
        try composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
            .insertTimeRange(audioRange, of: sourceAudio, at: .zero)

        let out = dir.appendingPathComponent("with_audio_\(UUID().uuidString).mov")
        let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)!
        try await session.export(to: out, as: .mov)
        return out
    }
}
