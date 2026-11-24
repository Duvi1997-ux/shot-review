import Foundation

/// The frame map Claude writes next to an exported film video: which `.blend` (scene, camera, frame)
/// produced each stretch of the video. Video frames are 1-based; `blendFrame = blendStart + (videoFrame - videoStart)`.
public struct VideoMap: Codable, Equatable, Hashable, Sendable {
    public var version: Int
    public var video: String?
    public var previous: String?
    public var segments: [VideoMapSegment]

    public init(version: Int = 1, video: String? = nil, previous: String? = nil, segments: [VideoMapSegment]) {
        self.version = version
        self.video = video
        self.previous = previous
        self.segments = segments
    }

    private enum CodingKeys: String, CodingKey { case version, video, previous, segments }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        video = try c.decodeIfPresent(String.self, forKey: .video)
        previous = try c.decodeIfPresent(String.self, forKey: .previous)
        segments = try c.decodeIfPresent([VideoMapSegment].self, forKey: .segments) ?? []
    }
}

public struct VideoMapSegment: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var videoStart: Int
    public var videoEnd: Int
    public var sources: [VideoMapSource]

    public init(name: String, videoStart: Int, videoEnd: Int, sources: [VideoMapSource]) {
        self.name = name
        self.videoStart = videoStart
        self.videoEnd = videoEnd
        self.sources = sources
    }

    private enum CodingKeys: String, CodingKey { case name, videoStart, videoEnd, sources }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        videoStart = try c.decode(Int.self, forKey: .videoStart)
        videoEnd = try c.decode(Int.self, forKey: .videoEnd)
        var decoded = try c.decodeIfPresent([VideoMapSource].self, forKey: .sources) ?? []
        // A source without `blendStart` maps 1:1 from the segment start (and is flagged for a warning).
        for i in decoded.indices where decoded[i].blendStartMissing { decoded[i].blendStart = videoStart }
        sources = decoded
    }
}

public struct VideoMapSource: Codable, Equatable, Hashable, Sendable {
    public var label: String?
    public var blend: String
    public var scene: String?
    public var camera: String?
    public var blendStart: Int
    /// Normalized `[x, y, width, height]` of the picture, origin top-left (same space as `NormalizedPoint`).
    public var region: [Double]?
    /// `true` when the JSON had no `blendStart`; it then defaults to the segment's `videoStart`, and
    /// `blendStart` is left out again when the source is encoded.
    public var blendStartMissing: Bool = false

    public init(
        label: String? = nil,
        blend: String,
        scene: String? = nil,
        camera: String? = nil,
        blendStart: Int,
        region: [Double]? = nil
    ) {
        self.label = label
        self.blend = blend
        self.scene = scene
        self.camera = camera
        self.blendStart = blendStart
        self.region = region
    }

    private enum CodingKeys: String, CodingKey { case label, blend, scene, camera, blendStart, region }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        // A missing blend decodes as empty so validation can refuse it with a clear error.
        blend = try c.decodeIfPresent(String.self, forKey: .blend) ?? ""
        scene = try c.decodeIfPresent(String.self, forKey: .scene)
        camera = try c.decodeIfPresent(String.self, forKey: .camera)
        let start = try c.decodeIfPresent(Int.self, forKey: .blendStart)
        blendStart = start ?? 1
        blendStartMissing = start == nil
        region = try c.decodeIfPresent([Double].self, forKey: .region)
    }

    /// Leaves `blendStart` out when the map had none, so the warning survives every re-encode
    /// (MCP to the app's hub over HTTP, film.json, the sidecar) instead of turning the guess into a fact.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(label, forKey: .label)
        try c.encode(blend, forKey: .blend)
        try c.encodeIfPresent(scene, forKey: .scene)
        try c.encodeIfPresent(camera, forKey: .camera)
        if !blendStartMissing { try c.encode(blendStart, forKey: .blendStart) }
        try c.encodeIfPresent(region, forKey: .region)
    }
}

/// Reasons a map is refused outright.
public enum VideoMapError: Error, Equatable {
    case invalidJSON(String)
    case noSegments
    case segmentRangeInverted(String)
    case sourceMissingBlend(String)
}

extension VideoMapError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidJSON(let detail): "the map is not valid JSON of the expected shape (\(detail))"
        case .noSegments: "the map has no segments"
        case .segmentRangeInverted(let name): "segment \"\(name)\" starts after it ends"
        case .sourceMissingBlend(let name): "a source in segment \"\(name)\" has no blend path"
        }
    }
}

/// A soft problem with a map: the video still opens, marked "mapping unverified".
/// Codes: overlap, pastEnd, gap, relativeBlend, missingBlend, multiSourceWithoutRegion,
/// missingBlendStart, frameCountMismatch, unreadableSidecar, storedMapInvalid, foreignMap, previousIgnored.
public struct VideoMapWarning: Codable, Equatable, Hashable, Sendable {
    public var code: String
    public var message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    /// Codes that tell Claude something without making the frame mapping doubtful
    /// (a `previous` that could not be linked says nothing about this video's frames).
    static let informationalCodes: Set<String> = ["previousIgnored"]

    /// `true` for a warning that does not make the mapping unverified.
    public var isInformational: Bool { Self.informationalCodes.contains(code) }
}

public enum VideoMapValidator {
    /// Decodes a map and applies the hard checks (no segments, inverted range, source without blend).
    public static func parse(_ data: Data) throws(VideoMapError) -> VideoMap {
        let map: VideoMap
        do {
            map = try JSONDecoder().decode(VideoMap.self, from: data)
        } catch {
            throw .invalidJSON(describe(error))
        }
        try checkHardErrors(map)
        return map
    }

    /// Returns the map with segments sorted by `videoStart`, plus every soft problem found.
    public static func validate(
        _ map: VideoMap,
        videoFrameCount: Int,
        fileExists: (String) -> Bool
    ) throws(VideoMapError) -> (map: VideoMap, warnings: [VideoMapWarning]) {
        try checkHardErrors(map)
        var sorted = map
        sorted.segments.sort { $0.videoStart < $1.videoStart }
        var warnings: [VideoMapWarning] = []

        var previousEnd: Int?
        var previousName: String?
        for segment in sorted.segments {
            if let previousEnd, let previousName {
                if segment.videoStart <= previousEnd {
                    warnings.append(.init(code: "overlap", message: "\"\(previousName)\" and \"\(segment.name)\" overlap (frames \(segment.videoStart)–\(previousEnd))."))
                } else if segment.videoStart > previousEnd + 1 {
                    warnings.append(.init(code: "gap", message: "Frames \(previousEnd + 1)–\(segment.videoStart - 1) are not mapped."))
                }
            } else if segment.videoStart > 1 {
                warnings.append(.init(code: "gap", message: "Frames 1–\(segment.videoStart - 1) are not mapped."))
            }
            previousEnd = max(previousEnd ?? segment.videoEnd, segment.videoEnd)
            previousName = segment.name

            if segment.videoEnd > videoFrameCount {
                warnings.append(.init(code: "pastEnd", message: "\"\(segment.name)\" ends at frame \(segment.videoEnd) but the video has \(videoFrameCount) frames."))
            }
            if segment.sources.count > 1, segment.sources.contains(where: { $0.region == nil }) {
                warnings.append(.init(code: "multiSourceWithoutRegion", message: "\"\(segment.name)\" has several sources but not all have a region."))
            }
            for source in segment.sources {
                if source.blendStartMissing {
                    let who = source.label.map { "source \"\($0)\"" } ?? "source \(source.blend)"
                    warnings.append(.init(code: "missingBlendStart", message: "\"\(segment.name)\" \(who) has no blendStart; assumed \(segment.videoStart)."))
                }
                if !source.blend.hasPrefix("/") {
                    warnings.append(.init(code: "relativeBlend", message: "\"\(source.blend)\" in \"\(segment.name)\" is not an absolute path."))
                } else if !fileExists(source.blend) {
                    warnings.append(.init(code: "missingBlend", message: "\(source.blend) in \"\(segment.name)\" was not found."))
                }
            }
        }
        if let last = previousEnd, last < videoFrameCount {
            warnings.append(.init(code: "frameCountMismatch", message: "The map ends at frame \(last) but the video has \(videoFrameCount) frames."))
        }
        return (sorted, warnings)
    }

    /// A decoding failure in plain words ("segments[0].videoStart is missing"), never Swift's own dump.
    private static func describe(_ error: any Error) -> String {
        func path(_ context: DecodingError.Context, adding key: (any CodingKey)? = nil) -> String {
            var text = ""
            for key in context.codingPath + [key].compactMap({ $0 }) {
                if let index = key.intValue {
                    text += "[\(index)]"
                } else {
                    text += text.isEmpty ? key.stringValue : ".\(key.stringValue)"
                }
            }
            return text.isEmpty ? "the map" : text
        }
        guard let error = error as? DecodingError else { return error.localizedDescription }
        switch error {
        case .keyNotFound(let key, let context): return "\(path(context, adding: key)) is missing"
        case .valueNotFound(_, let context): return "\(path(context)) is empty"
        case .typeMismatch(_, let context): return "\(path(context)) has the wrong kind of value"
        case .dataCorrupted(let context):
            return context.codingPath.isEmpty ? "it could not be read as JSON" : "\(path(context)) could not be read"
        @unknown default: return "it could not be read"
        }
    }

    private static func checkHardErrors(_ map: VideoMap) throws(VideoMapError) {
        guard !map.segments.isEmpty else { throw .noSegments }
        for segment in map.segments {
            if segment.videoStart > segment.videoEnd { throw .segmentRangeInverted(segment.name) }
            if segment.sources.contains(where: { $0.blend.isEmpty }) { throw .sourceMissingBlend(segment.name) }
        }
    }
}
