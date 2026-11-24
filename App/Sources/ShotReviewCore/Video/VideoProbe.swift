import AVFoundation
import CoreGraphics
import Foundation

/// What Shot Review needs to know about an exported film video.
public struct VideoInfo: Codable, Equatable, Hashable, Sendable {
    public var frameCount: Int
    public var fps: Int
    public var fpsBase: Double
    public var width: Int
    public var height: Int
    public var fileSize: Int64
    public var modifiedAt: Date

    public init(
        frameCount: Int,
        fps: Int,
        fpsBase: Double,
        width: Int,
        height: Int,
        fileSize: Int64,
        modifiedAt: Date
    ) {
        self.frameCount = frameCount
        self.fps = fps
        self.fpsBase = fpsBase
        self.width = width
        self.height = height
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
    }
}

public enum VideoProbeError: Error, Equatable, Sendable {
    case noVideoTrack
    case invalidFrameDuration
    case frameOutOfRange(frame: Int, frameCount: Int)
}

extension VideoProbeError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .noVideoTrack: "it has no video track."
        case .invalidFrameDuration: "its frame rate could not be read."
        case .frameOutOfRange(let frame, let count):
            "frame \(frame) is past its end (it has \(count) frames). It may have been exported again, shorter."
        }
    }
}

public enum VideoProbe {
    /// File extensions Shot Review accepts as a film video.
    public static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]

    public static func isVideoPath(_ path: String) -> Bool {
        videoExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// Reads the exact rational frame rate (e.g. 1001/24000 s -> fps 24, fpsBase 1.001), frame count and size.
    public static func probe(_ url: URL) async throws -> VideoInfo {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoProbeError.noVideoTrack
        }
        // The video track's own range, not the asset's: a longer audio track or an edit list must not add frames.
        let (minDuration, nominalRate, naturalSize, transform, trackRange) = try await (
            track.load(.minFrameDuration),
            track.load(.nominalFrameRate),
            track.load(.naturalSize),
            track.load(.preferredTransform),
            track.load(.timeRange)
        )
        let duration = trackRange.duration
        let frameDuration = try resolveFrameDuration(minDuration: minDuration, nominalRate: nominalRate)

        let fps = max(1, Int((Double(frameDuration.timescale) / Double(frameDuration.value)).rounded()))
        let fpsBase = (Double(fps) * Double(frameDuration.value) / Double(frameDuration.timescale) * 10_000)
            .rounded() / 10_000
        let frameCount = max(0, Int((duration.seconds / frameDuration.seconds).rounded()))

        // Report the size as displayed (a rotated track swaps width and height).
        let displayed = naturalSize.applying(transform)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return VideoInfo(
            frameCount: frameCount,
            fps: fps,
            fpsBase: fpsBase,
            width: Int(abs(displayed.width).rounded()),
            height: Int(abs(displayed.height).rounded()),
            fileSize: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
            modifiedAt: (attributes[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
        )
    }

    /// The exact picture of 1-based `videoFrame`, decoded with zero time tolerance.
    /// `maximumSize` decodes it scaled down to fit (thumbnails); nil gives the full picture.
    public static func frameImage(
        _ url: URL,
        videoFrame: Int,
        info: VideoInfo,
        maximumSize: CGSize? = nil
    ) async throws -> CGImage {
        guard videoFrame >= 1, videoFrame <= info.frameCount else {
            throw VideoProbeError.frameOutOfRange(frame: videoFrame, frameCount: info.frameCount)
        }
        let rate = RationalFrameRate(fps: info.fps, fpsBase: info.fpsBase)
        let frameDuration = rate.frameDuration

        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoProbeError.noVideoTrack
        }
        let trackStart = try await track.load(.timeRange).start

        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.appliesPreferredTrackTransform = true
        if let maximumSize { generator.maximumSize = maximumSize }

        // Aim half a frame into the frame so rounding can never land on its neighbour.
        let start = CMTimeAdd(trackStart, CMTimeMultiply(frameDuration, multiplier: Int32(videoFrame - 1)))
        let time = CMTimeAdd(start, CMTimeMultiplyByRatio(frameDuration, multiplier: 1, divisor: 2))
        return try await generator.image(at: time).image
    }

    private static func resolveFrameDuration(minDuration: CMTime, nominalRate: Float) throws -> CMTime {
        if minDuration.isValid, minDuration.isNumeric, minDuration.value > 0, minDuration.timescale > 0 {
            return minDuration
        }
        guard nominalRate > 0 else { throw VideoProbeError.invalidFrameDuration }
        return CMTime(value: 1, timescale: CMTimeScale(nominalRate.rounded()))
    }
}
