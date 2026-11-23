import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Compositor Result & Errors

public struct CompositedNoteImages: Codable, Equatable, Hashable, Sendable {
    public let noteId: UUID
    public let annotatedPath: String
    public let cleanPath: String

    public init(noteId: UUID, annotatedPath: String, cleanPath: String) {
        self.noteId = noteId
        self.annotatedPath = annotatedPath
        self.cleanPath = cleanPath
    }
}

public enum NoteImageCompositorError: Error, LocalizedError, Sendable {
    case unreadableImage(URL)
    case graphicsContextFailed
    case encodingFailed(String)
    case videoUnavailable(URL)
    /// The video is there but this frame could not be read; `reason` says why (e.g. past its end).
    case videoFrameUnreadable(URL, reason: String)

    public var errorDescription: String? {
        switch self {
        case .unreadableImage(let url):
            "Could not load image at \(url.path)."
        case .graphicsContextFailed:
            "Failed to create CoreGraphics bitmap context."
        case .encodingFailed(let reason):
            "Failed to encode note image: \(reason)"
        case .videoUnavailable(let url):
            "Could not read frames from \(url.lastPathComponent). Connect the drive that holds it (\(url.path)) and try again."
        case .videoFrameUnreadable(let url, let reason):
            "Could not read a frame of \(url.lastPathComponent): \(reason)"
        }
    }
}

// MARK: - Note Image Compositor

public enum NoteImageCompositor {
    /// Composites a note's drawing shapes onto its exact frame PNG (falling back to extracting
    /// the frame from `shot.mov`, or a dark placeholder if no preview exists yet) and writes
    /// `<noteId>-clean.png` and `<noteId>.png` into `<filmDataDir>/notes/`.
    ///
    /// A note on a video film never uses preview PNGs: its picture is the exact video frame. With
    /// `videoFilm` (the newer version the note is shown on) the frame comes from that film's video at
    /// `note.shownOnVideoFrame`.
    public static func composite(
        note: Note,
        film: Film,
        shot: Shot?,
        videoFilm: Film? = nil
    ) async throws -> CompositedNoteImages {
        let fm = FileManager.default
        let notesDir = AppPaths.noteImagesDir(forMainBlendPath: film.mainBlendPath)
        try fm.createDirectory(at: notesDir, withIntermediateDirectories: true)

        let cleanURL = AppPaths.noteCleanPNGURL(forMainBlendPath: film.mainBlendPath, noteId: note.id)
        let annotatedURL = AppPaths.noteCompositedPNGURL(forMainBlendPath: film.mainBlendPath, noteId: note.id)

        let resolvedSource: ResolvedBaseFrame
        if film.isVideo {
            resolvedSource = try await loadVideoBaseFrame(note: note, film: film, videoFilm: videoFilm)
        } else {
            resolvedSource = try await loadBaseFrame(note: note, film: film, shot: shot)
        }

        // Write `<noteId>-clean.png`
        if let sourcePNGURL = resolvedSource.sourcePNGURL {
            try copyFileAtomically(from: sourcePNGURL, to: cleanURL)
        } else {
            try writePNGAtomically(resolvedSource.image, to: cleanURL)
        }

        // Write `<noteId>.png` with all drawing shapes composited
        let annotatedImage = try compositeImage(baseImage: resolvedSource.image, shapes: note.drawing)
        try writePNGAtomically(annotatedImage, to: annotatedURL)

        return CompositedNoteImages(
            noteId: note.id,
            annotatedPath: annotatedURL.path,
            cleanPath: cleanURL.path
        )
    }

    /// Pure CoreGraphics compositor rendering normalized `(0...1, 0...1)` top-left drawing shapes
    /// onto `baseImage` with exact Y-flip (`cgY = height - y * height`).
    public static func compositeImage(
        baseImage: CGImage,
        shapes: [DrawingShape]
    ) throws -> CGImage {
        let width = baseImage.width
        let height = baseImage.height
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            throw NoteImageCompositorError.graphicsContextFailed
        }

        ctx.interpolationQuality = .high
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.draw(baseImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let w = CGFloat(width)
        let h = CGFloat(height)
        let lineWidth = max(3.0, min(w, h) * 0.0055)
        let backingWidth = lineWidth + max(2.5, lineWidth * 0.75)

        for shape in shapes {
            let strokeColor = cgColor(for: shape.color, colorSpace: colorSpace)
            let backingColor = CGColor(colorSpace: colorSpace, components: [0.0, 0.0, 0.0, 0.62])
                ?? CGColor(gray: 0, alpha: 0.62)

            switch shape.kind {
            case .pin:
                drawPin(
                    in: ctx,
                    shape: shape,
                    width: w,
                    height: h,
                    lineWidth: lineWidth,
                    color: strokeColor,
                    backingColor: backingColor,
                    colorSpace: colorSpace
                )
            case .arrow:
                drawArrow(
                    in: ctx,
                    shape: shape,
                    width: w,
                    height: h,
                    lineWidth: lineWidth,
                    backingWidth: backingWidth,
                    color: strokeColor,
                    backingColor: backingColor
                )
            case .box:
                drawBox(
                    in: ctx,
                    shape: shape,
                    width: w,
                    height: h,
                    lineWidth: lineWidth,
                    backingWidth: backingWidth,
                    color: strokeColor,
                    backingColor: backingColor
                )
            case .ellipse:
                drawEllipse(
                    in: ctx,
                    shape: shape,
                    width: w,
                    height: h,
                    lineWidth: lineWidth,
                    backingWidth: backingWidth,
                    color: strokeColor,
                    backingColor: backingColor
                )
            case .pen:
                drawPen(
                    in: ctx,
                    shape: shape,
                    width: w,
                    height: h,
                    lineWidth: lineWidth,
                    backingWidth: backingWidth,
                    color: strokeColor,
                    backingColor: backingColor
                )
            }
        }

        guard let output = ctx.makeImage() else {
            throw NoteImageCompositorError.graphicsContextFailed
        }
        return output
    }

    /// Prepares an image file for MCP inline image content: downscales if `max(w, h) > maxLongEdge`,
    /// encodes PNG if `<= maxBytes`, otherwise encodes JPEG stepping quality down until `<= maxBytes`.
    public static func prepareMCPImage(
        from url: URL,
        maxLongEdge: Int = 1568,
        maxBytes: Int = 1_500_000
    ) throws -> (data: Data, mimeType: String) {
        let sourceImage = try loadCGImage(from: url)
        var currentImage = try downscaleIfNeeded(sourceImage, maxLongEdge: max(64, maxLongEdge))

        if let pngData = encodeImageData(currentImage, utType: .png, quality: nil),
           pngData.count <= maxBytes {
            return (pngData, "image/png")
        }

        let qualities: [CGFloat] = [0.90, 0.82, 0.74, 0.66, 0.58, 0.50, 0.40, 0.30]
        for quality in qualities {
            if let jpegData = encodeImageData(currentImage, utType: .jpeg, quality: quality),
               jpegData.count <= maxBytes {
                return (jpegData, "image/jpeg")
            }
        }

        // If still over budget (rare: very noisy image), progressively scale down and encode JPEG.
        for _ in 0..<5 {
            let nextEdge = max(256, Int((Double(max(currentImage.width, currentImage.height)) * 0.78).rounded()))
            currentImage = try downscaleIfNeeded(currentImage, maxLongEdge: nextEdge)
            if let jpegData = encodeImageData(currentImage, utType: .jpeg, quality: 0.60),
               jpegData.count <= maxBytes {
                return (jpegData, "image/jpeg")
            }
        }

        guard let fallback = encodeImageData(currentImage, utType: .jpeg, quality: 0.35) else {
            throw NoteImageCompositorError.encodingFailed("Could not encode fallback JPEG for \(url.lastPathComponent)")
        }
        return (fallback, "image/jpeg")
    }

    // MARK: - Coordinate & Color Helpers

    /// Converts normalized top-left `(0...1, 0...1)` coordinates into CoreGraphics bottom-left coordinates.
    public static func cgPoint(from pt: NormalizedPoint, width: CGFloat, height: CGFloat) -> CGPoint {
        let clampedX = min(1.0, max(0.0, pt.x))
        let clampedY = min(1.0, max(0.0, pt.y))
        return CGPoint(
            x: CGFloat(clampedX) * width,
            y: height - CGFloat(clampedY) * height
        )
    }

    private static func cgColor(for color: DrawingColor, colorSpace: CGColorSpace) -> CGColor {
        let rgba: [CGFloat]
        switch color {
        case .accent:
            // Brand orange: #FFA35C
            rgba = [255.0 / 255.0, 163.0 / 255.0, 92.0 / 255.0, 1.0]
        case .white:
            // Pure white: #FFFFFF
            rgba = [1.0, 1.0, 1.0, 1.0]
        case .red:
            // System red: #FF3B30
            rgba = [255.0 / 255.0, 59.0 / 255.0, 48.0 / 255.0, 1.0]
        }
        return CGColor(colorSpace: colorSpace, components: rgba) ?? CGColor(gray: 1, alpha: 1)
    }

    // MARK: - Shape Renderers

    private static func drawPin(
        in ctx: CGContext,
        shape: DrawingShape,
        width: CGFloat,
        height: CGFloat,
        lineWidth: CGFloat,
        color: CGColor,
        backingColor: CGColor,
        colorSpace: CGColorSpace
    ) {
        guard let first = shape.points.first else { return }
        let center = cgPoint(from: first, width: width, height: height)
        let radius = max(9.0, lineWidth * 3.0)
        let tailTip = CGPoint(x: center.x, y: center.y - radius * 1.55)
        let tailSpread = radius * 0.62

        // Build teardrop path: circle centered at `center` with a crisp pointer tail below it.
        ctx.saveGState()

        // Dark backing halo for the pointer tail + marker circle
        let tailPath = CGMutablePath()
        tailPath.move(to: CGPoint(x: center.x - tailSpread, y: center.y - radius * 0.45))
        tailPath.addLine(to: tailTip)
        tailPath.addLine(to: CGPoint(x: center.x + tailSpread, y: center.y - radius * 0.45))
        tailPath.closeSubpath()

        let haloRadius = radius + max(2.0, lineWidth * 0.55)
        let haloRect = CGRect(
            x: center.x - haloRadius,
            y: center.y - haloRadius,
            width: haloRadius * 2,
            height: haloRadius * 2
        )

        ctx.setFillColor(backingColor)
        ctx.addPath(tailPath)
        ctx.setLineWidth(max(3.0, lineWidth * 0.9))
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(backingColor)
        ctx.drawPath(using: .fillStroke)
        ctx.fillEllipse(in: haloRect)

        // Colored teardrop tail + filled circle marker
        ctx.setFillColor(color)
        ctx.addPath(tailPath)
        ctx.fillPath()

        let markerRect = CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        )
        ctx.fillEllipse(in: markerRect)

        // Crisp inner dot (white on accent/red; subtle dark outline around white dot when pin itself is white)
        let innerRadius = max(2.5, radius * 0.34)
        let innerRect = CGRect(
            x: center.x - innerRadius,
            y: center.y - innerRadius,
            width: innerRadius * 2,
            height: innerRadius * 2
        )
        if shape.color == .white {
            let subtleDark = CGColor(colorSpace: colorSpace, components: [0.08, 0.08, 0.10, 0.78])
                ?? CGColor(gray: 0.1, alpha: 0.8)
            ctx.setStrokeColor(subtleDark)
            ctx.setLineWidth(max(1.5, lineWidth * 0.4))
            ctx.strokeEllipse(in: innerRect.insetBy(dx: -1.0, dy: -1.0))
        }
        let white = CGColor(colorSpace: colorSpace, components: [1, 1, 1, 1]) ?? CGColor(gray: 1, alpha: 1)
        ctx.setFillColor(white)
        ctx.fillEllipse(in: innerRect)

        ctx.restoreGState()
    }

    private static func drawArrow(
        in ctx: CGContext,
        shape: DrawingShape,
        width: CGFloat,
        height: CGFloat,
        lineWidth: CGFloat,
        backingWidth: CGFloat,
        color: CGColor,
        backingColor: CGColor
    ) {
        guard shape.points.count >= 2 else { return }
        let start = cgPoint(from: shape.points[0], width: width, height: height)
        let end = cgPoint(from: shape.points[1], width: width, height: height)
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0.5 else { return }

        let angle = atan2(dy, dx)
        let headLength = min(length * 0.45, max(14.0, lineWidth * 4.4))
        let headHalfAngle: CGFloat = .pi / 6.2 // ~29 degrees

        let wing1 = CGPoint(
            x: end.x - headLength * cos(angle - headHalfAngle),
            y: end.y - headLength * sin(angle - headHalfAngle)
        )
        let wing2 = CGPoint(
            x: end.x - headLength * cos(angle + headHalfAngle),
            y: end.y - headLength * sin(angle + headHalfAngle)
        )
        let shaftEnd = CGPoint(
            x: end.x - (headLength * 0.65) * cos(angle),
            y: end.y - (headLength * 0.65) * sin(angle)
        )

        let shaftPath = CGMutablePath()
        shaftPath.move(to: start)
        shaftPath.addLine(to: shaftEnd)

        let headPath = CGMutablePath()
        headPath.move(to: end)
        headPath.addLine(to: wing1)
        headPath.addLine(to: wing2)
        headPath.closeSubpath()

        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // Backing stroke
        ctx.setStrokeColor(backingColor)
        ctx.setLineWidth(backingWidth)
        ctx.addPath(shaftPath)
        ctx.strokePath()

        ctx.setFillColor(backingColor)
        ctx.setStrokeColor(backingColor)
        ctx.setLineWidth(max(2.5, lineWidth * 0.85))
        ctx.addPath(headPath)
        ctx.drawPath(using: .fillStroke)

        // Foreground shaft + filled arrowhead
        ctx.setStrokeColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.addPath(shaftPath)
        ctx.strokePath()

        ctx.setFillColor(color)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(max(1.5, lineWidth * 0.35))
        ctx.addPath(headPath)
        ctx.drawPath(using: .fillStroke)

        ctx.restoreGState()
    }

    private static func drawBox(
        in ctx: CGContext,
        shape: DrawingShape,
        width: CGFloat,
        height: CGFloat,
        lineWidth: CGFloat,
        backingWidth: CGFloat,
        color: CGColor,
        backingColor: CGColor
    ) {
        guard shape.points.count >= 2 else { return }
        let p0 = cgPoint(from: shape.points[0], width: width, height: height)
        let p1 = cgPoint(from: shape.points[1], width: width, height: height)
        let rect = CGRect(
            x: min(p0.x, p1.x),
            y: min(p0.y, p1.y),
            width: abs(p1.x - p0.x),
            height: abs(p1.y - p0.y)
        )
        guard rect.width >= 1 || rect.height >= 1 else { return }

        let corner = min(10.0, min(rect.width, rect.height) * 0.16)
        let path = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)

        ctx.saveGState()
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(backingColor)
        ctx.setLineWidth(backingWidth)
        ctx.addPath(path)
        ctx.strokePath()

        ctx.setStrokeColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawEllipse(
        in ctx: CGContext,
        shape: DrawingShape,
        width: CGFloat,
        height: CGFloat,
        lineWidth: CGFloat,
        backingWidth: CGFloat,
        color: CGColor,
        backingColor: CGColor
    ) {
        guard shape.points.count >= 2 else { return }
        let p0 = cgPoint(from: shape.points[0], width: width, height: height)
        let p1 = cgPoint(from: shape.points[1], width: width, height: height)
        let rect = CGRect(
            x: min(p0.x, p1.x),
            y: min(p0.y, p1.y),
            width: abs(p1.x - p0.x),
            height: abs(p1.y - p0.y)
        )
        guard rect.width >= 1 || rect.height >= 1 else { return }

        let path = CGPath(ellipseIn: rect, transform: nil)

        ctx.saveGState()
        ctx.setStrokeColor(backingColor)
        ctx.setLineWidth(backingWidth)
        ctx.addPath(path)
        ctx.strokePath()

        ctx.setStrokeColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawPen(
        in ctx: CGContext,
        shape: DrawingShape,
        width: CGFloat,
        height: CGFloat,
        lineWidth: CGFloat,
        backingWidth: CGFloat,
        color: CGColor,
        backingColor: CGColor
    ) {
        guard !shape.points.isEmpty else { return }
        let pts = shape.points.map { cgPoint(from: $0, width: width, height: height) }

        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        if pts.count == 1 {
            let r = lineWidth * 0.65
            let backingR = backingWidth * 0.65
            ctx.setFillColor(backingColor)
            ctx.fillEllipse(in: CGRect(x: pts[0].x - backingR, y: pts[0].y - backingR, width: backingR * 2, height: backingR * 2))
            ctx.setFillColor(color)
            ctx.fillEllipse(in: CGRect(x: pts[0].x - r, y: pts[0].y - r, width: r * 2, height: r * 2))
            ctx.restoreGState()
            return
        }

        let path = CGMutablePath()
        path.move(to: pts[0])
        if pts.count == 2 {
            path.addLine(to: pts[1])
        } else {
            for i in 1..<(pts.count - 1) {
                let mid = CGPoint(
                    x: (pts[i].x + pts[i + 1].x) * 0.5,
                    y: (pts[i].y + pts[i + 1].y) * 0.5
                )
                path.addQuadCurve(to: mid, control: pts[i])
            }
            if let last = pts.last {
                path.addLine(to: last)
            }
        }

        ctx.setStrokeColor(backingColor)
        ctx.setLineWidth(backingWidth)
        ctx.addPath(path)
        ctx.strokePath()

        ctx.setStrokeColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: - Frame Loading & Fallbacks

    private struct ResolvedBaseFrame {
        let image: CGImage
        let sourcePNGURL: URL?
    }

    /// The exact frame of the video the note was drawn on (or, for a carried-over note, of the newer
    /// video it is shown on). Never a preview PNG and never a fake picture: a video that is missing or
    /// unreadable throws, so sending fails visibly.
    private static func loadVideoBaseFrame(note: Note, film: Film, videoFilm: Film?) async throws -> ResolvedBaseFrame {
        let source = videoFilm ?? film
        let frame = (videoFilm != nil ? note.shownOnVideoFrame : nil) ?? note.blendFrame
        return ResolvedBaseFrame(image: try await videoFrame(of: source, videoFrame: frame), sourcePNGURL: nil)
    }

    /// The exact picture of a video film's 1-based frame. A missing file (or one Shot Review couldn't
    /// load yet) throws `videoUnavailable`; a file that is there but can't give this frame throws
    /// `videoFrameUnreadable` with the real reason, so Duvan isn't told to connect a drive that is connected.
    static func videoFrame(of film: Film, videoFrame frame: Int) async throws -> CGImage {
        let url = URL(fileURLWithPath: film.mainBlendPath)
        guard let info = film.video?.info, film.video?.missing != true,
              FileManager.default.fileExists(atPath: url.path)
        else {
            throw NoteImageCompositorError.videoUnavailable(url)
        }
        do {
            return try await VideoProbe.frameImage(url, videoFrame: frame, info: info)
        } catch {
            throw NoteImageCompositorError.videoFrameUnreadable(url, reason: error.localizedDescription)
        }
    }

    private static func loadBaseFrame(
        note: Note,
        film: Film,
        shot: Shot?
    ) async throws -> ResolvedBaseFrame {
        let fm = FileManager.default

        // 1. Prefer exact frame PNG on disk: previews/<shotId>/<rev>/<blendFrame4>.png
        var pngCandidates: [URL] = []
        var candidateRevs: [Int] = []
        if note.madeOnRev > 0 {
            candidateRevs.append(note.madeOnRev)
        }
        if let previewRev = shot?.previewRev, !candidateRevs.contains(previewRev) {
            candidateRevs.append(previewRev)
        }
        for rev in candidateRevs {
            pngCandidates.append(
                AppPaths.shotFramePNGURL(
                    forMainBlendPath: film.mainBlendPath,
                    shotId: note.shotId,
                    kind: .preview,
                    revision: rev,
                    blendFrame: note.blendFrame
                )
            )
        }
        if let finalRev = shot?.finalRev {
            pngCandidates.append(
                AppPaths.shotFramePNGURL(
                    forMainBlendPath: film.mainBlendPath,
                    shotId: note.shotId,
                    kind: .final,
                    revision: finalRev,
                    blendFrame: note.blendFrame
                )
            )
        }

        for candidate in pngCandidates where fm.fileExists(atPath: candidate.path) {
            if let img = try? loadCGImage(from: candidate) {
                return ResolvedBaseFrame(image: img, sourcePNGURL: candidate)
            }
        }

        // 2. Fallback: extract exact frame from shot.mov via AVAssetImageGenerator
        var movCandidates: [URL] = []
        for rev in candidateRevs {
            movCandidates.append(
                AppPaths.shotMovieURL(
                    forMainBlendPath: film.mainBlendPath,
                    shotId: note.shotId,
                    kind: .preview,
                    revision: rev
                )
            )
        }
        if let finalRev = shot?.finalRev {
            movCandidates.append(
                AppPaths.shotMovieURL(
                    forMainBlendPath: film.mainBlendPath,
                    shotId: note.shotId,
                    kind: .final,
                    revision: finalRev
                )
            )
        }

        for movURL in movCandidates where fm.fileExists(atPath: movURL.path) {
            let localFrame = max(0, note.blendFrame - (shot?.frameStart ?? note.blendFrame))
            let targetTime = film.frameRate.time(forFrameIndex: localFrame)
            if let extracted = try? await extractFrame(from: movURL, at: targetTime) {
                return ResolvedBaseFrame(image: extracted, sourcePNGURL: nil)
            }
        }

        // 3. Fallback: dark placeholder matching film aspect ratio
        let placeholder = try makePlaceholderImage(resolution: film.resolution)
        return ResolvedBaseFrame(image: placeholder, sourcePNGURL: nil)
    }

    private static func extractFrame(from movieURL: URL, at time: CMTime) async throws -> CGImage {
        let asset = AVURLAsset(url: movieURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let result = try await generator.image(at: time)
        return result.image
    }

    private static func makePlaceholderImage(resolution: Resolution) throws -> CGImage {
        let scale = Double(min(960, max(320, resolution.width / 2))) / Double(max(1, resolution.width))
        let width = max(320, Int((Double(resolution.width) * scale).rounded()))
        let height = max(180, Int((Double(resolution.height) * scale).rounded()))

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            throw NoteImageCompositorError.graphicsContextFailed
        }

        ctx.setFillColor(red: 17.0 / 255.0, green: 17.0 / 255.0, blue: 20.0 / 255.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        guard let image = ctx.makeImage() else {
            throw NoteImageCompositorError.graphicsContextFailed
        }
        return image
    }

    // MARK: - ImageIO Helpers

    private static func loadCGImage(from url: URL) throws -> CGImage {
        guard let image = ImageFileLoader.image(at: url) else {
            throw NoteImageCompositorError.unreadableImage(url)
        }
        return image
    }

    private static func downscaleIfNeeded(_ image: CGImage, maxLongEdge: Int) throws -> CGImage {
        let longEdge = max(image.width, image.height)
        guard longEdge > maxLongEdge else {
            return image
        }

        let ratio = Double(maxLongEdge) / Double(longEdge)
        let newWidth = max(1, Int((Double(image.width) * ratio).rounded()))
        let newHeight = max(1, Int((Double(image.height) * ratio).rounded()))

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let ctx = CGContext(
            data: nil,
            width: newWidth,
            height: newHeight,
            bitsPerComponent: 8,
            bytesPerRow: newWidth * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            throw NoteImageCompositorError.graphicsContextFailed
        }

        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: newWidth, height: newHeight))

        guard let scaled = ctx.makeImage() else {
            throw NoteImageCompositorError.graphicsContextFailed
        }
        return scaled
    }

    private static func encodeImageData(_ image: CGImage, utType: UTType, quality: CGFloat?) -> Data? {
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData,
            utType.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        var props: [CFString: Any] = [:]
        if let quality {
            props[kCGImageDestinationLossyCompressionQuality] = quality
        }
        CGImageDestinationAddImage(dest, image, props.isEmpty ? nil : (props as CFDictionary))
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return mutableData as Data
    }

    private static func writePNGAtomically(_ image: CGImage, to destinationURL: URL) throws {
        guard let data = encodeImageData(image, utType: .png, quality: nil) else {
            throw NoteImageCompositorError.encodingFailed("Could not encode PNG for \(destinationURL.lastPathComponent)")
        }
        try AtomicStore.writeAtomic(data: data, to: destinationURL)
    }

    private static func copyFileAtomically(from sourceURL: URL, to destinationURL: URL) throws {
        let data = try Data(contentsOf: sourceURL)
        try AtomicStore.writeAtomic(data: data, to: destinationURL)
    }
}
