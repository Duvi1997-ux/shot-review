import Foundation
@testable import ShotReviewCore
import Testing

@Suite("Video probe")
struct VideoProbeTests {
    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoProbeTests-\(UUID().uuidString)", isDirectory: true)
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

    @Test func frameImageIsExactFrame() async throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try await VideoTestFixtures.makeColorMovie(frames: 10, fps: 24, fpsBase: 1.001, in: dir)
        let info = try await VideoProbe.probe(url)
        for frame in 1...10 {
            let image = try await VideoProbe.frameImage(url, videoFrame: frame, info: info)
            let red = VideoTestFixtures.centreRed(of: image)
            // H.264 colour conversion shifts red by about 10; frames are 20 apart, so within 12 is unambiguous.
            #expect(abs(red - frame * 20) <= 12, "frame \(frame) red \(red)")
        }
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
