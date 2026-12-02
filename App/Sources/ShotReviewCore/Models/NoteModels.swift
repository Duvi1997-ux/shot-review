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
    /// Claude read a note that needs no change (praise, an FYI) and said thanks.
    case noted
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
    /// `true` for a note that came with a `.shotreview` folder from somewhere else (or was edited
    /// outside Shot Review): it is not sent or shown to Claude until Duvan confirms it (S1).
    /// Worked out by the hub every time notes are loaded; a stored value is never trusted.
    public var imported: Bool?
    /// `true` once `fixedInRev` was recorded from the preview render that shows the fix. Older
    /// builds stored the film revision at fix time instead, which is cleared on load (B8).
    public var fixedInRevRendered: Bool?
    /// Video films only: where this note's frame comes from in Blender (`[]` = unmapped frame).
    /// Resolved when the note is made and again while it is still unsent; nil on `.blend` films.
    public var videoSources: [VideoNoteSource]?
    /// Set on a sent note when a new frame map changed what its frame maps to, e.g.
    /// "Map changed — source is now ONER_final.blend f 422".
    public var mapNotice: String?
    /// A note carried to a newer version of the video is shown on that film's video at
    /// `shownOnVideoFrame` (the picture Duvan sees now), not on the film it was written on.
    public var shownOnFilmId: UUID?
    public var shownOnVideoFrame: Int?
    /// `true` for a note Shot Review wrote down from what Duvan said while the film played. Its text
    /// came from speech recognition, so a word may be misheard; he reviews it before sending.
    public var madeByVoice: Bool?
    /// When the note moved to the archive file. Only set on notes in `notes-archive.json`.
    public var archivedAt: Date?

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
        changedDatablocks: [String]? = nil,
        imported: Bool? = nil,
        fixedInRevRendered: Bool? = nil,
        videoSources: [VideoNoteSource]? = nil,
        mapNotice: String? = nil,
        shownOnFilmId: UUID? = nil,
        shownOnVideoFrame: Int? = nil,
        madeByVoice: Bool? = nil,
        archivedAt: Date? = nil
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
        self.imported = imported
        self.fixedInRevRendered = fixedInRevRendered
        self.videoSources = videoSources
        self.mapNotice = mapNotice
        self.shownOnFilmId = shownOnFilmId
        self.shownOnVideoFrame = shownOnVideoFrame
        self.madeByVoice = madeByVoice
        self.archivedAt = archivedAt
    }
}

// MARK: - Note State Rules Shared by the App

extension NoteStatus {
    /// Still being worked on by Duvan or Claude: draft, sent, working, reopened or a question.
    /// Drives the Open tab and the open-note counts.
    public var isOpen: Bool {
        switch self {
        case .draft, .sent, .working, .reopened, .question:
            true
        case .fixed, .approved, .wontfix, .noted:
            false
        }
    }

    /// Not sent to Claude yet: a draft, or a note Duvan reopened.
    public var isUnsent: Bool {
        self == .draft || self == .reopened
    }

    /// Statuses Claude has closed that Duvan can send back with Reopen (B18): a fix he doesn't
    /// accept, and a note Claude wrongly treated as needing no change (Noted) or won't fix.
    public var canBeReopened: Bool {
        switch self {
        case .fixed, .noted, .wontfix:
            true
        default:
            false
        }
    }
}

extension NoteStatus {
    /// Finished: Claude fixed it, Duvan approved it, or it needed no change or won't be done.
    public var isDone: Bool {
        switch self {
        case .fixed, .approved, .noted, .wontfix:
            true
        default:
            false
        }
    }

    /// Sent to Claude but unanswered; stuck if Claude isn't actually holding it.
    public var isStuckCandidate: Bool {
        switch self {
        case .sent, .working, .question:
            true
        default:
            false
        }
    }
}

extension Note {
    /// `true` for an imported note Duvan hasn't confirmed yet (S1).
    public var isUnconfirmedImport: Bool {
        imported == true
    }

    /// A note the next Send to Claude will deliver: a draft or reopened note of Duvan's own.
    /// Unconfirmed imports never count; the hub's `sendNotes` skips them too (S1).
    public var isAwaitingSend: Bool {
        status.isUnsent && !isUnconfirmedImport
    }

    /// A draft of Duvan's own: its text, drawing and range can still be changed in the app.
    public var canBeEdited: Bool {
        status == .draft && !isUnconfirmedImport
    }

    /// `true` for a note written down from Duvan's voice.
    public var isVoiceNote: Bool {
        madeByVoice == true
    }

    /// Whether Duvan can reopen this note from the app (B18).
    public var canBeReopened: Bool {
        status.canBeReopened && !isUnconfirmedImport
    }

    /// Whether this note can move to the archive. A sent note Claude is still holding stays.
    public func canBeArchived(heldByClaude: Bool) -> Bool {
        !isUnconfirmedImport && (status.isDone || (status.isStuckCandidate && !heldByClaude))
    }

    /// Reopen also covers a stuck note Claude isn't holding.
    public func canBeReopened(heldByClaude: Bool) -> Bool {
        canBeReopened || (status.isStuckCandidate && !heldByClaude && !isUnconfirmedImport)
    }
}
