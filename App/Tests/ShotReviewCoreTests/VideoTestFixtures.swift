import AVFoundation
import CoreGraphics
import Foundation
@testable import ShotReviewCore

/// Shared helpers that build tiny real movies for the video-review tests.
enum VideoTestFixtures {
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
}
