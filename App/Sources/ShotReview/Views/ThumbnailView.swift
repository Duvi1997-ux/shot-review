import AppKit
import AVFoundation
import ShotReviewCore
import SwiftUI

/// Downsampled async image view for shot and film PNG thumbnails so full-res frames
/// never block scrolling or bloat memory.
struct AsyncThumbnailImage: View {
    /// Files to try in order; the first one that loads is shown. Missing files are skipped off
    /// the main thread, so callers never check the disk while drawing (P1).
    let candidates: [URL]
    let maxPixelSize: Int
    var placeholderSymbol: String = "film"
    /// Bump to reload the same candidates (for example once a missing file may have appeared).
    var reloadToken: String = ""
    /// Tried after `candidates`, in the background (for lookups that scan a folder).
    var fallback: (@Sendable () -> URL?)? = nil

    @State private var image: NSImage?

    init(url: URL?, maxPixelSize: Int, placeholderSymbol: String = "film") {
        self.candidates = url.map { [$0] } ?? []
        self.maxPixelSize = maxPixelSize
        self.placeholderSymbol = placeholderSymbol
    }

    init(
        candidates: [URL],
        fallback: (@Sendable () -> URL?)? = nil,
        maxPixelSize: Int,
        placeholderSymbol: String = "film",
        reloadToken: String = ""
    ) {
        self.candidates = candidates
        self.fallback = fallback
        self.maxPixelSize = maxPixelSize
        self.placeholderSymbol = placeholderSymbol
        self.reloadToken = reloadToken
    }

    private struct LoadKey: Hashable {
        let candidates: [URL]
        let reloadToken: String
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Brand.Colors.raised
                    Image(systemName: placeholderSymbol)
                        .font(.callout)
                        .foregroundStyle(Brand.Colors.text3)
                        .accessibilityHidden(true)
                }
            }
        }
        .task(id: LoadKey(candidates: candidates, reloadToken: reloadToken)) {
            let urls = candidates
            let fallback = fallback
            guard !urls.isEmpty || fallback != nil else {
                image = nil
                return
            }
            let targetSize = max(32, maxPixelSize)
            let cgImage = await Task.detached(priority: .utility) { () -> CGImage? in
                for url in urls {
                    if let loaded = ImageFileLoader.downsampledImage(at: url, maxPixelSize: targetSize) {
                        return loaded
                    }
                }
                if let url = fallback?() {
                    return ImageFileLoader.downsampledImage(at: url, maxPixelSize: targetSize)
                }
                return nil
            }.value
            if !Task.isCancelled {
                if let cgImage {
                    image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                } else {
                    image = nil
                }
            }
        }
    }
}

/// A thumbnail of one frame of a video film, grabbed from the file itself (videos have no rendered
/// frames on disk). `preferredFile` (an annotated note picture) wins when it exists. Pictures are
/// cached per file version, so scrolling never decodes the same frame twice.
struct VideoFrameThumbnail: View {
    let film: Film
    /// 1-based video frame.
    let videoFrame: Int
    let maxPixelSize: Int
    var preferredFile: URL? = nil
    var placeholderSymbol: String = "film"
    var reloadToken: String = ""

    @State private var image: NSImage?

    @MainActor private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 300
        return cache
    }()

    private var cacheKey: String {
        let info = film.video?.info
        return "\(film.mainBlendPath)|\(videoFrame)|\(maxPixelSize)|\(info?.modifiedAt.timeIntervalSince1970 ?? 0)|\(info?.fileSize ?? 0)"
    }

    private struct LoadKey: Hashable {
        let cacheKey: String
        let preferredFile: URL?
        let reloadToken: String
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Brand.Colors.raised
                    Image(systemName: placeholderSymbol)
                        .font(.callout)
                        .foregroundStyle(Brand.Colors.text3)
                        .accessibilityHidden(true)
                }
            }
        }
        .task(id: LoadKey(cacheKey: cacheKey, preferredFile: preferredFile, reloadToken: reloadToken)) {
            let size = max(32, maxPixelSize)
            if let preferredFile {
                let loaded = await Task.detached(priority: .utility) {
                    ImageFileLoader.downsampledImage(at: preferredFile, maxPixelSize: size)
                }.value
                if let loaded {
                    if !Task.isCancelled { image = NSImage(cgImage: loaded, size: NSSize(width: loaded.width, height: loaded.height)) }
                    return
                }
            }
            let key = cacheKey as NSString
            if let cached = Self.cache.object(forKey: key) {
                image = cached
                return
            }
            guard let info = film.video?.info, videoFrame >= 1, videoFrame <= info.frameCount else {
                image = nil
                return
            }
            let url = URL(fileURLWithPath: film.mainBlendPath)
            let frame = videoFrame
            let grabbed = await Task.detached(priority: .utility) { () -> CGImage? in
                guard FileManager.default.fileExists(atPath: url.path) else { return nil }
                return try? await Self.grab(url: url, videoFrame: frame, info: info, maxPixelSize: size)
            }.value
            guard !Task.isCancelled else { return }
            if let grabbed {
                let nsImage = NSImage(cgImage: grabbed, size: NSSize(width: grabbed.width, height: grabbed.height))
                Self.cache.setObject(nsImage, forKey: key)
                image = nsImage
            } else {
                image = nil
            }
        }
    }

    /// The exact frame (zero tolerance, like `VideoProbe.frameImage`), decoded at thumbnail size.
    private nonisolated static func grab(url: URL, videoFrame: Int, info: VideoInfo, maxPixelSize: Int) async throws -> CGImage {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoProbeError.noVideoTrack
        }
        let trackStart = try await track.load(.timeRange).start
        let duration = RationalFrameRate(fps: info.fps, fpsBase: info.fpsBase).frameDuration
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        // Half a frame into the frame, so rounding never lands on its neighbour.
        let start = CMTimeAdd(trackStart, CMTimeMultiply(duration, multiplier: Int32(videoFrame - 1)))
        let time = CMTimeAdd(start, CMTimeMultiplyByRatio(duration, multiplier: 1, divisor: 2))
        return try await generator.image(at: time).image
    }
}
