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

    public init(
        shotId: UUID,
        blendFrame: Int,
        filmFrame: Int,
        rangeEnd: Int? = nil,
        text: String,
        drawing: [DrawingShape] = [],
        madeOnRev: Int? = nil
    ) {
        self.shotId = shotId
        self.blendFrame = blendFrame
        self.filmFrame = filmFrame
        self.rangeEnd = rangeEnd
        self.text = text
        self.drawing = drawing
        self.madeOnRev = madeOnRev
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

    public init(
        hasEvents: Bool,
        filmId: UUID? = nil,
        events: [InboxEvent] = [],
        notes: [Note] = [],
        noteImagePaths: [String: CompositedNoteImages] = [:],
        questions: [ClaudeQuestion] = [],
        message: String? = nil
    ) {
        self.hasEvents = hasEvents
        self.filmId = filmId
        self.events = events
        self.notes = notes
        self.noteImagePaths = noteImagePaths
        self.questions = questions
        self.message = message
    }
}
