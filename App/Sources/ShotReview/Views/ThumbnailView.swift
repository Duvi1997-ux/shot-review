import AppKit
import ImageIO
import SwiftUI

/// Downsampled async image view for shot and film PNG thumbnails so full-res frames
/// never block scrolling or bloat memory.
struct AsyncThumbnailImage: View {
    let url: URL?
    let maxPixelSize: Int
    var placeholderSymbol: String = "film"

    @State private var image: NSImage?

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
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            let targetSize = maxPixelSize
            let cgImage = await Task.detached(priority: .utility) {
                Self.loadDownsampledCGImage(from: url, maxPixelSize: targetSize)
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

    private nonisolated static func loadDownsampledCGImage(from url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(32, maxPixelSize),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
