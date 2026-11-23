import CoreGraphics
import Foundation
import ImageIO

/// Reads images from disk with ImageIO. Shared by the video encoder, the note compositor and the
/// app's thumbnails and Check Fixes frames.
public enum ImageFileLoader {
    /// The file's first image at full resolution, or nil when it can't be read.
    public static func image(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// A copy whose longer side is at most `maxPixelSize` (orientation applied, decoded right away
    /// so drawing it never decodes on the main thread), or nil when the file can't be read.
    public static func downsampledImage(at url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
