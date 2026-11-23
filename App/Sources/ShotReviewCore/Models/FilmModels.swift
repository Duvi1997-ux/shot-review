import CoreMedia
import Foundation

// MARK: - Rational Frame Rate

public struct RationalFrameRate: Codable, Equatable, Hashable, Sendable {
    public var fps: Int
    public var fpsBase: Double

    public init(fps: Int = 24, fpsBase: Double = 1.001) {
        self.fps = max(1, fps)
        self.fpsBase = fpsBase > 0 ? fpsBase : 1.0
    }

    public static let ntsc23976 = RationalFrameRate(fps: 24, fpsBase: 1.001)
    public static let film24 = RationalFrameRate(fps: 24, fpsBase: 1.0)
    public static let ntsc2997 = RationalFrameRate(fps: 30, fpsBase: 1.001)
    public static let video30 = RationalFrameRate(fps: 30, fpsBase: 1.0)

    public var framesPerSecond: Double {
        Double(fps) / fpsBase
    }

    /// Exact rational frame duration as a `CMTime` (e.g. `24 / 1.001` -> `1001/24000`).
    public var frameDuration: CMTime {
        let safeFPS = Int64(max(1, fps))

        if abs(fpsBase - 1.0) < 1e-9 {
            return CMTime(value: 1, timescale: CMTimeScale(safeFPS))
        }
        if abs(fpsBase - 1.001) < 1e-6 {
            let num: Int64 = 1001
            let den: Int64 = safeFPS * 1000
            let g = Self.gcd(num, den)
            return CMTime(value: num / g, timescale: CMTimeScale(den / g))
        }

        // Find smallest power-of-10 scale up to 10_000 where fpsBase * scale is nearly integral.
        var chosenScale: Int64 = 1000
        for scale in [Int64(1), 10, 100, 1000, 10_000] {
            let scaled = fpsBase * Double(scale)
            if abs(scaled - scaled.rounded()) < 1e-5 {
                chosenScale = scale
                break
            }
        }

        let rawNum = max(Int64(1), Int64((fpsBase * Double(chosenScale)).rounded()))
        let rawDen = max(Int64(1), safeFPS * chosenScale)
        let g = Self.gcd(rawNum, rawDen)
        var num = rawNum / g
        var den = rawDen / g

        while den > Int64(CMTimeScale.max) {
            num = max(1, num / 2)
            den = max(1, den / 2)
        }

        return CMTime(value: num, timescale: CMTimeScale(den))
    }

    public func time(forFrameIndex frameIndex: Int) -> CMTime {
        let duration = frameDuration
        return CMTime(value: duration.value * Int64(frameIndex), timescale: duration.timescale)
    }

    /// Formats a 0-based frame offset as non-drop-frame SMPTE timecode `HH:MM:SS:FF`.
    public func smpteTimecode(forFrameIndex frameIndex: Int) -> String {
        let clamped = max(0, frameIndex)
        let nominal = max(1, fps)
        let frames = clamped % nominal
        let totalSeconds = clamped / nominal
        let seconds = totalSeconds % 60
        let totalMinutes = totalSeconds / 60
        let minutes = totalMinutes % 60
        let hours = totalMinutes / 60
        return String(format: "%02d:%02d:%02d:%02d", hours, minutes, seconds, frames)
    }

    public var displayLabel: String {
        if abs(fpsBase - 1.0) < 1e-6 {
            return "\(fps) fps"
        }
        let formattedFPS = String(format: "%.3f", framesPerSecond)
        let formattedBase = String(format: "%g", fpsBase)
        return "\(formattedFPS) (\(fps)/\(formattedBase))"
    }

    private static func gcd(_ a: Int64, _ b: Int64) -> Int64 {
        var x = abs(a)
        var y = abs(b)
        while y != 0 {
            let t = x % y
            x = y
            y = t
        }
        return max(1, x)
    }
}

// MARK: - Resolution & Preview Settings

public struct Resolution: Codable, Equatable, Hashable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int = 1920, height: Int = 1080) {
        self.width = max(1, width)
        self.height = max(1, height)
    }

    public var displayLabel: String {
        "\(width)×\(height)"
    }
}

public enum PreviewEngine: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case eevee
    case workbench
    case cycles

    public var blenderEngineID: String {
        switch self {
        case .eevee: "BLENDER_EEVEE"
        case .workbench: "BLENDER_WORKBENCH"
        case .cycles: "CYCLES"
        }
    }

    public var displayName: String {
        switch self {
        case .eevee: "EEVEE"
        case .workbench: "Workbench"
        case .cycles: "Cycles"
        }
    }
}

public struct PreviewSettings: Codable, Equatable, Hashable, Sendable {
    public var engine: PreviewEngine
    public var percent: Int
    public var samples: Int

    public init(engine: PreviewEngine = .eevee, percent: Int = 50, samples: Int = 16) {
        self.engine = engine
        self.percent = min(100, max(10, percent))
        self.samples = max(1, samples)
    }
}

// MARK: - Shot

public struct Shot: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var order: Int
    /// Path relative to the film's folder (e.g. `TestFilm.blend` or `S5_endcard.blend`).
    public var blendFile: String
    public var scene: String
    public var camera: String?
    public var frameStart: Int
    public var frameEnd: Int
    public var enabled: Bool
    public var previewRev: Int?
    public var finalRev: Int?
    public var dirtyPreview: Bool
    public var dirtyFinal: Bool
    public var dirtyReason: String?

    public init(
        id: UUID = UUID(),
        name: String,
        order: Int,
        blendFile: String,
        scene: String,
        camera: String? = nil,
        frameStart: Int,
        frameEnd: Int,
        enabled: Bool = true,
        previewRev: Int? = nil,
        finalRev: Int? = nil,
        dirtyPreview: Bool = true,
        dirtyFinal: Bool = true,
        dirtyReason: String? = nil
    ) {
        self.id = id
        self.name = name
        self.order = order
        self.blendFile = blendFile
        self.scene = scene
        self.camera = camera
        self.frameStart = frameStart
        self.frameEnd = max(frameStart, frameEnd)
        self.enabled = enabled
        self.previewRev = previewRev
        self.finalRev = finalRev
        self.dirtyPreview = dirtyPreview
        self.dirtyFinal = dirtyFinal
        self.dirtyReason = dirtyReason
    }

    public var frameCount: Int {
        max(0, frameEnd - frameStart + 1)
    }

    /// Changed since its last preview, or never previewed.
    public var needsPreview: Bool {
        dirtyPreview || previewRev == nil
    }

    /// Changed since its last final render, or never rendered as final.
    public var needsFinal: Bool {
        dirtyFinal || finalRev == nil
    }
}

// MARK: - Video Items

public enum FilmKind: String, Codable, Sendable {
    case blend
    case video
}

/// What Shot Review keeps about a film that is an exported video (not a `.blend`).
public struct VideoItemInfo: Codable, Equatable, Hashable, Sendable {
    public var info: VideoInfo
    public var map: VideoMap?
    public var warnings: [VideoMapWarning]
    public var previousFilmId: UUID?
    /// The video file changed since the notes were written (size, date or frame count differ).
    public var changedSinceNotes: Bool
    /// The video file is gone (moved, deleted or its drive is not mounted); the item stays in the library.
    public var missing: Bool

    public init(
        info: VideoInfo,
        map: VideoMap? = nil,
        warnings: [VideoMapWarning] = [],
        previousFilmId: UUID? = nil,
        changedSinceNotes: Bool = false,
        missing: Bool = false
    ) {
        self.info = info
        self.map = map
        self.warnings = warnings
        self.previousFilmId = previousFilmId
        self.changedSinceNotes = changedSinceNotes
        self.missing = missing
    }

    /// A map with no warnings, except informational ones such as `previousIgnored`.
    public var mappingVerified: Bool { map != nil && warnings.allSatisfy(\.isInformational) }
}

// MARK: - Film

public struct Film: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// For `.video` films this holds the video file's absolute path.
    public var mainBlendPath: String
    public var extraBlendFiles: [String]
    public var folder: String
    public var rendersFolder: String?
    public var fps: Int
    public var fpsBase: Double
    public var resolution: Resolution
    public var previewSettings: PreviewSettings
    public var renderWithUserAddons: Bool
    public var revision: Int
    public var shots: [Shot]
    public var pendingSharedDatablocks: [String]
    public var lastFinalFilmExportPath: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var kind: FilmKind
    public var video: VideoItemInfo?

    public var isVideo: Bool { kind == .video }

    public init(
        id: UUID = UUID(),
        name: String,
        mainBlendPath: String,
        extraBlendFiles: [String] = [],
        folder: String,
        rendersFolder: String? = nil,
        fps: Int = 24,
        fpsBase: Double = 1.001,
        resolution: Resolution = Resolution(),
        previewSettings: PreviewSettings = PreviewSettings(),
        renderWithUserAddons: Bool = false,
        revision: Int = 1,
        shots: [Shot] = [],
        pendingSharedDatablocks: [String] = [],
        lastFinalFilmExportPath: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        kind: FilmKind = .blend,
        video: VideoItemInfo? = nil
    ) {
        self.kind = kind
        self.video = video
        self.id = id
        self.name = name
        self.mainBlendPath = mainBlendPath
        self.extraBlendFiles = extraBlendFiles
        self.folder = folder
        self.rendersFolder = rendersFolder
        self.fps = fps
        self.fpsBase = fpsBase
        self.resolution = resolution
        self.previewSettings = previewSettings
        self.renderWithUserAddons = renderWithUserAddons
        self.revision = revision
        self.shots = shots
        self.pendingSharedDatablocks = pendingSharedDatablocks
        self.lastFinalFilmExportPath = lastFinalFilmExportPath
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case mainBlendPath
        case extraBlendFiles
        case folder
        case rendersFolder
        case fps
        case fpsBase
        case resolution
        case previewSettings
        case renderWithUserAddons
        case revision
        case shots
        case pendingSharedDatablocks
        case lastFinalFilmExportPath
        case createdAt
        case updatedAt
        case kind
        case video
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.mainBlendPath = try c.decode(String.self, forKey: .mainBlendPath)
        self.extraBlendFiles = try c.decodeIfPresent([String].self, forKey: .extraBlendFiles) ?? []
        self.folder = try c.decode(String.self, forKey: .folder)
        self.rendersFolder = try c.decodeIfPresent(String.self, forKey: .rendersFolder)
        self.fps = try c.decode(Int.self, forKey: .fps)
        self.fpsBase = try c.decode(Double.self, forKey: .fpsBase)
        self.resolution = try c.decode(Resolution.self, forKey: .resolution)
        self.previewSettings = try c.decodeIfPresent(PreviewSettings.self, forKey: .previewSettings) ?? PreviewSettings()
        self.renderWithUserAddons = try c.decodeIfPresent(Bool.self, forKey: .renderWithUserAddons) ?? false
        self.revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 1
        self.shots = try c.decodeIfPresent([Shot].self, forKey: .shots) ?? []
        self.pendingSharedDatablocks = try c.decodeIfPresent([String].self, forKey: .pendingSharedDatablocks) ?? []
        self.lastFinalFilmExportPath = try c.decodeIfPresent(String.self, forKey: .lastFinalFilmExportPath)
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        self.kind = try c.decodeIfPresent(FilmKind.self, forKey: .kind) ?? .blend
        self.video = try c.decodeIfPresent(VideoItemInfo.self, forKey: .video)
    }

    public var frameRate: RationalFrameRate {
        RationalFrameRate(fps: fps, fpsBase: fpsBase)
    }

    public var enabledShots: [Shot] {
        shots.filter(\.enabled).sorted { $0.order < $1.order }
    }

    public var totalFrames: Int {
        enabledShots.reduce(0) { $0 + $1.frameCount }
    }

    /// Every enabled shot has a final render (there is at least one), so the full film can be assembled.
    public var canAssembleFinal: Bool {
        let enabled = enabledShots
        return !enabled.isEmpty && enabled.allSatisfy { $0.finalRev != nil }
    }

    /// Finds a film by id, main .blend path (as typed or with symlinks resolved), name,
    /// .blend file name, or file stem, in that order. Shared by the hub and the MCP transport.
    public static func match(_ identifier: String, in films: [Film]) -> Film? {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let uuid = UUID(uuidString: trimmed),
           let byId = films.first(where: { $0.id == uuid }) {
            return byId
        }

        let standardized = BridgeClient.normalizedPath(trimmed)
        if let byPath = films.first(where: { BridgeClient.normalizedPath($0.mainBlendPath) == standardized }) {
            return byPath
        }

        let resolved = BridgeClient.resolvedPath(trimmed)
        if let byResolved = films.first(where: { BridgeClient.resolvedPath($0.mainBlendPath) == resolved }) {
            return byResolved
        }

        let lower = trimmed.lowercased()
        if let byName = films.first(where: { $0.name.lowercased() == lower }) {
            return byName
        }

        let queryFilename = URL(fileURLWithPath: trimmed).lastPathComponent.lowercased()
        let queryStem = URL(fileURLWithPath: trimmed).deletingPathExtension().lastPathComponent.lowercased()

        if let byFilename = films.first(where: {
            URL(fileURLWithPath: $0.mainBlendPath).lastPathComponent.lowercased() == queryFilename
        }) {
            return byFilename
        }

        if let byStem = films.first(where: {
            URL(fileURLWithPath: $0.mainBlendPath).deletingPathExtension().lastPathComponent.lowercased() == queryStem
        }) {
            return byStem
        }

        return nil
    }
}

// MARK: - Film Library Index (`films.json`)

public struct FilmLibraryEntry: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var mainBlendPath: String
    public var lastOpenedAt: Date

    public init(id: UUID, name: String, mainBlendPath: String, lastOpenedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.mainBlendPath = mainBlendPath
        self.lastOpenedAt = lastOpenedAt
    }
}
