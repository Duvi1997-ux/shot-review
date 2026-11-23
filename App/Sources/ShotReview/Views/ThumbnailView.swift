import AppKit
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
