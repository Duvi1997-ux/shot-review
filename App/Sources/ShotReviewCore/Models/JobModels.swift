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
        createdAt: Date = Date()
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
    }

    public var progress: Double {
        guard totalFrames > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedFrames) / Double(totalFrames)))
    }
}
