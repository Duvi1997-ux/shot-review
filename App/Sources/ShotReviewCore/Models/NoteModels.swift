import Foundation

public enum NoteStatus: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case draft
    case sent
    case working
    case fixed
    case approved
    case reopened
    case question
    case wontfix
}

public enum DrawingShapeKind: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case pin
    case arrow
    case box
    case ellipse
    case pen
}

public enum DrawingColor: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case accent
    case white
    case red
}

public struct NormalizedPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct DrawingShape: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var kind: DrawingShapeKind
    public var points: [NormalizedPoint]
    public var color: DrawingColor

    public init(
        id: UUID = UUID(),
        kind: DrawingShapeKind,
        points: [NormalizedPoint],
        color: DrawingColor = .accent
    ) {
        self.id = id
        self.kind = kind
        self.points = points
        self.color = color
    }
}

public enum ReplyAuthor: String, Codable, Equatable, Hashable, Sendable {
    case claude
    case duvan
}

public struct NoteReply: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var from: ReplyAuthor
    public var text: String
    public var at: Date

    public init(id: UUID = UUID(), from: ReplyAuthor, text: String, at: Date = Date()) {
        self.id = id
        self.from = from
        self.text = text
        self.at = at
    }
}

public struct Note: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var shotId: UUID
    public var blendFrame: Int
    public var filmFrame: Int
    public var rangeEnd: Int?
    public var text: String
    public var drawing: [DrawingShape]
    public var status: NoteStatus
    public var madeOnRev: Int
    public var fixedInRev: Int?
    public var replies: [NoteReply]
    public var createdAt: Date
    public var sentAt: Date?
    public var fixedAt: Date?
    public var changedDatablocks: [String]?

    public init(
        id: UUID = UUID(),
        shotId: UUID,
        blendFrame: Int,
        filmFrame: Int,
        rangeEnd: Int? = nil,
        text: String,
        drawing: [DrawingShape] = [],
        status: NoteStatus = .draft,
        madeOnRev: Int = 1,
        fixedInRev: Int? = nil,
        replies: [NoteReply] = [],
        createdAt: Date = Date(),
        sentAt: Date? = nil,
        fixedAt: Date? = nil,
        changedDatablocks: [String]? = nil
    ) {
        self.id = id
        self.shotId = shotId
        self.blendFrame = blendFrame
        self.filmFrame = filmFrame
        self.rangeEnd = rangeEnd
        self.text = text
        self.drawing = drawing
        self.status = status
        self.madeOnRev = madeOnRev
        self.fixedInRev = fixedInRev
        self.replies = replies
        self.createdAt = createdAt
        self.sentAt = sentAt
        self.fixedAt = fixedAt
        self.changedDatablocks = changedDatablocks
    }
}
