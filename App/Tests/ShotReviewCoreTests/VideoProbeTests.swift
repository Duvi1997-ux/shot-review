import AVFoundation
import Foundation
@testable import ShotReviewCore
import Testing

@Suite("Video probe")
struct VideoProbeTests {
    private func tempDir() -> URL {
        VideoTestFixtures.testRoot("VideoProbeTests")
    }

    @Test func probeReadsRationalRates() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cases: [(fps: Int, base: Double)] = [(24, 1.001), (25, 1.0), (30, 1.001), (60, 1.0)]
        for rate in cases {
            let url = try await VideoTestFixtures.makeColorMovie(frames: 10, fps: rate.fps, fpsBase: rate.base, in: dir)
            let info = try await VideoProbe.probe(url)
            #expect(info.fps == rate.fps)
            #expect(info.fpsBase == rate.base)
            #expect(info.frameCount == 10)
            #expect(info.width == 64)
            #expect(info.height == 48)
            #expect(info.fileSize > 0)
        }
    }

    /// Decodes every frame and checks it is exactly frame n. H.264 shifts red by about +10, so a neighbouring
    /// frame would read 10 away from the expected value after removing the shift (half a step): round to a frame.
    private func expectExactFrames(fps: Int, fpsBase: Double) async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try await VideoTestFixtures.makeColorMovie(frames: 10, fps: fps, fpsBase: fpsBase, in: dir)
        let info = try await VideoProbe.probe(url)
        var reds: [Int] = []
        for frame in 1...10 {
            let image = try await VideoProbe.frameImage(url, videoFrame: frame, info: info)
            let red = VideoTestFixtures.centreRed(of: image)
            reds.append(red)
            #expect(Int((Double(red - 10) / 20).rounded()) == frame, "frame \(frame) read red \(red)")
        }
        #expect(zip(reds, reds.dropFirst()).allSatisfy { $0 < $1 }, "reads not strictly increasing: \(reds)")
    }

    @Test func frameImageIsExactFrame() async throws {
        try await expectExactFrames(fps: 24, fpsBase: 1.001)
    }

    @Test func frameImageIsExactFrameAt30000Over1001() async throws {
        try await expectExactFrames(fps: 30, fpsBase: 1.001)
    }

    /// Minor 10: thumbnails use the same exact-frame grab, only decoded smaller.
    @Test func frameImageAtMaximumSizeIsTheSameFrameScaledDown() async throws {
        let url = try await VideoTestFixtures.MovieCache.shared.movie(frames: 10)
        let info = try await VideoProbe.probe(url)
        let full = try await VideoProbe.frameImage(url, videoFrame: 6, info: info)
        #expect(full.width == 64 && full.height == 48)
        for frame in 1...10 {
            let small = try await VideoProbe.frameImage(url, videoFrame: frame, info: info, maximumSize: CGSize(width: 32, height: 32))
            #expect(small.width <= 32 && small.height <= 32 && small.width < full.width)
            #expect(VideoTestFixtures.frameNumber(fromRed: VideoTestFixtures.centreRed(of: small)) == frame)
        }
    }

    @Test func frameCountComesFromVideoTrackNotAsset() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try await VideoTestFixtures.makeColorMovieWithLongAudio(
            frames: 10, fps: 24, fpsBase: 1.001, audioSeconds: 3, in: dir)
        let assetSeconds = try await AVURLAsset(url: url).load(.duration).seconds
        #expect(assetSeconds > 2, "fixture audio should make the asset longer than the video")
        let info = try await VideoProbe.probe(url)
        #expect(info.frameCount == 10)
        let last = try await VideoProbe.frameImage(url, videoFrame: 10, info: info)
        #expect(VideoTestFixtures.centreRed(of: last) > 180)
    }

    @Test func frameImageOutOfRangeThrows() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try await VideoTestFixtures.makeColorMovie(frames: 10, fps: 24, fpsBase: 1.001, in: dir)
        let info = try await VideoProbe.probe(url)
        await #expect(throws: VideoProbeError.self) { try await VideoProbe.frameImage(url, videoFrame: 0, info: info) }
        await #expect(throws: VideoProbeError.self) { try await VideoProbe.frameImage(url, videoFrame: 11, info: info) }
    }

    @Test func isVideoPath() {
        #expect(VideoProbe.isVideoPath("/a/b/film.mp4"))
        #expect(VideoProbe.isVideoPath("/a/b/film.MOV"))
        #expect(VideoProbe.isVideoPath("/a/b/film.m4v"))
        #expect(!VideoProbe.isVideoPath("/a/b/film.blend"))
        #expect(!VideoProbe.isVideoPath("/a/b/film.png"))
    }
}
