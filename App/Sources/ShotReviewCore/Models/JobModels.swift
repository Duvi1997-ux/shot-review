import Foundation

public enum RenderJobKind: String, Codable, Equatable, Hashable, Sendable {
    case preview
    case final
}

public enum RenderJobStatus: String, Codable, Equatable, Hashable, Sendable {
    case queued
    case running
    case completed
    case failed
    case cancelled
    case paused
}

public enum RenderPriority: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case normal
    case background

    public var displayName: String {
        switch self {
        case .normal: "Normal"
        case .background: "Background"
        }
    }
}

/// Where a render job runs.
public enum RenderTarget: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case thisMac = "this-mac"
    case renderPC = "render-pc"

    public var displayName: String {
        switch self {
        case .thisMac: "This Mac"
        case .renderPC: "Render PC"
        }
    }
}

/// The texts a running job's `stage` can show (the views and VoiceOver read them as they are).
public enum RenderStage {
    public static let reconnecting = "Reconnecting…"
    public static let waitingInLine = "Waiting in line on the render PC"
    public static let starting = "Starting on the render PC"
    public static let copyingFrames = "Copying frames"
    public static let waitingForDrive = "Waiting for the project drive to reconnect"

    public static func sendingScene(percent: Int) -> String {
        "Sending scene \(percent)%"
    }
}

public struct RenderJob: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var filmId: UUID
    public var shotId: UUID
    public var shotName: String
    public var kind: RenderJobKind
    public var revision: Int
    public var status: RenderJobStatus
    public var priority: RenderPriority
    public var totalFrames: Int
    public var completedFrames: Int
    public var currentFrame: Int?
    public var etaSeconds: Double?
    public var startedAt: Date?
    public var finishedAt: Date?
    public var errorMessage: String?
    public var outputMovPath: String?
    public var finalExportPath: String?
    public var snapshotPath: String?
    public var logPath: String?
    public var createdAt: Date
    /// Stored under the JSON key `renderedOn`; jobs saved before the render PC existed decode as `.thisMac`.
    public var target: RenderTarget
    public var remoteJobId: String?
    public var remoteAttempt: Int
    public var stage: String?
    public var notice: String?
    /// Text from the render PC's own log when a job failed there (at most 300 characters, one line). It
    /// comes from outside this Mac: shown to the user as it is, never acted on.
    public var renderPCLogExcerpt: String?

    private enum CodingKeys: String, CodingKey {
        case id, filmId, shotId, shotName, kind, revision, status, priority, totalFrames, completedFrames
        case currentFrame, etaSeconds, startedAt, finishedAt, errorMessage, outputMovPath, finalExportPath
        case snapshotPath, logPath, createdAt
        case target = "renderedOn"
        case remoteJobId, remoteAttempt, stage, notice, renderPCLogExcerpt
    }

    static let renderPCLogExcerptLimit = 300

    /// `text` as a job keeps it: control characters removed, line breaks turned into " | ", at most 300
    /// characters; nil when nothing is left.
    public static func renderPCLogExcerpt(from text: String) -> String? {
        let lines = text.components(separatedBy: .newlines).map { line in
            String(String.UnicodeScalarView(line.unicodeScalars.compactMap { scalar -> Unicode.Scalar? in
                if scalar == "\t" { return " " }
                return CharacterSet.controlCharacters.contains(scalar) ? nil : scalar
            }))
            .split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        }
        let joined = lines.filter { !$0.isEmpty }.joined(separator: " | ")
        return joined.isEmpty ? nil : String(joined.prefix(renderPCLogExcerptLimit))
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        filmId = try c.decode(UUID.self, forKey: .filmId)
        shotId = try c.decode(UUID.self, forKey: .shotId)
        shotName = try c.decode(String.self, forKey: .shotName)
        kind = try c.decode(RenderJobKind.self, forKey: .kind)
        revision = try c.decode(Int.self, forKey: .revision)
        status = try c.decode(RenderJobStatus.self, forKey: .status)
        priority = try c.decode(RenderPriority.self, forKey: .priority)
        totalFrames = try c.decode(Int.self, forKey: .totalFrames)
        completedFrames = try c.decode(Int.self, forKey: .completedFrames)
        currentFrame = try c.decodeIfPresent(Int.self, forKey: .currentFrame)
        etaSeconds = try c.decodeIfPresent(Double.self, forKey: .etaSeconds)
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt)
        finishedAt = try c.decodeIfPresent(Date.self, forKey: .finishedAt)
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        outputMovPath = try c.decodeIfPresent(String.self, forKey: .outputMovPath)
        finalExportPath = try c.decodeIfPresent(String.self, forKey: .finalExportPath)
        snapshotPath = try c.decodeIfPresent(String.self, forKey: .snapshotPath)
        logPath = try c.decodeIfPresent(String.self, forKey: .logPath)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        target = try c.decodeIfPresent(RenderTarget.self, forKey: .target) ?? .thisMac
        remoteJobId = try c.decodeIfPresent(String.self, forKey: .remoteJobId)
        remoteAttempt = try c.decodeIfPresent(Int.self, forKey: .remoteAttempt) ?? 0
        stage = try c.decodeIfPresent(String.self, forKey: .stage)
        notice = try c.decodeIfPresent(String.self, forKey: .notice)
        renderPCLogExcerpt = try c.decodeIfPresent(String.self, forKey: .renderPCLogExcerpt)
    }

    public init(
        id: UUID = UUID(),
        filmId: UUID,
        shotId: UUID,
        shotName: String,
        kind: RenderJobKind,
        revision: Int,
        status: RenderJobStatus = .queued,
        priority: RenderPriority = .normal,
        totalFrames: Int,
        completedFrames: Int = 0,
        currentFrame: Int? = nil,
        etaSeconds: Double? = nil,
        startedAt: Date? = nil,
        finishedAt: Date? = nil,
        errorMessage: String? = nil,
        outputMovPath: String? = nil,
        finalExportPath: String? = nil,
        snapshotPath: String? = nil,
        logPath: String? = nil,
        createdAt: Date = Date(),
        target: RenderTarget = .thisMac,
        remoteJobId: String? = nil,
        remoteAttempt: Int = 0,
        stage: String? = nil,
        notice: String? = nil,
        renderPCLogExcerpt: String? = nil
    ) {
        self.id = id
        self.filmId = filmId
        self.shotId = shotId
        self.shotName = shotName
        self.kind = kind
        self.revision = revision
        self.status = status
        self.priority = priority
        self.totalFrames = max(0, totalFrames)
        self.completedFrames = max(0, completedFrames)
        self.currentFrame = currentFrame
        self.etaSeconds = etaSeconds
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.errorMessage = errorMessage
        self.outputMovPath = outputMovPath
        self.finalExportPath = finalExportPath
        self.snapshotPath = snapshotPath
        self.logPath = logPath
        self.createdAt = createdAt
        self.target = target
        self.remoteJobId = remoteJobId
        self.remoteAttempt = remoteAttempt
        self.stage = stage
        self.notice = notice
        self.renderPCLogExcerpt = renderPCLogExcerpt
    }

    public var progress: Double {
        guard totalFrames > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedFrames) / Double(totalFrames)))
    }
}
