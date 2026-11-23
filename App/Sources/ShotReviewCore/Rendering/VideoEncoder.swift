import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Playback & Codec Types

public enum PlaybackMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case preview
    case final

    public var displayName: String {
        switch self {
        case .preview: "Preview"
        case .final: "Final"
        }
    }
}

public enum VideoCodec: String, Codable, Equatable, Hashable, Sendable {
    case h264
    case proRes422HQ

    public var avCodecType: AVVideoCodecType {
        switch self {
        case .h264: .h264
        case .proRes422HQ: .proRes422HQ
        }
    }
}

public enum VideoEncoderError: Error, LocalizedError, Sendable {
    case emptyFrameList
    case unreadableImage(URL)
    case pixelBufferPoolUnavailable
    case pixelBufferCreationFailed(CVReturn)
    case graphicsContextCreationFailed
    case writerInitializationFailed(String)
    case writerInputNotReady
    case appendFrameFailed(Int, String)
    case finishWritingFailed(String)
    case compositionTrackCreationFailed
    case missingVideoTrack(URL)
    case readerInitializationFailed(String)
    case exportFailed(String)
    case pngDestinationFailed(URL)

    public var errorDescription: String? {
        switch self {
        case .emptyFrameList:
            "No PNG frames provided to encode."
        case .unreadableImage(let url):
            "Could not decode PNG image at \(url.path)."
        case .pixelBufferPoolUnavailable:
            "AVAssetWriter pixel buffer pool is unavailable."
        case .pixelBufferCreationFailed(let status):
            "Failed to allocate CVPixelBuffer (status \(status))."
        case .graphicsContextCreationFailed:
            "Failed to create CGContext for CVPixelBuffer."
        case .writerInitializationFailed(let reason):
            "Failed to start AVAssetWriter: \(reason)"
        case .writerInputNotReady:
            "AVAssetWriterInput timed out waiting for readiness."
        case .appendFrameFailed(let index, let reason):
            "Failed to append frame \(index): \(reason)"
        case .finishWritingFailed(let reason):
            "AVAssetWriter failed to finish writing: \(reason)"
        case .compositionTrackCreationFailed:
            "Could not create mutable composition video track."
        case .missingVideoTrack(let url):
            "No video track found in \(url.lastPathComponent)."
        case .readerInitializationFailed(let reason):
            "Failed to start AVAssetReader: \(reason)"
        case .exportFailed(let reason):
            "Stitched film export failed: \(reason)"
        case .pngDestinationFailed(let url):
            "Failed to write PNG image to \(url.path)."
        }
    }
}

// MARK: - Shot Timeline Mapping

public struct ShotTimelineEntry: Equatable, Hashable, Sendable {
    public let shotId: UUID
    public let shotName: String
    public let shotIndex: Int
    public let blendFrameStart: Int
    public let blendFrameEnd: Int
    public let filmFrameStart: Int
    public let filmFrameCount: Int
    public let movieURL: URL?
    public let isFinalMovie: Bool

    public init(
        shotId: UUID,
        shotName: String,
        shotIndex: Int,
        blendFrameStart: Int,
        blendFrameEnd: Int,
        filmFrameStart: Int,
        filmFrameCount: Int,
        movieURL: URL? = nil,
        isFinalMovie: Bool = false
    ) {
        self.shotId = shotId
        self.shotName = shotName
        self.shotIndex = shotIndex
        self.blendFrameStart = blendFrameStart
        self.blendFrameEnd = max(blendFrameStart, blendFrameEnd)
        self.filmFrameStart = max(0, filmFrameStart)
        self.filmFrameCount = max(0, filmFrameCount)
        self.movieURL = movieURL
        self.isFinalMovie = isFinalMovie
    }

    /// Inclusive last 0-based film frame belonging to this shot.
    public var filmFrameEnd: Int {
        filmFrameStart + max(0, filmFrameCount - 1)
    }

    public var hasRenderedMovie: Bool {
        movieURL != nil
    }
}

public struct FilmFrameLocation: Equatable, Hashable, Sendable {
    public let filmFrame: Int
    public let shotId: UUID
    public let shotName: String
    public let shotIndex: Int
    public let blendFrame: Int
    public let localFrameIndex: Int
    public let time: CMTime

    public init(
        filmFrame: Int,
        shotId: UUID,
        shotName: String,
        shotIndex: Int,
        blendFrame: Int,
        localFrameIndex: Int,
        time: CMTime
    ) {
        self.filmFrame = filmFrame
        self.shotId = shotId
        self.shotName = shotName
        self.shotIndex = shotIndex
        self.blendFrame = blendFrame
        self.localFrameIndex = localFrameIndex
        self.time = time
    }
}

/// Exact bidirectional mapping between 0-based stitched `filmFrame`, per-shot `(shotId, blendFrame)`,
/// and exact rational `CMTime` (never rounding 24/1.001 to 24).
public struct ShotTimelineMap: Equatable, Sendable {
    public let frameRate: RationalFrameRate
    public let entries: [ShotTimelineEntry]
    public let totalFrames: Int

    public init(
        shots: [Shot],
        frameRate: RationalFrameRate,
        movieResolver: ((Shot) -> (URL?, Bool))? = nil
    ) {
        self.frameRate = frameRate
        let enabled = shots.filter(\.enabled).sorted { $0.order < $1.order }
        var built: [ShotTimelineEntry] = []
        var cursor = 0

        for (idx, shot) in enabled.enumerated() {
            let count = shot.frameCount
            guard count > 0 else { continue }
            let resolved = movieResolver?(shot) ?? (nil, false)
            built.append(
                ShotTimelineEntry(
                    shotId: shot.id,
                    shotName: shot.name,
                    shotIndex: idx,
                    blendFrameStart: shot.frameStart,
                    blendFrameEnd: shot.frameEnd,
                    filmFrameStart: cursor,
                    filmFrameCount: count,
                    movieURL: resolved.0,
                    isFinalMovie: resolved.1
                )
            )
            cursor += count
        }

        self.entries = built
        self.totalFrames = cursor
    }

    public var frameDuration: CMTime {
        frameRate.frameDuration
    }

    public var totalDuration: CMTime {
        time(forFilmFrame: totalFrames)
    }

    public var hasAnyRenderedMovie: Bool {
        entries.contains(where: \.hasRenderedMovie)
    }

    public func time(forFilmFrame filmFrame: Int) -> CMTime {
        let clamped = max(0, filmFrame)
        let dur = frameRate.frameDuration
        return CMTime(value: dur.value * Int64(clamped), timescale: dur.timescale)
    }

    public func filmFrame(forTime time: CMTime) -> Int {
        guard totalFrames > 0, time.isValid, !time.isIndefinite else { return 0 }
        let dur = frameRate.frameDuration
        let scaled = CMTimeConvertScale(time, timescale: dur.timescale, method: .roundHalfAwayFromZero)
        guard dur.value > 0 else { return 0 }
        let rawIndex = Int((Double(scaled.value) / Double(dur.value)).rounded())
        return max(0, min(totalFrames - 1, rawIndex))
    }

    /// The frame the player is actually showing at `time`: a frame stays on screen from its own
    /// start time until the next frame starts, so this rounds down (B10). A sliver of tolerance
    /// absorbs timescale conversion (a frame start that arrives as 4.9999 frames is frame 5).
    public func displayedFilmFrame(forTime time: CMTime) -> Int {
        guard totalFrames > 0, time.isValid, !time.isIndefinite, time.isNumeric else { return 0 }
        let dur = frameRate.frameDuration
        guard dur.value > 0, dur.timescale > 0 else { return 0 }
        let frames = time.seconds / (Double(dur.value) / Double(dur.timescale))
        let index = Int((frames + 0.001).rounded(.down))
        return max(0, min(totalFrames - 1, index))
    }

    public func location(forFilmFrame filmFrame: Int) -> FilmFrameLocation? {
        guard totalFrames > 0, !entries.isEmpty else { return nil }
        let clamped = max(0, min(totalFrames - 1, filmFrame))
        guard let entry = entries.first(where: { clamped >= $0.filmFrameStart && clamped <= $0.filmFrameEnd }) else {
            return nil
        }
        let local = clamped - entry.filmFrameStart
        let blendFrame = entry.blendFrameStart + local
        return FilmFrameLocation(
            filmFrame: clamped,
            shotId: entry.shotId,
            shotName: entry.shotName,
            shotIndex: entry.shotIndex,
            blendFrame: blendFrame,
            localFrameIndex: local,
            time: time(forFilmFrame: clamped)
        )
    }

    public func filmFrame(forShotId shotId: UUID, blendFrame: Int) -> Int? {
        guard let entry = entries.first(where: { $0.shotId == shotId }) else {
            return nil
        }
        let local = max(0, min(entry.filmFrameCount - 1, blendFrame - entry.blendFrameStart))
        return entry.filmFrameStart + local
    }

    public func entry(forShotId shotId: UUID) -> ShotTimelineEntry? {
        entries.first { $0.shotId == shotId }
    }

    public func previousShotStartFrame(before filmFrame: Int) -> Int {
        guard !entries.isEmpty else { return 0 }
        let clamped = max(0, min(max(0, totalFrames - 1), filmFrame))
        // If inside a shot past its start frame, jump to the start of the previous shot if at start,
        // or to the start of the current shot if more than 0 frames into it? Spec says previous shot.
        // Standard NLE behavior: if at start of shot N (or within 0 frames), go to shot N-1;
        // if inside shot N (> start), go to shot N-1 if we want strict previous shot, or start of N.
        // Here: find the last entry with filmFrameStart < clamped.
        if let prev = entries.last(where: { $0.filmFrameStart < clamped }) {
            return prev.filmFrameStart
        }
        return entries[0].filmFrameStart
    }

    public func nextShotStartFrame(after filmFrame: Int) -> Int {
        guard !entries.isEmpty else { return 0 }
        let clamped = max(0, filmFrame)
        if let next = entries.first(where: { $0.filmFrameStart > clamped }) {
            return next.filmFrameStart
        }
        return entries.last?.filmFrameStart ?? 0
    }
}

// MARK: - Video Encoder

public enum VideoEncoder {
    /// Resolves the best existing `shot.mov` URL for a shot given the requested playback mode.
    /// In `.final` mode, prefers the final `shot.mov` if present, falling back to preview `shot.mov`.
    public static func resolveShotMovie(
        for film: Film,
        shot: Shot,
        mode: PlaybackMode
    ) -> (url: URL?, isFinal: Bool) {
        let fm = FileManager.default

        // A video plays its own file for every segment; there are no per-shot renders.
        if film.isVideo {
            return fm.fileExists(atPath: film.mainBlendPath)
                ? (URL(fileURLWithPath: film.mainBlendPath), false)
                : (nil, false)
        }

        if mode == .final, let finalRev = shot.finalRev {
            let finalURL = AppPaths.shotMovieURL(
                forMainBlendPath: film.mainBlendPath,
                shotId: shot.id,
                kind: .final,
                revision: finalRev
            )
            if fm.fileExists(atPath: finalURL.path) {
                return (finalURL, true)
            }
        }

        if let previewRev = shot.previewRev {
            let previewURL = AppPaths.shotMovieURL(
                forMainBlendPath: film.mainBlendPath,
                shotId: shot.id,
                kind: .preview,
                revision: previewRev
            )
            if fm.fileExists(atPath: previewURL.path) {
                return (previewURL, false)
            }
        }

        // If preview wasn't rendered yet in `.preview` mode, still fall back to final if one exists.
        if mode == .preview, let finalRev = shot.finalRev {
            let finalURL = AppPaths.shotMovieURL(
                forMainBlendPath: film.mainBlendPath,
                shotId: shot.id,
                kind: .final,
                revision: finalRev
            )
            if fm.fileExists(atPath: finalURL.path) {
                return (finalURL, true)
            }
        }

        return (nil, false)
    }

    /// Encodes a sequence of PNG images into a QuickTime `.mov` file with exact rational `CMTime`
    /// frame timestamps (`index * frameDuration`) and clean `endSession(atSourceTime:)`.
    public static func encodePNGSequence(
        pngURLs: [URL],
        outputURL: URL,
        frameRate: RationalFrameRate,
        codec: VideoCodec
    ) async throws {
        guard !pngURLs.isEmpty else {
            throw VideoEncoderError.emptyFrameList
        }

        try await Task.detached(priority: .userInitiated) {
            try await Self.encodePNGSequenceDetached(
                pngURLs: pngURLs,
                outputURL: outputURL,
                frameRate: frameRate,
                codec: codec
            )
        }.value
    }

    private static func encodePNGSequenceDetached(
        pngURLs: [URL],
        outputURL: URL,
        frameRate: RationalFrameRate,
        codec: VideoCodec
    ) async throws {
        let firstImage = try loadCGImage(from: pngURLs[0])
        let width = firstImage.width
        let height = firstImage.height
        let movie = try MovieFileWriter(
            outputURL: outputURL,
            width: width,
            height: height,
            frameRate: frameRate,
            codec: codec,
            cannotAddInputMessage: "Cannot add video input to AVAssetWriter."
        )
        defer { movie.discardTemporaryFile() }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        for (index, pngURL) in pngURLs.enumerated() {
            try await movie.waitUntilReady()
            let cgImage = index == 0 ? firstImage : try loadCGImage(from: pngURL)
            let pixelBuffer = try makePixelBuffer(
                from: cgImage,
                width: width,
                height: height,
                colorSpace: colorSpace,
                pool: movie.adaptor.pixelBufferPool
            )
            try movie.append(pixelBuffer, frameIndex: index)
        }
        try await movie.finish(frameCount: pngURLs.count)
    }

    /// Builds an `AVMutableComposition` stitching enabled shots' `.mov` files back to back
    /// with exact rational `CMTime` ranges, inserting empty time ranges for unrendered shots
    /// so timeline offsets stay stable as shots finish rendering.
    public static func buildComposition(
        for film: Film,
        mode: PlaybackMode
    ) async throws -> sending (AVMutableComposition, ShotTimelineMap) {
        let timeline = ShotTimelineMap(shots: film.shots, frameRate: film.frameRate) { shot in
            resolveShotMovie(for: film, shot: shot, mode: mode)
        }

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw VideoEncoderError.compositionTrackCreationFailed
        }

        if film.isVideo {
            try await insertWholeVideo(of: timeline, into: composition, videoTrack: videoTrack, film: film)
            return (composition, timeline)
        }

        let frameDuration = film.frameRate.frameDuration
        var naturalSize = CGSize(width: film.resolution.width, height: film.resolution.height)
        var capturedNaturalSize = false

        for entry in timeline.entries {
            let shotStart = CMTime(
                value: Int64(entry.filmFrameStart) * frameDuration.value,
                timescale: frameDuration.timescale
            )
            let expectedDuration = CMTime(
                value: Int64(entry.filmFrameCount) * frameDuration.value,
                timescale: frameDuration.timescale
            )

            guard let movieURL = entry.movieURL else {
                videoTrack.insertEmptyTimeRange(CMTimeRange(start: shotStart, duration: expectedDuration))
                continue
            }

            let asset = AVURLAsset(url: movieURL)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard let sourceTrack = tracks.first else {
                videoTrack.insertEmptyTimeRange(CMTimeRange(start: shotStart, duration: expectedDuration))
                continue
            }

            if !capturedNaturalSize {
                let trackSize = try await sourceTrack.load(.naturalSize)
                if trackSize.width > 0 && trackSize.height > 0 {
                    naturalSize = trackSize
                    capturedNaturalSize = true
                }
            }

            let sourceTimeRange = try await sourceTrack.load(.timeRange)
            let assetDuration = sourceTimeRange.duration
            let insertDuration = CMTimeMinimum(assetDuration, expectedDuration)

            if CMTimeCompare(insertDuration, .zero) > 0 {
                try videoTrack.insertTimeRange(
                    CMTimeRange(start: .zero, duration: insertDuration),
                    of: sourceTrack,
                    at: shotStart
                )
            }

            if CMTimeCompare(insertDuration, expectedDuration) < 0 {
                let remainderStart = CMTimeAdd(shotStart, insertDuration)
                let remainderDuration = CMTimeSubtract(expectedDuration, insertDuration)
                videoTrack.insertEmptyTimeRange(CMTimeRange(start: remainderStart, duration: remainderDuration))
            }
        }

        composition.naturalSize = naturalSize
        return (composition, timeline)
    }

    /// A video film: the file's whole video track starts at zero, so film frame n (0-based) is video
    /// frame n + 1, whatever segments the map tiles over it. Its sound comes along, clipped to the picture.
    /// A missing file leaves an empty timeline of the right length.
    private static func insertWholeVideo(
        of timeline: ShotTimelineMap,
        into composition: AVMutableComposition,
        videoTrack: AVMutableCompositionTrack,
        film: Film
    ) async throws {
        let expected = timeline.totalDuration
        guard let url = timeline.entries.first?.movieURL else {
            if CMTimeCompare(expected, .zero) > 0 {
                videoTrack.insertEmptyTimeRange(CMTimeRange(start: .zero, duration: expected))
            }
            composition.naturalSize = CGSize(width: film.resolution.width, height: film.resolution.height)
            return
        }

        let asset = AVURLAsset(url: url)
        guard let source = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoEncoderError.missingVideoTrack(url)
        }
        let (sourceRange, naturalSize, transform) = try await (
            source.load(.timeRange), source.load(.naturalSize), source.load(.preferredTransform)
        )
        let picture = CMTimeRange(start: sourceRange.start, duration: CMTimeMinimum(sourceRange.duration, expected))
        try videoTrack.insertTimeRange(picture, of: source, at: .zero)
        videoTrack.preferredTransform = transform
        composition.naturalSize = naturalSize

        if let audio = try? await asset.loadTracks(withMediaType: .audio).first,
           let audioRange = try? await audio.load(.timeRange),
           let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let shared = CMTimeRangeGetIntersection(audioRange, otherRange: picture)
            if CMTimeCompare(shared.duration, .zero) > 0 {
                // Sound is a nicety: if it can't be added, the picture still plays.
                try? audioTrack.insertTimeRange(shared, of: audio, at: CMTimeSubtract(shared.start, picture.start))
            }
        }
    }

    /// Exports a list of shot `.mov` files concatenated back to back into a single delivery `.mov`
    /// (e.g. ProRes 422 HQ) preserving exact rational frame rate.
    public static func exportStitchedFilm(
        shotMovies: [URL],
        outputURL: URL,
        frameRate: RationalFrameRate,
        codec: VideoCodec = .proRes422HQ
    ) async throws {
        guard !shotMovies.isEmpty else {
            throw VideoEncoderError.emptyFrameList
        }

        // Load all tracks asynchronously before entering the synchronous reader/writer pipeline.
        var sources: [(asset: AVURLAsset, track: AVAssetTrack, url: URL)] = []
        var naturalSize = CGSize(width: 1920, height: 1080)
        for (idx, movieURL) in shotMovies.enumerated() {
            let asset = AVURLAsset(url: movieURL)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard let track = tracks.first else {
                throw VideoEncoderError.missingVideoTrack(movieURL)
            }
            if idx == 0 {
                naturalSize = try await track.load(.naturalSize)
            }
            sources.append((asset, track, movieURL))
        }

        let width = max(2, Int(naturalSize.width.rounded()))
        let height = max(2, Int(naturalSize.height.rounded()))

        try await Task.detached(priority: .userInitiated) {
            try await Self.exportStitchedFilmDetached(
                sources: sources,
                outputURL: outputURL,
                width: width,
                height: height,
                frameRate: frameRate,
                codec: codec
            )
        }.value
    }

    private static func exportStitchedFilmDetached(
        sources: [(asset: AVURLAsset, track: AVAssetTrack, url: URL)],
        outputURL: URL,
        width: Int,
        height: Int,
        frameRate: RationalFrameRate,
        codec: VideoCodec
    ) async throws {
        let movie = try MovieFileWriter(
            outputURL: outputURL,
            width: width,
            height: height,
            frameRate: frameRate,
            codec: codec,
            cannotAddInputMessage: "Cannot add stitched video input."
        )
        defer { movie.discardTemporaryFile() }

        var frameIndex = 0
        for source in sources {
            let reader: AVAssetReader
            do {
                reader = try AVAssetReader(asset: source.asset)
            } catch {
                throw VideoEncoderError.readerInitializationFailed(error.localizedDescription)
            }

            let readerSettings: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
            let readerOutput = AVAssetReaderTrackOutput(track: source.track, outputSettings: readerSettings)
            readerOutput.alwaysCopiesSampleData = false
            guard reader.canAdd(readerOutput) else {
                throw VideoEncoderError.readerInitializationFailed("Cannot add track output for \(source.url.lastPathComponent)")
            }
            reader.add(readerOutput)

            guard reader.startReading() else {
                throw VideoEncoderError.readerInitializationFailed(
                    reader.error?.localizedDescription ?? "Failed reading \(source.url.lastPathComponent)"
                )
            }

            while let sampleBuffer = readerOutput.copyNextSampleBuffer() {
                guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                    continue
                }
                try await movie.waitUntilReady()
                try movie.append(imageBuffer, frameIndex: frameIndex)
                frameIndex += 1
            }

            if reader.status == .failed {
                throw VideoEncoderError.exportFailed(
                    reader.error?.localizedDescription ?? "Reader failed on \(source.url.lastPathComponent)"
                )
            }
        }

        try await movie.finish(frameCount: frameIndex)
    }

    // MARK: - Synthetic Frame Helper (Deterministic Testing & Verification)

    /// Renders a deterministic solid-color PNG frame using CoreGraphics + ImageIO.
    public static func renderSyntheticPNGFrame(
        frameNumber: Int,
        width: Int,
        height: Int,
        rgb: (UInt8, UInt8, UInt8),
        outputURL: URL
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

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
            throw VideoEncoderError.graphicsContextCreationFailed
        }

        ctx.setFillColor(
            red: CGFloat(rgb.0) / 255.0,
            green: CGFloat(rgb.1) / 255.0,
            blue: CGFloat(rgb.2) / 255.0,
            alpha: 1.0
        )
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Add a small deterministic corner marker encoding frameNumber so frames remain visually distinct
        // while keeping the center area pure solid `rgb` for pixel verification.
        let markerWidth = max(4, min(width / 4, 8 + (abs(frameNumber) % 16) * 4))
        let markerHeight = max(4, min(height / 8, 12))
        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.9)
        ctx.fill(CGRect(x: 8, y: 8, width: markerWidth, height: markerHeight))

        guard let cgImage = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(
                  outputURL as CFURL,
                  UTType.png.identifier as CFString,
                  1,
                  nil
              )
        else {
            throw VideoEncoderError.pngDestinationFailed(outputURL)
        }

        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw VideoEncoderError.pngDestinationFailed(outputURL)
        }
    }

    // MARK: - Private AVFoundation Helpers

    fileprivate static func makeVideoOutputSettings(
        width: Int,
        height: Int,
        frameRate: RationalFrameRate,
        codec: VideoCodec
    ) -> [String: Any] {
        var settings: [String: Any] = [
            AVVideoCodecKey: codec.avCodecType,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]

        if codec == .h264 {
            // All-intra H.264 makes frame-accurate scrubbing instantaneous with zero B-frame lag.
            let bitrate = max(2_000_000, min(25_000_000, width * height * 6))
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoMaxKeyFrameIntervalKey: 1,
                AVVideoExpectedSourceFrameRateKey: frameRate.framesPerSecond,
            ]
        }

        return settings
    }

    private static func loadCGImage(from url: URL) throws -> CGImage {
        guard let image = ImageFileLoader.image(at: url) else {
            throw VideoEncoderError.unreadableImage(url)
        }
        return image
    }

    private static func makePixelBuffer(
        from image: CGImage,
        width: Int,
        height: Int,
        colorSpace: CGColorSpace,
        pool: CVPixelBufferPool?
    ) throws -> CVPixelBuffer {
        var bufferOut: CVPixelBuffer?
        let status: CVReturn
        if let pool {
            status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &bufferOut)
        } else {
            let attrs: [String: Any] = [
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            ]
            status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                attrs as CFDictionary,
                &bufferOut
            )
        }

        guard status == kCVReturnSuccess, let pixelBuffer = bufferOut else {
            throw VideoEncoderError.pixelBufferCreationFailed(status)
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw VideoEncoderError.graphicsContextCreationFailed
        }

        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixelBuffer
    }
}

// MARK: - Movie File Writer

/// The writer setup both encoders share: a hidden temp `.mov` next to the output, one BGRA video
/// input with exact rational frame times (`index * frameDuration`), a clean
/// `endSession(atSourceTime:)`, and a move into place once the file is complete.
private final class MovieFileWriter {
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let frameDuration: CMTime
    private let outputURL: URL
    private let tmpURL: URL

    init(
        outputURL: URL,
        width: Int,
        height: Int,
        frameRate: RationalFrameRate,
        codec: VideoCodec,
        cannotAddInputMessage: String
    ) throws {
        let parentDir = outputURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        self.outputURL = outputURL
        self.tmpURL = parentDir.appendingPathComponent(".\(outputURL.lastPathComponent).\(UUID().uuidString).tmp.mov")
        self.frameDuration = frameRate.frameDuration

        do {
            writer = try AVAssetWriter(outputURL: tmpURL, fileType: .mov)
        } catch {
            throw VideoEncoderError.writerInitializationFailed(error.localizedDescription)
        }
        writer.movieTimeScale = frameDuration.timescale

        input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: VideoEncoder.makeVideoOutputSettings(
                width: width,
                height: height,
                frameRate: frameRate,
                codec: codec
            )
        )
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = frameDuration.timescale

        let pixelAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: pixelAttributes
        )

        guard writer.canAdd(input) else {
            throw VideoEncoderError.writerInitializationFailed(cannotAddInputMessage)
        }
        writer.add(input)

        guard writer.startWriting() else {
            throw VideoEncoderError.writerInitializationFailed(
                writer.error?.localizedDescription ?? "Unknown startWriting error"
            )
        }
        writer.startSession(atSourceTime: .zero)
    }

    /// Waits (without polling) until the input takes another frame; gives up after 30 s.
    func waitUntilReady(timeout: TimeInterval = 30) async throws {
        guard !input.isReadyForMoreMediaData else { return }
        let gate = ResumeOnceGate()
        var observation: NSKeyValueObservation?
        defer { observation?.invalidate() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            gate.arm(continuation)
            observation = input.observe(\.isReadyForMoreMediaData, options: [.initial, .new]) { input, _ in
                if input.isReadyForMoreMediaData {
                    gate.resume(with: .success(()))
                }
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) {
                gate.resume(with: .failure(VideoEncoderError.writerInputNotReady))
            }
        }
    }

    func append(_ buffer: CVPixelBuffer, frameIndex: Int) throws {
        let pts = CMTime(value: Int64(frameIndex) * frameDuration.value, timescale: frameDuration.timescale)
        guard adaptor.append(buffer, withPresentationTime: pts) else {
            throw VideoEncoderError.appendFrameFailed(
                frameIndex,
                writer.error?.localizedDescription ?? "Unknown append error"
            )
        }
    }

    /// Ends the movie after `frameCount` frames and moves it over `outputURL`.
    func finish(frameCount: Int) async throws {
        input.markAsFinished()
        writer.endSession(
            atSourceTime: CMTime(value: Int64(frameCount) * frameDuration.value, timescale: frameDuration.timescale)
        )
        await writer.finishWriting()

        guard writer.status == .completed else {
            throw VideoEncoderError.finishWritingFailed(
                writer.error?.localizedDescription ?? "Writer status: \(writer.status.rawValue)"
            )
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: outputURL.path) {
            _ = try fm.replaceItemAt(outputURL, withItemAt: tmpURL)
        } else {
            try fm.moveItem(at: tmpURL, to: outputURL)
        }
    }

    func discardTemporaryFile() {
        let fm = FileManager.default
        if fm.fileExists(atPath: tmpURL.path) {
            try? fm.removeItem(at: tmpURL)
        }
    }
}

/// Resumes a continuation once, from whichever comes first (the KVO change or the timeout).
private final class ResumeOnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, any Error>?

    func arm(_ continuation: CheckedContinuation<Void, any Error>) {
        lock.withLock { self.continuation = continuation }
    }

    func resume(with result: Result<Void, any Error>) {
        let pending = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(with: result)
    }
}
