import Foundation

public struct QuestionOption: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var label: String
    public var imagePath: String?

    public init(id: String = UUID().uuidString, label: String, imagePath: String? = nil) {
        self.id = id
        self.label = label
        self.imagePath = imagePath
    }
}

public struct ClaudeQuestion: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var filmId: UUID
    public var question: String
    public var options: [QuestionOption]
    public var multi: Bool
    public var selectedOptionIds: [String]?
    public var answeredAt: Date?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        filmId: UUID,
        question: String,
        options: [QuestionOption],
        multi: Bool = false,
        selectedOptionIds: [String]? = nil,
        answeredAt: Date? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.filmId = filmId
        self.question = question
        self.options = options
        self.multi = multi
        self.selectedOptionIds = selectedOptionIds
        self.answeredAt = answeredAt
        self.createdAt = createdAt
    }

    public var isAnswered: Bool {
        answeredAt != nil
    }
}

public enum InboxEventKind: String, Codable, Equatable, Hashable, Sendable {
    case notesSent
    case questionAnswered
    case noteApproved
    case noteReopened
}

public struct InboxEvent: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var kind: InboxEventKind
    public var filmId: UUID
    public var noteIds: [UUID]
    public var questionId: UUID?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        kind: InboxEventKind,
        filmId: UUID,
        noteIds: [UUID] = [],
        questionId: UUID? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.filmId = filmId
        self.noteIds = noteIds
        self.questionId = questionId
        self.createdAt = createdAt
    }
}

public struct ChannelState: Codable, Equatable, Hashable, Sendable {
    public var inbox: [InboxEvent]
    public var questions: [ClaudeQuestion]
    public var lastDeliveredAt: Date?
    public var lastWaitEndedAt: Date?

    public init(
        inbox: [InboxEvent] = [],
        questions: [ClaudeQuestion] = [],
        lastDeliveredAt: Date? = nil,
        lastWaitEndedAt: Date? = nil
    ) {
        self.inbox = inbox
        self.questions = questions
        self.lastDeliveredAt = lastDeliveredAt
        self.lastWaitEndedAt = lastWaitEndedAt
    }
}

public enum ClaudeConnectionState: String, Codable, Equatable, Hashable, Sendable {
    case waiting
    case working
    case disconnected
}
