import Foundation

// MARK: - Note, Channel, Question & Wait DTOs

public struct CreateNoteRequest: Codable, Equatable, Sendable {
    public var shotId: UUID
    public var blendFrame: Int
    public var filmFrame: Int
    public var rangeEnd: Int?
    public var text: String
    public var drawing: [DrawingShape]
    public var madeOnRev: Int?
    /// `true` for a note Shot Review wrote down from Duvan's voice.
    public var madeByVoice: Bool?

    public init(
        shotId: UUID,
        blendFrame: Int,
        filmFrame: Int,
        rangeEnd: Int? = nil,
        text: String,
        drawing: [DrawingShape] = [],
        madeOnRev: Int? = nil,
        madeByVoice: Bool? = nil
    ) {
        self.madeByVoice = madeByVoice
        self.shotId = shotId
        self.blendFrame = blendFrame
        self.filmFrame = filmFrame
        self.rangeEnd = rangeEnd
        self.text = text
        self.drawing = drawing
        self.madeOnRev = madeOnRev
    }
}

public struct ArchiveNotesRequest: Codable, Equatable, Sendable {
    public var noteIds: [UUID]?
    /// `true` archives every done note of the film (fixed, approved, noted or won't fix).
    public var allDone: Bool?

    public init(noteIds: [UUID]? = nil, allDone: Bool? = nil) {
        self.noteIds = noteIds
        self.allDone = allDone
    }
}

public struct UnarchiveNotesRequest: Codable, Equatable, Sendable {
    public var noteIds: [UUID]

    public init(noteIds: [UUID]) {
        self.noteIds = noteIds
    }
}

public struct UpdateNoteRequest: Codable, Equatable, Sendable {
    public var text: String?
    public var drawing: [DrawingShape]?
    public var rangeEnd: Int?
    public var clearRangeEnd: Bool?
    public var status: NoteStatus?
    public var reply: String?
    public var shotsTouched: [String]?
    public var changedDatablocks: [String]?

    public init(
        text: String? = nil,
        drawing: [DrawingShape]? = nil,
        rangeEnd: Int? = nil,
        clearRangeEnd: Bool? = nil,
        status: NoteStatus? = nil,
        reply: String? = nil,
        shotsTouched: [String]? = nil,
        changedDatablocks: [String]? = nil
    ) {
        self.text = text
        self.drawing = drawing
        self.rangeEnd = rangeEnd
        self.clearRangeEnd = clearRangeEnd
        self.status = status
        self.reply = reply
        self.shotsTouched = shotsTouched
        self.changedDatablocks = changedDatablocks
    }
}

public struct SendNotesResponse: Codable, Equatable, Sendable {
    public let filmId: UUID
    public let sentNotes: [Note]
    /// Keyed by `note.id.uuidString`.
    public let imagePaths: [String: CompositedNoteImages]

    public init(
        filmId: UUID,
        sentNotes: [Note],
        imagePaths: [String: CompositedNoteImages]
    ) {
        self.filmId = filmId
        self.sentNotes = sentNotes
        self.imagePaths = imagePaths
    }
}

public struct AskQuestionRequest: Codable, Equatable, Sendable {
    public var question: String
    public var options: [QuestionOption]
    public var multi: Bool

    public init(question: String, options: [QuestionOption], multi: Bool = false) {
        self.question = question
        self.options = options
        self.multi = multi
    }
}

public struct AnswerQuestionRequest: Codable, Equatable, Sendable {
    public var selectedOptionIds: [String]

    public init(selectedOptionIds: [String]) {
        self.selectedOptionIds = selectedOptionIds
    }
}

public struct WaitResponse: Codable, Equatable, Sendable {
    public let hasEvents: Bool
    public let filmId: UUID?
    public let events: [InboxEvent]
    public let notes: [Note]
    /// Keyed by `note.id.uuidString`.
    public let noteImagePaths: [String: CompositedNoteImages]
    public let questions: [ClaudeQuestion]
    public let message: String?
    /// Set when the wait ended without events for good: `superseded` (a newer `shot_wait` from the
    /// same Claude session took over) or `cancelled`. The caller should stop waiting.
    public let endReason: String?
    /// Set when the response carries events. If the reply never reaches Claude (the call was
    /// cancelled, or Claude Code went away), `POST /api/wait/requeue` with this id puts the events
    /// back in the inbox for the next wait.
    public let deliveryId: UUID?
    /// Keyed by `note.id.uuidString`; nil when the film is a `.blend`.
    public let videoContext: [String: VideoNoteContext]?

    public init(
        hasEvents: Bool,
        filmId: UUID? = nil,
        events: [InboxEvent] = [],
        notes: [Note] = [],
        noteImagePaths: [String: CompositedNoteImages] = [:],
        questions: [ClaudeQuestion] = [],
        message: String? = nil,
        endReason: String? = nil,
        deliveryId: UUID? = nil,
        videoContext: [String: VideoNoteContext]? = nil
    ) {
        self.hasEvents = hasEvents
        self.filmId = filmId
        self.events = events
        self.notes = notes
        self.noteImagePaths = noteImagePaths
        self.questions = questions
        self.message = message
        self.endReason = endReason
        self.deliveryId = deliveryId
        self.videoContext = videoContext
    }

    public static let supersededMessage =
        "This shot_wait was replaced by a newer shot_wait call; nothing to do here."
    public static let cancelledMessage = "Wait cancelled."
}

/// Body of `POST /api/wait/requeue`.
public struct RequeueDeliveryRequest: Codable, Equatable, Sendable {
    public let deliveryId: UUID

    public init(deliveryId: UUID) {
        self.deliveryId = deliveryId
    }
}

/// Body of `POST /api/films/<id>/notes/confirm-imported`: `nil` confirms every imported note.
public struct ConfirmImportedNotesRequest: Codable, Equatable, Sendable {
    public let noteIds: [UUID]?

    public init(noteIds: [UUID]? = nil) {
        self.noteIds = noteIds
    }
}

/// Identifies one `shot_wait` call: `id` is the MCP server process (one per Claude session),
/// `seq` counts its calls, so a newer call can take over from one Claude moved to the background.
public struct WaitClient: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let seq: Int

    public init(id: String, seq: Int) {
        self.id = id
        self.seq = seq
    }
}
