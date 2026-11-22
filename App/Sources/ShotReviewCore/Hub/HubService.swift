import Foundation
import os

// MARK: - Hub Events & DTOs

public enum HubEvent: Sendable {
    case started(HubDiscovery)
    case filmsChanged([Film])
    case filmUpdated(Film)
    case filmFocused(Film)
    case settingsChanged(AppSettings)
    case jobsChanged([RenderJob], waitingOnFinal: String?)
    case notesChanged(filmId: UUID)
    case channelChanged(filmId: UUID)
    case claudeStateChanged(filmId: UUID?, state: ClaudeConnectionState)
}

public struct PingResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let version: String
    public let pid: Int32

    public init(ok: Bool = true, version: String = ShotReviewInfo.version, pid: Int32 = ProcessInfo.processInfo.processIdentifier) {
        self.ok = ok
        self.version = version
        self.pid = pid
    }
}

public struct FilmSummary: Codable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let mainBlendPath: String
    public let shotCount: Int
    public let openNoteCount: Int

    public init(id: UUID, name: String, mainBlendPath: String, shotCount: Int, openNoteCount: Int) {
        self.id = id
        self.name = name
        self.mainBlendPath = mainBlendPath
        self.shotCount = shotCount
        self.openNoteCount = openNoteCount
    }
}

public struct QueueSummary: Codable, Equatable, Sendable {
    public let queued: Int
    public let running: Int
    public let completed: Int
    public let failed: Int

    public init(queued: Int, running: Int, completed: Int, failed: Int) {
        self.queued = queued
        self.running = running
        self.completed = completed
        self.failed = failed
    }
}

public struct HubStatusResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let version: String
    public let pid: Int32
    public let port: Int
    public let bridges: [BridgeRegistration]
    public let films: [FilmSummary]
    public let queue: QueueSummary

    public init(
        ok: Bool = true,
        version: String = ShotReviewInfo.version,
        pid: Int32 = ProcessInfo.processInfo.processIdentifier,
        port: Int,
        bridges: [BridgeRegistration],
        films: [FilmSummary],
        queue: QueueSummary
    ) {
        self.ok = ok
        self.version = version
        self.pid = pid
        self.port = port
        self.bridges = bridges
        self.films = films
        self.queue = queue
    }
}

public struct OpenFilmRequest: Codable, Equatable, Sendable {
    public let path: String

    public init(path: String) {
        self.path = path
    }
}

public struct AddBlendRequest: Codable, Equatable, Sendable {
    public let path: String

    public init(path: String) {
        self.path = path
    }
}

public struct RelinkFilmRequest: Codable, Equatable, Sendable {
    public let path: String

    public init(path: String) {
        self.path = path
    }
}

public struct QueuePreviewRequest: Codable, Equatable, Sendable {
    public var shots: [String]?

    public init(shots: [String]? = nil) {
        self.shots = shots
    }
}

public struct QueueRenderRequest: Codable, Equatable, Sendable {
    public var shots: [String]?
    public var all: Bool?

    public init(shots: [String]? = nil, all: Bool? = nil) {
        self.shots = shots
        self.all = all
    }
}

public struct PatchShotRequest: Codable, Equatable, Sendable {
    public var name: String?
    public var order: Int?
    public var enabled: Bool?
    public var dirtyPreview: Bool?
    public var dirtyFinal: Bool?
    public var dirtyReason: String?
    public var splitAtFrame: Int?

    public init(
        name: String? = nil,
        order: Int? = nil,
        enabled: Bool? = nil,
        dirtyPreview: Bool? = nil,
        dirtyFinal: Bool? = nil,
        dirtyReason: String? = nil,
        splitAtFrame: Int? = nil
    ) {
        self.name = name
        self.order = order
        self.enabled = enabled
        self.dirtyPreview = dirtyPreview
        self.dirtyFinal = dirtyFinal
        self.dirtyReason = dirtyReason
        self.splitAtFrame = splitAtFrame
    }
}

public struct PatchSettingsRequest: Codable, Equatable, Sendable {
    public var blenderPath: String?
    public var defaultPreviewSettings: PreviewSettings?
    public var previewPriority: RenderPriority?
    public var finalPriority: RenderPriority?

    public init(
        blenderPath: String? = nil,
        defaultPreviewSettings: PreviewSettings? = nil,
        previewPriority: RenderPriority? = nil,
        finalPriority: RenderPriority? = nil
    ) {
        self.blenderPath = blenderPath
        self.defaultPreviewSettings = defaultPreviewSettings
        self.previewPriority = previewPriority
        self.finalPriority = finalPriority
    }
}

public struct PatchFilmSettingsRequest: Codable, Equatable, Sendable {
    public var rendersFolder: String?
    public var clearRendersFolder: Bool?
    public var previewSettings: PreviewSettings?
    public var renderWithUserAddons: Bool?

    public init(
        rendersFolder: String? = nil,
        clearRendersFolder: Bool? = nil,
        previewSettings: PreviewSettings? = nil,
        renderWithUserAddons: Bool? = nil
    ) {
        self.rendersFolder = rendersFolder
        self.clearRendersFolder = clearRendersFolder
        self.previewSettings = previewSettings
        self.renderWithUserAddons = renderWithUserAddons
    }
}

public struct AssembleFinalFilmResponse: Codable, Equatable, Sendable {
    public let filmId: UUID
    public let outputPath: String
    public let shotCount: Int
    public let totalFrames: Int

    public init(filmId: UUID, outputPath: String, shotCount: Int, totalFrames: Int) {
        self.filmId = filmId
        self.outputPath = outputPath
        self.shotCount = shotCount
        self.totalFrames = totalFrames
    }
}

public struct FilmDetailResponse: Codable, Equatable, Sendable {
    public let film: Film
    public let noteCounts: [String: Int]
    public let claudeState: ClaudeConnectionState

    public init(film: Film, noteCounts: [String: Int], claudeState: ClaudeConnectionState) {
        self.film = film
        self.noteCounts = noteCounts
        self.claudeState = claudeState
    }
}

public enum HubServiceError: Error, LocalizedError, Sendable {
    case filmNotFound(UUID)
    case filmIdentifierNotFound(String)
    case shotNotFound(UUID)
    case shotIdentifierNotFound(String)
    case noteNotFound(UUID)
    case questionNotFound(UUID)
    case invalidBlendPath(String)
    case invalidSplitFrame(Int, Int, Int)
    case validationError(String)
    case bridgeUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .filmNotFound(let id):
            "Film not found: \(id.uuidString)"
        case .filmIdentifierNotFound(let identifier):
            "Film not found: \(identifier)"
        case .shotNotFound(let id):
            "Shot not found: \(id.uuidString)"
        case .shotIdentifierNotFound(let identifier):
            "Shot not found: \(identifier)"
        case .noteNotFound(let id):
            "Note not found: \(id.uuidString)"
        case .questionNotFound(let id):
            "Question not found: \(id.uuidString)"
        case .invalidBlendPath(let path):
            "Invalid or missing .blend file: \(path)"
        case .invalidSplitFrame(let frame, let start, let end):
            "Split frame \(frame) must be strictly greater than \(start) and less than or equal to \(end)."
        case .validationError(let message):
            message
        case .bridgeUnavailable(let message):
            message
        }
    }
}

// MARK: - Hub Service Actor

public actor HubService {
    private struct ActiveWaiter {
        let id: UUID
        let filmId: UUID?
        let continuation: CheckedContinuation<WaitResponse, Never>
        let timeoutTask: Task<Void, Never>
    }

    nonisolated public let paths: AppPaths
    public let renderQueue: RenderQueue
    private let store: FilmStore
    private let detector: any ShotDetecting
    private let bridgeClient: any BridgeCommunicating
    private let snapshotProvider: any SnapshotProviding
    private let renderExecutor: any RenderExecutor
    private let renderScriptURLOverride: URL?
    private let tokenBox: OSAllocatedUnfairLock<String>
    private let logger: RotatingLogger
    private let portRange: ClosedRange<UInt16>

    private var token: String = ""
    private var server: HTTPServer?
    private var discovery: HubDiscovery?

    private var films: [Film] = []
    private var notesByFilm: [UUID: [Note]] = [:]
    private var channelsByFilm: [UUID: ChannelState] = [:]
    private var settings: AppSettings = AppSettings()
    private var jobs: [RenderJob] = []
    private var waitingOnFinal: String?

    private var activeWaiters: [UUID: ActiveWaiter] = [:]
    private var lastWildcardWaitEndedAt: Date?
    private var graceExpiryTasks: [String: Task<Void, Never>] = [:]
    private var subscribers: [UUID: AsyncStream<HubEvent>.Continuation] = [:]

    public init(
        paths: AppPaths = .default,
        detector: any ShotDetecting = ShotDetector(),
        executor: any RenderExecutor = BlenderRenderExecutor(),
        snapshotProvider: (any SnapshotProviding)? = nil,
        bridgeClient: (any BridgeCommunicating)? = nil,
        renderScriptURLOverride: URL? = nil,
        portRange: ClosedRange<UInt16> = 7790...7799
    ) {
        self.paths = paths
        self.store = FilmStore(paths: paths)
        self.detector = detector
        self.renderExecutor = executor
        self.renderScriptURLOverride = renderScriptURLOverride
        let sharedTokenBox = OSAllocatedUnfairLock(initialState: "")
        self.tokenBox = sharedTokenBox
        let resolvedBridge: any BridgeCommunicating = bridgeClient ?? BridgeClient(
            paths: paths,
            tokenProvider: {
                let value = sharedTokenBox.withLock { $0 }
                return value.isEmpty ? nil : value
            }
        )
        self.bridgeClient = resolvedBridge
        let resolvedSnapshotProvider: any SnapshotProviding = snapshotProvider
            ?? (resolvedBridge as? (any SnapshotProviding))
            ?? BridgeSnapshotAdapter(bridgeClient: resolvedBridge)
        self.snapshotProvider = resolvedSnapshotProvider
        self.renderQueue = RenderQueue(
            paths: paths,
            executor: executor,
            snapshotProvider: resolvedSnapshotProvider,
            scriptURLOverride: renderScriptURLOverride
        )
        self.logger = RotatingLogger(logsDir: paths.logsDir)
        self.portRange = portRange
    }

    // MARK: - Lifecycle

    /// Loads persisted films, notes, channels, settings, and jobs without binding an HTTP socket.
    /// Useful for in-process MCP execution and headless testing inside strict sandboxes.
    public func loadStateWithoutHTTP(startRenderProcessing: Bool = true) async {
        loadPersistedState()
        let callbacks = makeRenderQueueCallbacks()
        await renderQueue.setCallbacks(callbacks)
        let loadedJobs = await renderQueue.loadPersistedJobs(startProcessing: startRenderProcessing)
        self.jobs = loadedJobs
        self.waitingOnFinal = await renderQueue.waitingOnFinalDescription
    }

    @discardableResult
    public func start() async throws -> HubDiscovery {
        if let existing = discovery {
            return existing
        }

        await loadStateWithoutHTTP(startRenderProcessing: true)

        let generatedToken = try HubAuth.generateToken()
        self.token = generatedToken
        tokenBox.withLock { $0 = generatedToken }

        let httpServer = HTTPServer(portRange: portRange) { [weak self] request in
            guard let self else {
                return .error(status: 503, message: "Hub shutting down")
            }
            return await self.handleHTTPRequest(request)
        }

        let boundPort = try await httpServer.start()
        self.server = httpServer

        let disc = HubDiscovery(
            port: boundPort,
            token: generatedToken,
            pid: ProcessInfo.processInfo.processIdentifier,
            version: ShotReviewInfo.version
        )
        try HubAuth.writeDiscovery(disc, to: paths.hubJSONURL)
        self.discovery = disc

        logger.log("Hub started on 127.0.0.1:\(boundPort) (pid \(disc.pid))")
        broadcast(.started(disc))
        broadcast(.filmsChanged(films))
        broadcast(.settingsChanged(settings))
        broadcast(.jobsChanged(jobs, waitingOnFinal: waitingOnFinal))
        return disc
    }

    private func makeRenderQueueCallbacks() -> RenderQueueCallbacks {
        RenderQueueCallbacks(
            resolveFilm: { [weak self] filmId in
                await self?.getFilm(id: filmId)
            },
            resolveSettings: { [weak self] in
                await self?.getSettings() ?? AppSettings()
            },
            onJobsUpdated: { [weak self] updatedJobs, waiting in
                await self?.handleRenderQueueUpdated(jobs: updatedJobs, waitingOnFinal: waiting)
            },
            onShotRendered: { [weak self] event in
                await self?.handleShotRendered(event)
            }
        )
    }

    public func stop() async {
        for (_, task) in graceExpiryTasks {
            task.cancel()
        }
        graceExpiryTasks.removeAll()

        let waiters = activeWaiters.values
        activeWaiters.removeAll()
        for waiter in waiters {
            waiter.timeoutTask.cancel()
            waiter.continuation.resume(
                returning: WaitResponse(
                    hasEvents: false,
                    filmId: waiter.filmId,
                    message: "Hub stopped."
                )
            )
        }

        await renderQueue.stop()
        server?.stop()
        server = nil
        HubAuth.removeDiscovery(at: paths.hubJSONURL)
        discovery = nil
        logger.log("Hub stopped")
        for (_, cont) in subscribers {
            cont.finish()
        }
        subscribers.removeAll()
    }

    // MARK: - Event Stream

    public func events() -> AsyncStream<HubEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            subscribers[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSubscriber(id) }
            }
        }
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }

    private func broadcast(_ event: HubEvent) {
        for continuation in subscribers.values {
            continuation.yield(event)
        }
    }

    // MARK: - Direct State Queries

    public func currentDiscovery() -> HubDiscovery? {
        discovery
    }

    public func getFilms() -> [Film] {
        films
    }

    public func getFilm(id: UUID) -> Film? {
        films.first { $0.id == id }
    }

    public func getSettings() -> AppSettings {
        settings
    }

    public func getNotes(filmId: UUID) -> [Note] {
        notesByFilm[filmId] ?? []
    }

    public func getChannel(filmId: UUID) -> ChannelState {
        channelsByFilm[filmId] ?? ChannelState()
    }

    public func claudeState(for filmId: UUID) -> ClaudeConnectionState {
        claudeConnectionState(for: filmId)
    }

    public func claudeConnectionState(for filmId: UUID?) -> ClaudeConnectionState {
        let now = Date()

        // 1. Active waiter matching this film (or wildcard).
        let hasActiveWaiter = activeWaiters.values.contains { waiter in
            guard let filmId else { return true }
            return waiter.filmId == nil || waiter.filmId == filmId
        }
        if hasActiveWaiter {
            return .waiting
        }

        // 2. Grace period (< 3 s since last wait ended) so the pill doesn't blink between polls.
        if let wildcardEnded = lastWildcardWaitEndedAt, now.timeIntervalSince(wildcardEnded) < 3.0 {
            return .waiting
        }
        if let filmId {
            if let waitEnded = channelsByFilm[filmId]?.lastWaitEndedAt,
               now.timeIntervalSince(waitEnded) < 3.0 {
                return .waiting
            }
        } else {
            for channel in channelsByFilm.values {
                if let waitEnded = channel.lastWaitEndedAt, now.timeIntervalSince(waitEnded) < 3.0 {
                    return .waiting
                }
            }
        }

        // 3. Working if events were delivered within the last 30 minutes.
        if let filmId {
            if let delivered = channelsByFilm[filmId]?.lastDeliveredAt,
               now.timeIntervalSince(delivered) < 1800.0 {
                return .working
            }
        } else {
            for channel in channelsByFilm.values {
                if let delivered = channel.lastDeliveredAt, now.timeIntervalSince(delivered) < 1800.0 {
                    return .working
                }
            }
        }

        return .disconnected
    }

    // MARK: - Notes, Questions, Inbox & Long-Poll Wait

    public func listNotes(filmId: UUID, status: NoteStatus? = nil) throws -> [Note] {
        guard films.contains(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        let all = notesByFilm[filmId] ?? []
        guard let status else { return all }
        return all.filter { $0.status == status }
    }

    public func createNote(
        filmId: UUID,
        shotId: UUID,
        blendFrame: Int,
        filmFrame: Int,
        rangeEnd: Int? = nil,
        text: String,
        drawing: [DrawingShape] = [],
        madeOnRev: Int? = nil
    ) throws -> Note {
        guard let film = films.first(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        guard let shot = film.shots.first(where: { $0.id == shotId }) else {
            throw HubServiceError.shotNotFound(shotId)
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && drawing.isEmpty {
            throw HubServiceError.validationError("A note must contain either text or a drawing annotation.")
        }

        let validRangeEnd: Int?
        if let rangeEnd, rangeEnd > blendFrame {
            validRangeEnd = rangeEnd
        } else {
            validRangeEnd = nil
        }

        let resolvedRev = madeOnRev ?? shot.previewRev ?? film.revision
        let note = Note(
            shotId: shotId,
            blendFrame: blendFrame,
            filmFrame: max(0, filmFrame),
            rangeEnd: validRangeEnd,
            text: trimmed,
            drawing: drawing,
            status: .draft,
            madeOnRev: resolvedRev
        )

        var notes = notesByFilm[filmId] ?? []
        notes.append(note)
        notesByFilm[filmId] = notes
        try store.saveNotes(notes, mainBlendPath: film.mainBlendPath)
        broadcast(.notesChanged(filmId: filmId))
        logger.log("Created draft note \(note.id.uuidString) on '\(film.name)' (\(shot.name) f \(blendFrame))", category: "notes")
        return note
    }

    public func updateNote(
        filmId: UUID? = nil,
        noteId: UUID,
        request: UpdateNoteRequest
    ) throws -> Note {
        let located = try locateNote(filmId: filmId, noteId: noteId)
        let filmIndex = located.filmIndex
        let noteIndex = located.noteIndex
        var film = films[filmIndex]
        var notes = notesByFilm[film.id] ?? []
        var note = notes[noteIndex]

        if let newText = request.text {
            note.text = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let newDrawing = request.drawing {
            note.drawing = newDrawing
        }
        if request.clearRangeEnd == true {
            note.rangeEnd = nil
        } else if let newRangeEnd = request.rangeEnd {
            note.rangeEnd = newRangeEnd > note.blendFrame ? newRangeEnd : nil
        }

        let trimmedReply = request.reply?.trimmingCharacters(in: .whitespacesAndNewlines)
        var filmDidChange = false
        var shouldWakeWaiters = false

        if let newStatus = request.status {
            switch newStatus {
            case .working:
                note.status = .working
                if let reply = trimmedReply, !reply.isEmpty {
                    note.replies.append(NoteReply(from: .claude, text: reply))
                }

            case .fixed:
                guard let reply = trimmedReply, !reply.isEmpty else {
                    throw HubServiceError.validationError("Marking a note fixed requires a non-empty reply.")
                }
                note.replies.append(NoteReply(from: .claude, text: reply))
                note.status = .fixed
                note.fixedAt = Date()
                note.fixedInRev = film.revision

                if let datablocks = request.changedDatablocks, !datablocks.isEmpty {
                    var merged = note.changedDatablocks ?? []
                    for block in datablocks where !merged.contains(block) {
                        merged.append(block)
                    }
                    note.changedDatablocks = merged
                }

                let touchedShotIds = resolveTouchedShotIds(in: film, requested: request.shotsTouched, defaultShotId: note.shotId)
                let summarySource = note.text.isEmpty ? "note" : note.text
                let summary = summarySource.count > 60
                    ? String(summarySource.prefix(57)) + "…"
                    : summarySource
                let reason = "Fixed: \(summary)"

                for idx in film.shots.indices where touchedShotIds.contains(film.shots[idx].id) {
                    film.shots[idx].dirtyPreview = true
                    film.shots[idx].dirtyFinal = true
                    film.shots[idx].dirtyReason = reason
                    filmDidChange = true
                }

            case .question, .wontfix:
                note.status = newStatus
                if let reply = trimmedReply, !reply.isEmpty {
                    note.replies.append(NoteReply(from: .claude, text: reply))
                }

            case .approved:
                note.status = .approved
                if let reply = trimmedReply, !reply.isEmpty {
                    note.replies.append(NoteReply(from: .duvan, text: reply))
                }
                var channel = channelsByFilm[film.id] ?? ChannelState()
                channel.inbox.append(InboxEvent(kind: .noteApproved, filmId: film.id, noteIds: [note.id]))
                channelsByFilm[film.id] = channel
                try store.saveChannel(channel, mainBlendPath: film.mainBlendPath)
                broadcast(.channelChanged(filmId: film.id))
                shouldWakeWaiters = true

            case .reopened:
                note.status = .reopened
                if let reply = trimmedReply, !reply.isEmpty {
                    note.replies.append(NoteReply(from: .duvan, text: reply))
                }

            case .draft, .sent:
                note.status = newStatus
                if newStatus == .sent && note.sentAt == nil {
                    note.sentAt = Date()
                }
            }
        } else if let reply = trimmedReply, !reply.isEmpty {
            note.replies.append(NoteReply(from: .duvan, text: reply))
        }

        notes[noteIndex] = note
        notesByFilm[film.id] = notes
        try store.saveNotes(notes, mainBlendPath: film.mainBlendPath)

        if filmDidChange {
            film.updatedAt = Date()
            try store.saveFilm(film)
            films[filmIndex] = film
            broadcast(.filmUpdated(film))
        }

        broadcast(.notesChanged(filmId: film.id))

        if shouldWakeWaiters {
            wakeWaiters(for: film.id)
        }

        return note
    }

    public func deleteNote(filmId: UUID, noteId: UUID) throws {
        guard let film = films.first(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        var notes = notesByFilm[filmId] ?? []
        guard let index = notes.firstIndex(where: { $0.id == noteId }) else {
            throw HubServiceError.noteNotFound(noteId)
        }
        guard notes[index].status == .draft else {
            throw HubServiceError.validationError("Only draft notes can be deleted.")
        }
        notes.remove(at: index)
        notesByFilm[filmId] = notes
        try store.saveNotes(notes, mainBlendPath: film.mainBlendPath)
        broadcast(.notesChanged(filmId: filmId))
    }

    public func sendNotes(filmId: UUID) async throws -> SendNotesResponse {
        guard let film = films.first(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }

        let currentNotes = notesByFilm[filmId] ?? []
        let pendingNotes = currentNotes.filter { $0.status == .draft || $0.status == .reopened }
        guard !pendingNotes.isEmpty else {
            return SendNotesResponse(filmId: filmId, sentNotes: [], imagePaths: [:])
        }

        // Composite frame PNGs for each note outside mutable actor state mutations.
        let shotsById = Dictionary(uniqueKeysWithValues: film.shots.map { ($0.id, $0) })
        var imagePaths: [String: CompositedNoteImages] = [:]
        for note in pendingNotes {
            let composited = try await NoteImageCompositor.composite(
                note: note,
                film: film,
                shot: shotsById[note.shotId]
            )
            imagePaths[note.id.uuidString] = composited
        }

        // Re-fetch latest film & notes after awaiting image compositing for actor reentrancy safety.
        guard let latestFilm = films.first(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        let pendingIdSet = Set(pendingNotes.map(\.id))
        let now = Date()
        var notes = notesByFilm[filmId] ?? []
        var sentNotes: [Note] = []
        var sentIds: [UUID] = []

        for idx in notes.indices {
            guard pendingIdSet.contains(notes[idx].id),
                  notes[idx].status == .draft || notes[idx].status == .reopened
            else {
                continue
            }
            notes[idx].status = .sent
            notes[idx].sentAt = now
            sentNotes.append(notes[idx])
            sentIds.append(notes[idx].id)
        }

        guard !sentIds.isEmpty else {
            return SendNotesResponse(filmId: filmId, sentNotes: [], imagePaths: [:])
        }

        notesByFilm[filmId] = notes
        try store.saveNotes(notes, mainBlendPath: latestFilm.mainBlendPath)

        var channel = channelsByFilm[filmId] ?? ChannelState()
        channel.inbox.append(InboxEvent(kind: .notesSent, filmId: filmId, noteIds: sentIds, createdAt: now))
        channelsByFilm[filmId] = channel
        try store.saveChannel(channel, mainBlendPath: latestFilm.mainBlendPath)

        logger.log("Sent \(sentIds.count) note(s) for '\(latestFilm.name)'", category: "notes")
        broadcast(.notesChanged(filmId: filmId))
        broadcast(.channelChanged(filmId: filmId))

        wakeWaiters(for: filmId)

        return SendNotesResponse(
            filmId: filmId,
            sentNotes: sentNotes,
            imagePaths: imagePaths
        )
    }

    public func askQuestion(
        filmId: UUID,
        question: String,
        options: [QuestionOption],
        multi: Bool = false
    ) throws -> ClaudeQuestion {
        guard let film = films.first(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw HubServiceError.validationError("Question text cannot be empty.")
        }
        guard !options.isEmpty else {
            throw HubServiceError.validationError("Question must provide at least one option.")
        }

        let q = ClaudeQuestion(
            filmId: filmId,
            question: trimmed,
            options: options,
            multi: multi
        )
        var channel = channelsByFilm[filmId] ?? ChannelState()
        channel.questions.append(q)
        channelsByFilm[filmId] = channel
        try store.saveChannel(channel, mainBlendPath: film.mainBlendPath)
        broadcast(.channelChanged(filmId: filmId))
        logger.log("Claude asked question '\(trimmed)' on '\(film.name)'", category: "channel")
        return q
    }

    public func answerQuestion(
        filmId: UUID,
        questionId: UUID,
        selectedOptionIds: [String]
    ) throws -> ClaudeQuestion {
        guard let film = films.first(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        var channel = channelsByFilm[filmId] ?? ChannelState()
        guard let qIndex = channel.questions.firstIndex(where: { $0.id == questionId }) else {
            throw HubServiceError.questionNotFound(questionId)
        }
        guard !selectedOptionIds.isEmpty else {
            throw HubServiceError.validationError("Please select at least one option.")
        }

        var q = channel.questions[qIndex]
        if !q.multi && selectedOptionIds.count > 1 {
            throw HubServiceError.validationError("This question accepts only a single selection.")
        }
        let validIds = Set(q.options.map(\.id))
        for optId in selectedOptionIds where !validIds.contains(optId) {
            throw HubServiceError.validationError("Unknown option id: \(optId)")
        }

        let now = Date()
        q.selectedOptionIds = selectedOptionIds
        q.answeredAt = now
        channel.questions[qIndex] = q
        channel.inbox.append(
            InboxEvent(kind: .questionAnswered, filmId: filmId, questionId: questionId, createdAt: now)
        )
        channelsByFilm[filmId] = channel
        try store.saveChannel(channel, mainBlendPath: film.mainBlendPath)
        broadcast(.channelChanged(filmId: filmId))
        logger.log("Answered question \(questionId.uuidString) on '\(film.name)'", category: "channel")

        wakeWaiters(for: filmId)
        return q
    }

    /// Long-poll wait endpoint for Claude (`shot_wait`). Clamps `seconds` to `1...100`.
    public func waitForEvents(filmId: UUID? = nil, seconds: Int = 90) async -> WaitResponse {
        let clampedSeconds = max(1, min(100, seconds))

        // Immediate delivery if pending inbox events already exist for a matching film.
        if let pendingFilmId = firstFilmWithPendingInbox(matching: filmId) {
            let response = drainInboxAndBuildWaitResponse(filmId: pendingFilmId, clearWildcardGrace: filmId == nil)
            broadcast(.claudeStateChanged(filmId: pendingFilmId, state: claudeConnectionState(for: pendingFilmId)))
            return response
        }

        let waiterId = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<WaitResponse, Never>) in
                let timeoutTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(clampedSeconds))
                    await self?.completeWaiterOnTimeout(waiterId: waiterId)
                }
                activeWaiters[waiterId] = ActiveWaiter(
                    id: waiterId,
                    filmId: filmId,
                    continuation: continuation,
                    timeoutTask: timeoutTask
                )
                broadcast(.claudeStateChanged(filmId: filmId, state: .waiting))
            }
        } onCancel: {
            Task { [weak self] in
                await self?.cancelWaiter(waiterId: waiterId)
            }
        }
    }

    // MARK: - Waiter & Note Helpers

    private func firstFilmWithPendingInbox(matching filmId: UUID?) -> UUID? {
        if let filmId {
            if let channel = channelsByFilm[filmId], !channel.inbox.isEmpty {
                return filmId
            }
            return nil
        }

        for film in films {
            if let channel = channelsByFilm[film.id], !channel.inbox.isEmpty {
                return film.id
            }
        }
        for (fid, channel) in channelsByFilm where !channel.inbox.isEmpty {
            return fid
        }
        return nil
    }

    private func wakeWaiters(for filmId: UUID) {
        let matchingIds = activeWaiters.values
            .filter { $0.filmId == nil || $0.filmId == filmId }
            .map(\.id)
        guard !matchingIds.isEmpty else { return }

        let hadWildcard = matchingIds.contains { activeWaiters[$0]?.filmId == nil }
        let response = drainInboxAndBuildWaitResponse(filmId: filmId, clearWildcardGrace: hadWildcard)

        var resumedWaiters: [ActiveWaiter] = []
        for id in matchingIds {
            if let waiter = activeWaiters.removeValue(forKey: id) {
                waiter.timeoutTask.cancel()
                resumedWaiters.append(waiter)
            }
        }

        let newState = claudeConnectionState(for: filmId)
        broadcast(.claudeStateChanged(filmId: filmId, state: newState))
        if hadWildcard {
            broadcast(.claudeStateChanged(filmId: nil, state: claudeConnectionState(for: nil)))
        }

        for waiter in resumedWaiters {
            waiter.continuation.resume(returning: response)
        }
    }

    private func drainInboxAndBuildWaitResponse(filmId: UUID, clearWildcardGrace: Bool) -> WaitResponse {
        var channel = channelsByFilm[filmId] ?? ChannelState()
        let events = channel.inbox
        channel.inbox = []
        let now = Date()
        channel.lastDeliveredAt = now
        channel.lastWaitEndedAt = nil
        if clearWildcardGrace {
            lastWildcardWaitEndedAt = nil
        }
        channelsByFilm[filmId] = channel

        let film = films.first { $0.id == filmId }
        if let film {
            try? store.saveChannel(channel, mainBlendPath: film.mainBlendPath)
        }

        // Collect all referenced note IDs plus any `.sent` notes so nothing is left behind.
        var referencedNoteIds = Set(events.flatMap(\.noteIds))
        var notes = notesByFilm[filmId] ?? []
        var notesMutated = false
        for idx in notes.indices {
            if notes[idx].status == .sent {
                referencedNoteIds.insert(notes[idx].id)
                notes[idx].status = .working
                notesMutated = true
            }
        }
        if notesMutated {
            notesByFilm[filmId] = notes
            if let film {
                try? store.saveNotes(notes, mainBlendPath: film.mainBlendPath)
            }
            broadcast(.notesChanged(filmId: filmId))
        }

        let deliveredNotes = notes.filter { referencedNoteIds.contains($0.id) }

        var imagePaths: [String: CompositedNoteImages] = [:]
        if let film {
            let fm = FileManager.default
            for note in deliveredNotes {
                let annotatedURL = AppPaths.noteCompositedPNGURL(forMainBlendPath: film.mainBlendPath, noteId: note.id)
                let cleanURL = AppPaths.noteCleanPNGURL(forMainBlendPath: film.mainBlendPath, noteId: note.id)
                if fm.fileExists(atPath: annotatedURL.path) || fm.fileExists(atPath: cleanURL.path) {
                    imagePaths[note.id.uuidString] = CompositedNoteImages(
                        noteId: note.id,
                        annotatedPath: annotatedURL.path,
                        cleanPath: cleanURL.path
                    )
                }
            }
        }

        let answeredQuestionIds = Set(events.compactMap(\.questionId))
        let questions = channel.questions.filter { answeredQuestionIds.contains($0.id) }

        broadcast(.channelChanged(filmId: filmId))

        return WaitResponse(
            hasEvents: true,
            filmId: filmId,
            events: events,
            notes: deliveredNotes,
            noteImagePaths: imagePaths,
            questions: questions,
            message: nil
        )
    }

    private func completeWaiterOnTimeout(waiterId: UUID) {
        guard let waiter = activeWaiters.removeValue(forKey: waiterId) else {
            return
        }
        let now = Date()
        if let fid = waiter.filmId {
            var channel = channelsByFilm[fid] ?? ChannelState()
            channel.lastWaitEndedAt = now
            channelsByFilm[fid] = channel
            if let film = films.first(where: { $0.id == fid }) {
                try? store.saveChannel(channel, mainBlendPath: film.mainBlendPath)
            }
        } else {
            lastWildcardWaitEndedAt = now
        }

        broadcast(.claudeStateChanged(filmId: waiter.filmId, state: claudeConnectionState(for: waiter.filmId)))
        scheduleGraceExpiryBroadcast(for: waiter.filmId)

        waiter.continuation.resume(
            returning: WaitResponse(
                hasEvents: false,
                filmId: waiter.filmId,
                message: "Nothing from Duvan yet; call shot_wait again."
            )
        )
    }

    private func cancelWaiter(waiterId: UUID) {
        guard let waiter = activeWaiters.removeValue(forKey: waiterId) else {
            return
        }
        waiter.timeoutTask.cancel()
        broadcast(.claudeStateChanged(filmId: waiter.filmId, state: claudeConnectionState(for: waiter.filmId)))
        waiter.continuation.resume(
            returning: WaitResponse(
                hasEvents: false,
                filmId: waiter.filmId,
                message: "Wait cancelled."
            )
        )
    }

    private func scheduleGraceExpiryBroadcast(for filmId: UUID?) {
        let key = filmId?.uuidString ?? "wildcard"
        graceExpiryTasks[key]?.cancel()
        graceExpiryTasks[key] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(3_150))
            guard !Task.isCancelled else { return }
            await self?.emitPostGraceClaudeState(filmId: filmId, key: key)
        }
    }

    private func emitPostGraceClaudeState(filmId: UUID?, key: String) {
        graceExpiryTasks.removeValue(forKey: key)
        broadcast(.claudeStateChanged(filmId: filmId, state: claudeConnectionState(for: filmId)))
    }

    private func locateNote(filmId: UUID?, noteId: UUID) throws -> (filmIndex: Int, noteIndex: Int) {
        if let filmId {
            guard let filmIndex = films.firstIndex(where: { $0.id == filmId }) else {
                throw HubServiceError.filmNotFound(filmId)
            }
            let notes = notesByFilm[filmId] ?? []
            guard let noteIndex = notes.firstIndex(where: { $0.id == noteId }) else {
                throw HubServiceError.noteNotFound(noteId)
            }
            return (filmIndex, noteIndex)
        }

        for (filmIndex, film) in films.enumerated() {
            let notes = notesByFilm[film.id] ?? []
            if let noteIndex = notes.firstIndex(where: { $0.id == noteId }) {
                return (filmIndex, noteIndex)
            }
        }
        throw HubServiceError.noteNotFound(noteId)
    }

    private func resolveTouchedShotIds(
        in film: Film,
        requested: [String]?,
        defaultShotId: UUID
    ) -> Set<UUID> {
        guard let requested, !requested.isEmpty else {
            return [defaultShotId]
        }
        var matched = Set<UUID>()
        for raw in requested {
            let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let uuid = UUID(uuidString: token), film.shots.contains(where: { $0.id == uuid }) {
                matched.insert(uuid)
            } else if let byName = film.shots.first(where: { $0.name.lowercased() == token.lowercased() }) {
                matched.insert(byName.id)
            }
        }
        return matched.isEmpty ? [defaultShotId] : matched
    }

    public func status() async -> HubStatusResponse {
        let summaries = films.map { film in
            FilmSummary(
                id: film.id,
                name: film.name,
                mainBlendPath: film.mainBlendPath,
                shotCount: film.shots.count,
                openNoteCount: openNoteCount(for: film.id)
            )
        }
        let queueSummary = await renderQueue.queueSummary()
        let bridges = await bridgeClient.listBridges()
        return HubStatusResponse(
            port: discovery?.port ?? 0,
            bridges: bridges,
            films: summaries,
            queue: queueSummary
        )
    }

    public func getFilmDetail(id: UUID) throws -> FilmDetailResponse {
        guard let film = getFilm(id: id) else {
            throw HubServiceError.filmNotFound(id)
        }
        return FilmDetailResponse(
            film: film,
            noteCounts: noteCounts(for: film.id),
            claudeState: claudeState(for: film.id)
        )
    }

    /// Resolves a film by UUID string, exact normalized `.blend` path (including symlink-resolved),
    /// film name, or filename/stem match.
    public func resolveFilm(_ identifier: String) -> Film? {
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

    private func resolveFilmId(from queryValue: String) -> UUID? {
        resolveFilm(queryValue)?.id
    }

    // MARK: - Blender Bridge Proxy

    public func bridgeScene(
        filmIdentifier: String? = nil,
        detail: String = "summary"
    ) async throws -> JSONValue {
        let bridge = try await resolveBridge(forFilmIdentifier: filmIdentifier)
        return try await bridgeClient.scene(bridge: bridge, detail: detail)
    }

    public func bridgeExec(
        code: String,
        label: String,
        noteId: UUID? = nil,
        filmIdentifier: String? = nil
    ) async throws -> BridgeExecResult {
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCode.isEmpty else {
            throw HubServiceError.validationError("Code cannot be empty.")
        }
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveLabel = trimmedLabel.isEmpty ? "Edit" : trimmedLabel

        if let forbidden = BridgeDatablockAnalyzer.forbiddenCall(in: code) {
            return BridgeExecResult(
                ok: false,
                error: "Refused unsafe Blender call '\(forbidden)' to protect Duvan's open session."
            )
        }

        // Determine target film from explicit identifier or noteId.
        var targetFilm: Film?
        if let filmIdentifier, !filmIdentifier.isEmpty {
            targetFilm = resolveFilm(filmIdentifier)
        }
        if targetFilm == nil, let noteId {
            if let located = try? locateNote(filmId: nil, noteId: noteId) {
                targetFilm = films[located.filmIndex]
            }
        }

        let bridge = try await resolveBridge(
            forFilmIdentifier: targetFilm?.mainBlendPath ?? filmIdentifier
        )

        if targetFilm == nil, !bridge.filepath.isEmpty {
            targetFilm = resolveFilm(bridge.filepath)
        }

        var result = try await bridgeClient.exec(bridge: bridge, code: code, label: effectiveLabel)
        let shared = BridgeDatablockAnalyzer.sharedDatablocks(from: result.changedDatablocks)
        result.sharedDatablocksChanged = shared

        // Mark shots dirty when their camera datablock changed, and record pending shared datablocks (SPEC §9).
        if let film = targetFilm,
           let filmIndex = films.firstIndex(where: { $0.id == film.id }),
           !result.changedDatablocks.isEmpty {
            var updatedFilm = films[filmIndex]
            var filmMutated = false
            var markedDirtyNames: [String] = []
            for idx in updatedFilm.shots.indices {
                guard let cam = updatedFilm.shots[idx].camera, !cam.isEmpty else { continue }
                let camChanged = result.changedDatablocks.contains {
                    BridgeDatablockAnalyzer.matchesCamera($0, cameraName: cam)
                }
                if camChanged {
                    updatedFilm.shots[idx].dirtyPreview = true
                    updatedFilm.shots[idx].dirtyFinal = true
                    updatedFilm.shots[idx].dirtyReason = "Camera edited: \(effectiveLabel)"
                    markedDirtyNames.append(updatedFilm.shots[idx].name)
                    filmMutated = true
                }
            }
            if !shared.isEmpty {
                for block in shared where !updatedFilm.pendingSharedDatablocks.contains(block) {
                    updatedFilm.pendingSharedDatablocks.append(block)
                    filmMutated = true
                }
            }
            if filmMutated {
                updatedFilm.updatedAt = Date()
                try store.saveFilm(updatedFilm)
                films[filmIndex] = updatedFilm
                result.shotsMarkedDirty = markedDirtyNames
                broadcast(.filmUpdated(updatedFilm))
                broadcast(.filmsChanged(films))
            }
        }

        // Append changed datablocks to the note when `noteId` is supplied.
        if let noteId, !result.changedDatablocks.isEmpty {
            if let located = try? locateNote(filmId: targetFilm?.id, noteId: noteId) {
                let noteFilm = films[located.filmIndex]
                var notes = notesByFilm[noteFilm.id] ?? []
                if notes.indices.contains(located.noteIndex) {
                    var note = notes[located.noteIndex]
                    var merged = note.changedDatablocks ?? []
                    for block in result.changedDatablocks where !merged.contains(block) {
                        merged.append(block)
                    }
                    note.changedDatablocks = merged
                    notes[located.noteIndex] = note
                    notesByFilm[noteFilm.id] = notes
                    try store.saveNotes(notes, mainBlendPath: noteFilm.mainBlendPath)
                    broadcast(.notesChanged(filmId: noteFilm.id))
                }
            }
        }

        logger.log("Executed bridge edit '\(effectiveLabel)' (ok=\(result.ok), datablocks=\(result.changedDatablocks.count))", category: "bridge")
        return result
    }

    public func bridgeLook(
        shotIdentifier: String,
        frame: Int? = nil,
        width: Int? = nil,
        filmIdentifier: String? = nil
    ) async throws -> BridgeLookResult {
        let (film, shot) = try resolveShot(identifier: shotIdentifier, filmIdentifier: filmIdentifier)
        let resolvedFrame = frame ?? (shot.frameStart + max(0, (shot.frameCount - 1) / 2))
        let resolvedWidth = max(160, min(3840, width ?? 1280))

        let looksDir = AppPaths.looksDir(forMainBlendPath: film.mainBlendPath)
        try FileManager.default.createDirectory(at: looksDir, withIntermediateDirectories: true)
        let outURL = AppPaths.lookPNGURL(
            forMainBlendPath: film.mainBlendPath,
            shotName: shot.name,
            frame: resolvedFrame
        )

        let shotBlendPath = FilmStore.absoluteBlendPath(shot.blendFile, inFolder: film.folder)

        // 1. Try connected live Blender Bridge first.
        var bridgeFailureReason: String?
        let matchedBridge: BridgeRegistration?
        if let exact = await bridgeClient.findBridge(forFilmPath: shotBlendPath) {
            matchedBridge = exact
        } else if let mainMatch = await bridgeClient.findBridge(forFilmPath: film.mainBlendPath) {
            matchedBridge = mainMatch
        } else {
            matchedBridge = await bridgeClient.findBridge(forFilmPath: nil)
        }

        if let bridge = matchedBridge {
            do {
                let lookRes = try await bridgeClient.look(
                    bridge: bridge,
                    camera: shot.camera,
                    frame: resolvedFrame,
                    width: resolvedWidth,
                    path: outURL.path
                )
                if lookRes.ok && FileManager.default.fileExists(atPath: lookRes.path) {
                    return BridgeLookResult(
                        ok: true,
                        path: lookRes.path,
                        shotId: shot.id,
                        shotName: shot.name,
                        camera: shot.camera,
                        frame: resolvedFrame,
                        width: resolvedWidth,
                        source: "bridge"
                    )
                }
                bridgeFailureReason = lookRes.error ?? "Bridge look did not produce an image."
            } catch {
                bridgeFailureReason = error.localizedDescription
            }
        }

        // 2. Fallback: single-frame EEVEE preview render via background Blender.
        do {
            let renderedPath = try await renderSingleLookFrame(
                film: film,
                shot: shot,
                blendPath: shotBlendPath,
                frame: resolvedFrame,
                width: resolvedWidth,
                destinationURL: outURL
            )
            return BridgeLookResult(
                ok: true,
                path: renderedPath,
                shotId: shot.id,
                shotName: shot.name,
                camera: shot.camera,
                frame: resolvedFrame,
                width: resolvedWidth,
                source: "fallback_render"
            )
        } catch {
            let reason: String
            if let bridgeFailureReason {
                reason = "Blender Bridge look failed (\(bridgeFailureReason)) and fallback render failed (\(error.localizedDescription))."
            } else {
                reason = "No Blender bridge connected and fallback look render failed (\(error.localizedDescription))."
            }
            throw HubServiceError.bridgeUnavailable(reason)
        }
    }

    public func bridgeSave(filmIdentifier: String? = nil) async throws -> BridgeSaveResult {
        let bridge = try await resolveBridge(forFilmIdentifier: filmIdentifier)
        return try await bridgeClient.save(bridge: bridge)
    }

    private func resolveBridge(forFilmIdentifier filmIdentifier: String?) async throws -> BridgeRegistration {
        if let filmIdentifier, !filmIdentifier.isEmpty {
            let targetPath: String
            if let film = resolveFilm(filmIdentifier) {
                targetPath = film.mainBlendPath
            } else {
                targetPath = filmIdentifier
            }
            if let bridge = await bridgeClient.findBridge(forFilmPath: targetPath) {
                return bridge
            }
            throw HubServiceError.bridgeUnavailable(
                "No Blender bridge connected for '\(filmIdentifier)'. Open the film in Blender with Shot Review Bridge enabled."
            )
        }

        if let sole = await bridgeClient.findBridge(forFilmPath: nil) {
            return sole
        }

        let allBridges = await bridgeClient.listBridges()
        if allBridges.isEmpty {
            throw HubServiceError.bridgeUnavailable(
                "No Blender bridge connected. Open the film in Blender with Shot Review Bridge enabled."
            )
        }
        throw HubServiceError.validationError(
            "Multiple Blender windows are connected (\(allBridges.count)). Specify 'film' to pick which one."
        )
    }

    private func resolveShot(
        identifier: String,
        filmIdentifier: String?
    ) throws -> (Film, Shot) {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw HubServiceError.shotIdentifierNotFound(identifier)
        }

        let candidateFilms: [Film]
        if let filmIdentifier, !filmIdentifier.isEmpty {
            guard let film = resolveFilm(filmIdentifier) else {
                throw HubServiceError.filmIdentifierNotFound(filmIdentifier)
            }
            candidateFilms = [film]
        } else {
            candidateFilms = films
        }

        if let uuid = UUID(uuidString: trimmed) {
            for film in candidateFilms {
                if let shot = film.shots.first(where: { $0.id == uuid }) {
                    return (film, shot)
                }
            }
        }

        let lower = trimmed.lowercased()
        for film in candidateFilms {
            if let shot = film.shots.first(where: { $0.name.lowercased() == lower }) {
                return (film, shot)
            }
        }

        throw HubServiceError.shotIdentifierNotFound(identifier)
    }

    private func renderSingleLookFrame(
        film: Film,
        shot: Shot,
        blendPath: String,
        frame: Int,
        width: Int,
        destinationURL: URL
    ) async throws -> String {
        let fm = FileManager.default
        guard fm.fileExists(atPath: blendPath) else {
            throw RenderQueueError.blendFileNotFound(blendPath)
        }
        guard let scriptURL = renderScriptURLOverride ?? AppPaths.scriptURL(named: "render_shot.py") else {
            throw RenderQueueError.renderScriptNotFound
        }

        let tmpDir = fm.temporaryDirectory.appendingPathComponent("shotreview-look-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        let baseWidth = max(1, film.resolution.width)
        let percent = max(10, min(100, Int((Double(width) / Double(baseWidth) * 100.0).rounded())))

        let job = RenderJob(
            filmId: film.id,
            shotId: shot.id,
            shotName: shot.name,
            kind: .preview,
            revision: film.revision,
            status: .running,
            priority: .normal,
            totalFrames: 1
        )
        let config = RenderExecutionConfig(
            mode: .preview,
            scene: shot.scene,
            camera: shot.camera,
            frameStart: frame,
            frameEnd: frame,
            outputDir: tmpDir.path,
            engine: .eevee,
            percent: percent,
            samples: min(16, film.previewSettings.samples),
            overrideSamples: nil
        )
        let logURL = tmpDir.appendingPathComponent("look.log")
        let req = RenderExecutionRequest(
            job: job,
            film: film,
            shot: shot,
            blendPath: blendPath,
            blenderPath: settings.blenderPath,
            scriptURL: scriptURL,
            useFactoryStartup: !film.renderWithUserAddons,
            priority: .normal,
            config: config,
            logURL: logURL
        )

        try await renderExecutor.execute(
            request: req,
            onStarted: { _ in },
            onOutputLine: { _ in }
        )

        let expectedPNG = tmpDir.appendingPathComponent(String(format: "%04d.png", max(0, frame)))
        let producedPNG: URL
        if fm.fileExists(atPath: expectedPNG.path) {
            producedPNG = expectedPNG
        } else if let first = (try? fm.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: nil))?
            .first(where: { $0.pathExtension.lowercased() == "png" }) {
            producedPNG = first
        } else {
            throw RenderQueueError.noFramesProduced(tmpDir.path)
        }

        let data = try Data(contentsOf: producedPNG)
        try AtomicStore.writeAtomic(data: data, to: destinationURL)
        return destinationURL.path
    }

    // MARK: - Film Operations

    /// Prefers live in-memory shot detection from a connected Blender Bridge matching `blendPath` (SPEC §8),
    /// falling back cleanly to background `Blender -b` detection when unavailable or empty.
    private func detectShotsForBlend(at blendPath: String) async throws -> DetectedFilmInfo {
        if let bridge = await bridgeClient.findBridge(forFilmPath: blendPath) {
            do {
                let liveInfo = try await bridgeClient.shots(bridge: bridge)
                if !liveInfo.shots.isEmpty {
                    logger.log(
                        "Detected \(liveInfo.shots.count) shot(s) via live Blender Bridge for '\(URL(fileURLWithPath: blendPath).lastPathComponent)'",
                        category: "bridge"
                    )
                    return liveInfo
                }
            } catch {
                logger.log(
                    "Live bridge shot detection failed for '\(URL(fileURLWithPath: blendPath).lastPathComponent)', falling back to Blender -b: \(error.localizedDescription)",
                    category: "bridge"
                )
            }
        }
        return try await detector.detect(blendPath: blendPath, blenderPath: settings.blenderPath)
    }

    public func openFilm(at rawPath: String, focusUI: Bool = true) async throws -> Film {
        let blendURL = URL(fileURLWithPath: rawPath).standardizedFileURL
        let standardizedPath = blendURL.path
        guard blendURL.pathExtension.lowercased() == "blend",
              FileManager.default.fileExists(atPath: standardizedPath)
        else {
            throw HubServiceError.invalidBlendPath(standardizedPath)
        }

        let folderPath = blendURL.deletingLastPathComponent().path
        let filmName = blendURL.deletingPathExtension().lastPathComponent
        let mainRelative = FilmStore.relativeBlendPath(standardizedPath, relativeToFolder: folderPath)

        // Check in-memory first, then on-disk `.shotreview/<stem>/film.json`.
        var existingFilm = films.first { $0.mainBlendPath == standardizedPath }
        if existingFilm == nil {
            existingFilm = try store.loadFilm(mainBlendPath: standardizedPath)
        }

        let detectedMain = try await detectShotsForBlend(at: standardizedPath)

        var detectedByFile: [(blendFile: String, shots: [DetectedShot])] = [
            (blendFile: mainRelative, shots: detectedMain.shots)
        ]

        let extraBlends = existingFilm?.extraBlendFiles ?? []
        for extraRel in extraBlends {
            let absExtra = FilmStore.absoluteBlendPath(extraRel, inFolder: folderPath)
            if FileManager.default.fileExists(atPath: absExtra) {
                let extraInfo = try await detectShotsForBlend(at: absExtra)
                detectedByFile.append((blendFile: extraRel, shots: extraInfo.shots))
            }
        }

        let now = Date()
        var film: Film
        if var prior = existingFilm {
            prior.fps = detectedMain.fps
            prior.fpsBase = detectedMain.fpsBase
            prior.resolution = Resolution(width: detectedMain.resolutionWidth, height: detectedMain.resolutionHeight)
            prior.shots = FilmStore.mergeDetectedShots(existing: prior.shots, detectedByFile: detectedByFile)
            prior.updatedAt = now
            film = prior
        } else {
            let shots = FilmStore.mergeDetectedShots(existing: [], detectedByFile: detectedByFile)
            film = Film(
                id: UUID(),
                name: filmName,
                mainBlendPath: standardizedPath,
                extraBlendFiles: [],
                folder: folderPath,
                rendersFolder: nil,
                fps: detectedMain.fps,
                fpsBase: detectedMain.fpsBase,
                resolution: Resolution(width: detectedMain.resolutionWidth, height: detectedMain.resolutionHeight),
                previewSettings: settings.defaultPreviewSettings,
                renderWithUserAddons: false,
                revision: 1,
                shots: shots,
                createdAt: now,
                updatedAt: now
            )
        }

        try store.saveFilm(film)
        upsertFilmInMemoryAndLibrary(film, openedAt: now)

        if notesByFilm[film.id] == nil {
            notesByFilm[film.id] = store.loadNotes(mainBlendPath: film.mainBlendPath)
        }
        if channelsByFilm[film.id] == nil {
            channelsByFilm[film.id] = store.loadChannel(mainBlendPath: film.mainBlendPath)
        }

        logger.log("Opened film '\(film.name)' (\(film.shots.count) shots, strategy=\(detectedMain.strategy))")
        broadcast(.filmsChanged(films))
        if focusUI {
            broadcast(.filmFocused(film))
        }
        return film
    }

    /// Relinks a film whose main `.blend` file was moved or renamed on disk (SPEC §7).
    /// Updates `mainBlendPath`, `folder`, `name`, and `films.json`, moves `.shotreview/<stem>/`
    /// along with it, rebases extra `.blend` paths onto the new folder, and re-saves `film.json`,
    /// `notes.json`, and `channel.json` preserving all shots and notes.
    ///
    /// Safety: refuses a `.blend` that another film already uses, refuses to merge into an existing
    /// data folder, throws (changing nothing) if the data folder cannot be moved, and moves the data
    /// folder back if saving fails afterwards.
    @discardableResult
    public func relinkFilm(filmId: UUID, newBlendPath: String) throws -> Film {
        guard let index = films.firstIndex(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }

        let fm = FileManager.default
        let newURL = URL(fileURLWithPath: newBlendPath).standardizedFileURL
        let newPath = newURL.path
        guard newURL.pathExtension.lowercased() == "blend",
              fm.fileExists(atPath: newPath)
        else {
            throw HubServiceError.invalidBlendPath(newPath)
        }

        var film = films[index]
        let oldMainBlendPath = film.mainBlendPath
        let oldFolder = film.folder
        let oldMainRel = FilmStore.relativeBlendPath(oldMainBlendPath, relativeToFolder: oldFolder)
        let oldDataDir = AppPaths.filmDataDir(forMainBlendPath: oldMainBlendPath).standardizedFileURL
        let isSamePath = URL(fileURLWithPath: oldMainBlendPath).standardizedFileURL.path == newPath

        let newFolder = newURL.deletingLastPathComponent().path
        let newName = newURL.deletingPathExtension().lastPathComponent
        let newMainRel = FilmStore.relativeBlendPath(newPath, relativeToFolder: newFolder)
        let newDataDir = AppPaths.filmDataDir(forMainBlendPath: newPath).standardizedFileURL

        // 1. Refuse a .blend that already belongs to another film (open, or with its own film.json).
        if !isSamePath {
            if let other = films.first(where: {
                $0.id != filmId && URL(fileURLWithPath: $0.mainBlendPath).standardizedFileURL.path == newPath
            }) {
                throw HubServiceError.validationError(
                    "\(newURL.lastPathComponent) is already open as the film \"\(other.name)\". Choose a different .blend file."
                )
            }
            if let existing = try? store.loadFilm(mainBlendPath: newPath), existing.id != filmId {
                throw HubServiceError.validationError(
                    "\(newURL.lastPathComponent) already has its own Shot Review film (\"\(existing.name)\"). Choose a different .blend file."
                )
            }
        }

        // 2. Move `.shotreview/<oldStem>/` (previews, finals, note images, snapshots) next to the new file.
        //    Never merge into an existing folder, and fail before changing anything if the move fails.
        var movedDataDir = false
        if oldDataDir != newDataDir, fm.fileExists(atPath: oldDataDir.path) {
            if fm.fileExists(atPath: newDataDir.path) {
                let contents = (try? fm.contentsOfDirectory(atPath: newDataDir.path)) ?? []
                guard contents.isEmpty else {
                    throw HubServiceError.validationError(
                        "A Shot Review data folder already exists at \(newDataDir.path). Move or rename it, then relink again."
                    )
                }
                try fm.removeItem(at: newDataDir)
            }
            do {
                try fm.createDirectory(at: newDataDir.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: oldDataDir, to: newDataDir)
                movedDataDir = true
            } catch {
                throw HubServiceError.validationError(
                    "Could not move the film's Shot Review data from \(oldDataDir.path) to \(newDataDir.path): \(error.localizedDescription). Nothing was changed."
                )
            }
        }

        // 3. Rebase blend paths onto the new folder while keeping all UUIDs, names, and revisions intact.
        func rebasedBlendPath(_ stored: String) -> String {
            if stored == oldMainRel || stored == oldMainBlendPath {
                return newMainRel
            }
            let oldAbsolute = FilmStore.absoluteBlendPath(stored, inFolder: oldFolder)
            if fm.fileExists(atPath: oldAbsolute) {
                // The extra file stayed where it was: point at it from the new folder.
                return FilmStore.relativeBlendPath(oldAbsolute, relativeToFolder: newFolder)
            }
            if !stored.hasPrefix("/"),
               fm.fileExists(atPath: FilmStore.absoluteBlendPath(stored, inFolder: newFolder)) {
                // The extra file moved along with the main file (same relative layout).
                return stored
            }
            // Missing in both places: keep pointing at its last known location.
            return FilmStore.relativeBlendPath(oldAbsolute, relativeToFolder: newFolder)
        }

        for shotIdx in film.shots.indices {
            film.shots[shotIdx].blendFile = rebasedBlendPath(film.shots[shotIdx].blendFile)
        }
        film.extraBlendFiles = film.extraBlendFiles.map(rebasedBlendPath)

        film.mainBlendPath = newPath
        film.folder = newFolder
        film.name = newName
        film.updatedAt = Date()

        let currentNotes = notesByFilm[film.id] ?? []
        let currentChannel = channelsByFilm[film.id] ?? ChannelState()

        do {
            try store.saveFilm(film)
            try store.saveNotes(currentNotes, mainBlendPath: film.mainBlendPath)
            try store.saveChannel(currentChannel, mainBlendPath: film.mainBlendPath)
        } catch {
            if movedDataDir {
                do {
                    try fm.moveItem(at: newDataDir, to: oldDataDir)
                } catch let rollbackError {
                    logger.log(
                        "Relink rollback failed (\(newDataDir.path) -> \(oldDataDir.path)): \(rollbackError.localizedDescription)",
                        category: "hub"
                    )
                }
            }
            throw error
        }

        films[index] = film
        var entries = store.loadFilmLibrary().filter {
            $0.id != film.id && $0.mainBlendPath != oldMainBlendPath && $0.mainBlendPath != film.mainBlendPath
        }
        entries.insert(
            FilmLibraryEntry(
                id: film.id,
                name: film.name,
                mainBlendPath: film.mainBlendPath,
                lastOpenedAt: film.updatedAt
            ),
            at: 0
        )
        try store.saveFilmLibrary(entries)

        logger.log("Relinked film '\(film.name)' -> \(film.mainBlendPath)")
        broadcast(.filmUpdated(film))
        broadcast(.filmsChanged(films))
        return film
    }

    public func addExtraBlend(filmId: UUID, rawPath: String) async throws -> Film {
        guard let index = films.firstIndex(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }

        let blendURL = URL(fileURLWithPath: rawPath).standardizedFileURL
        let standardizedPath = blendURL.path
        guard blendURL.pathExtension.lowercased() == "blend",
              FileManager.default.fileExists(atPath: standardizedPath)
        else {
            throw HubServiceError.invalidBlendPath(standardizedPath)
        }

        var film = films[index]
        let relPath = FilmStore.relativeBlendPath(standardizedPath, relativeToFolder: film.folder)

        if relPath != FilmStore.relativeBlendPath(film.mainBlendPath, relativeToFolder: film.folder),
           !film.extraBlendFiles.contains(relPath) {
            film.extraBlendFiles.append(relPath)
        }

        let detected = try await detectShotsForBlend(at: standardizedPath)

        // Keep existing shots from other files, merge/append shots for this file.
        let otherShots = film.shots.filter { $0.blendFile != relPath }
        let priorForFile = film.shots.filter { $0.blendFile == relPath }
        let mergedForFile = FilmStore.mergeDetectedShots(
            existing: priorForFile,
            detectedByFile: [(blendFile: relPath, shots: detected.shots)]
        )

        var combined = otherShots + mergedForFile
        for i in combined.indices {
            combined[i].order = i
        }
        film.shots = combined
        film.updatedAt = Date()

        try store.saveFilm(film)
        films[index] = film
        logger.log("Added extra blend '\(relPath)' to film '\(film.name)' (+\(mergedForFile.count) shots)")
        broadcast(.filmsChanged(films))
        return film
    }

    public func redetectShots(filmId: UUID) async throws -> Film {
        guard let index = films.firstIndex(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }

        var film = films[index]
        let mainRel = FilmStore.relativeBlendPath(film.mainBlendPath, relativeToFolder: film.folder)
        let detectedMain = try await detectShotsForBlend(at: film.mainBlendPath)

        var detectedByFile: [(blendFile: String, shots: [DetectedShot])] = [
            (blendFile: mainRel, shots: detectedMain.shots)
        ]

        for extraRel in film.extraBlendFiles {
            let absExtra = FilmStore.absoluteBlendPath(extraRel, inFolder: film.folder)
            if FileManager.default.fileExists(atPath: absExtra) {
                let extraInfo = try await detectShotsForBlend(at: absExtra)
                detectedByFile.append((blendFile: extraRel, shots: extraInfo.shots))
            }
        }

        film.fps = detectedMain.fps
        film.fpsBase = detectedMain.fpsBase
        film.resolution = Resolution(width: detectedMain.resolutionWidth, height: detectedMain.resolutionHeight)
        film.shots = FilmStore.mergeDetectedShots(existing: film.shots, detectedByFile: detectedByFile)
        film.updatedAt = Date()

        try store.saveFilm(film)
        films[index] = film
        logger.log("Re-detected shots for '\(film.name)' (\(film.shots.count) shots)")
        broadcast(.filmsChanged(films))
        return film
    }

    public func patchShot(filmId: UUID, shotId: UUID, patch: PatchShotRequest) throws -> Film {
        guard let filmIndex = films.firstIndex(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        var film = films[filmIndex]
        guard let shotIndex = film.shots.firstIndex(where: { $0.id == shotId }) else {
            throw HubServiceError.shotNotFound(shotId)
        }

        var shot = film.shots[shotIndex]

        if let name = patch.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            shot.name = name
        }
        if let enabled = patch.enabled {
            shot.enabled = enabled
        }
        if let dirtyPreview = patch.dirtyPreview {
            shot.dirtyPreview = dirtyPreview
        }
        if let dirtyFinal = patch.dirtyFinal {
            shot.dirtyFinal = dirtyFinal
        }
        if let dirtyReason = patch.dirtyReason {
            shot.dirtyReason = dirtyReason
        }

        film.shots[shotIndex] = shot

        if let splitFrame = patch.splitAtFrame {
            guard splitFrame > shot.frameStart && splitFrame <= shot.frameEnd else {
                throw HubServiceError.invalidSplitFrame(splitFrame, shot.frameStart, shot.frameEnd)
            }
            var firstHalf = shot
            firstHalf.frameEnd = splitFrame - 1
            firstHalf.dirtyPreview = true
            firstHalf.dirtyFinal = true
            firstHalf.dirtyReason = "Split shot"

            let secondHalf = Shot(
                id: UUID(),
                name: "\(shot.name)_b",
                order: shotIndex + 1,
                blendFile: shot.blendFile,
                scene: shot.scene,
                camera: shot.camera,
                frameStart: splitFrame,
                frameEnd: shot.frameEnd,
                enabled: shot.enabled,
                previewRev: nil,
                finalRev: nil,
                dirtyPreview: true,
                dirtyFinal: true,
                dirtyReason: "Split shot"
            )

            film.shots[shotIndex] = firstHalf
            film.shots.insert(secondHalf, at: shotIndex + 1)
            for i in film.shots.indices {
                film.shots[i].order = i
            }
        } else if let requestedOrder = patch.order {
            let clamped = max(0, min(film.shots.count - 1, requestedOrder))
            let moved = film.shots.remove(at: shotIndex)
            film.shots.insert(moved, at: clamped)
            for i in film.shots.indices {
                film.shots[i].order = i
            }
        }

        film.updatedAt = Date()
        try store.saveFilm(film)
        films[filmIndex] = film
        broadcast(.filmsChanged(films))
        return film
    }

    public func updateSettings(_ patch: PatchSettingsRequest) throws -> AppSettings {
        if let blenderPath = patch.blenderPath, !blenderPath.isEmpty {
            settings.blenderPath = blenderPath
        }
        if let preview = patch.defaultPreviewSettings {
            settings.defaultPreviewSettings = preview
        }
        if let previewPriority = patch.previewPriority {
            settings.previewPriority = previewPriority
        }
        if let finalPriority = patch.finalPriority {
            settings.finalPriority = finalPriority
        }
        try store.saveSettings(settings)
        broadcast(.settingsChanged(settings))
        return settings
    }

    @discardableResult
    public func updateFilmSettings(
        filmId: UUID,
        rendersFolder: String? = nil,
        clearRendersFolder: Bool = false,
        previewSettings: PreviewSettings? = nil,
        renderWithUserAddons: Bool? = nil
    ) throws -> Film {
        guard let filmIndex = films.firstIndex(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        var film = films[filmIndex]

        if clearRendersFolder {
            film.rendersFolder = nil
        } else if let rawRendersFolder = rendersFolder {
            let trimmed = rawRendersFolder.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                film.rendersFolder = nil
            } else {
                film.rendersFolder = URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL.path
            }
        }
        if let previewSettings {
            film.previewSettings = previewSettings
        }
        if let renderWithUserAddons {
            film.renderWithUserAddons = renderWithUserAddons
        }

        film.updatedAt = Date()
        try store.saveFilm(film)
        films[filmIndex] = film
        broadcast(.filmUpdated(film))
        broadcast(.filmsChanged(films))
        logger.log("Updated film settings for '\(film.name)' (rendersFolder=\(film.rendersFolder ?? "default"), userAddons=\(film.renderWithUserAddons))")
        return film
    }

    /// Assembles all enabled shots' final ProRes 422 HQ `shot.mov` files back to back into the next
    /// non-overwriting `_vNNN.mov` inside the film's `renders/` folder, recording `lastFinalFilmExportPath`.
    @discardableResult
    public func assembleFinalFilm(filmId: UUID) async throws -> AssembleFinalFilmResponse {
        guard let initialFilm = films.first(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }

        let enabledShots = initialFilm.enabledShots
        guard !enabledShots.isEmpty else {
            throw HubServiceError.validationError("Film '\(initialFilm.name)' has no enabled shots to assemble.")
        }

        let fm = FileManager.default
        var shotMovies: [URL] = []
        var missingNames: [String] = []
        for shot in enabledShots {
            guard let rev = shot.finalRev else {
                missingNames.append(shot.name)
                continue
            }
            let movURL = AppPaths.shotMovieURL(
                forMainBlendPath: initialFilm.mainBlendPath,
                shotId: shot.id,
                kind: .final,
                revision: rev
            )
            if fm.fileExists(atPath: movURL.path) {
                shotMovies.append(movURL)
            } else {
                missingNames.append(shot.name)
            }
        }

        if !missingNames.isEmpty {
            throw HubServiceError.validationError(
                "Missing final render for shot(s): \(missingNames.joined(separator: ", "))."
            )
        }

        let rendersDir = AppPaths.rendersDir(for: initialFilm)
        try fm.createDirectory(at: rendersDir, withIntermediateDirectories: true)
        let filmStem = AppPaths.filmFilenameStem(for: initialFilm)
        let outputURL = AppPaths.nextDeliveryURL(in: rendersDir, prefix: "\(filmStem)_film")

        try await VideoEncoder.exportStitchedFilm(
            shotMovies: shotMovies,
            outputURL: outputURL,
            frameRate: initialFilm.frameRate,
            codec: .proRes422HQ
        )

        // Re-fetch film index after awaiting video export for actor-reentrancy safety.
        guard let filmIndex = films.firstIndex(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        var updatedFilm = films[filmIndex]
        updatedFilm.lastFinalFilmExportPath = outputURL.path
        updatedFilm.updatedAt = Date()
        try store.saveFilm(updatedFilm)
        films[filmIndex] = updatedFilm
        broadcast(.filmUpdated(updatedFilm))
        broadcast(.filmsChanged(films))
        logger.log(
            "Assembled final film '\(updatedFilm.name)' (\(enabledShots.count) shots) -> \(outputURL.lastPathComponent)",
            category: "render"
        )

        return AssembleFinalFilmResponse(
            filmId: filmId,
            outputPath: outputURL.path,
            shotCount: enabledShots.count,
            totalFrames: updatedFilm.totalFrames
        )
    }

    // MARK: - Render Queue Operations

    public func getJobs() async -> [RenderJob] {
        await renderQueue.getJobs()
    }

    public func getJob(id: UUID) async -> RenderJob? {
        await renderQueue.getJob(id: id)
    }

    public func waitingOnFinalDescription() async -> String? {
        await renderQueue.waitingOnFinalDescription
    }

    /// Captures at most ONE live bridge snapshot copy per unique `.blend` file referenced by `shots`
    /// for a render batch, falling back to `nil` (saved file on disk) when no bridge is connected.
    private func captureBatchSnapshots(
        for film: Film,
        shots: [Shot],
        revision: Int
    ) async -> [String: String] {
        var uniqueBlendPaths: [String] = []
        var seen = Set<String>()
        for shot in shots {
            let absPath = FilmStore.absoluteBlendPath(shot.blendFile, inFolder: film.folder)
            if seen.insert(absPath).inserted {
                uniqueBlendPaths.append(absPath)
            }
        }

        var snapshotsByBlend: [String: String] = [:]
        for blendPath in uniqueBlendPaths {
            do {
                if let snapPath = try await snapshotProvider.snapshotIfOpen(
                    film: film,
                    blendPath: blendPath,
                    revision: revision
                ) {
                    snapshotsByBlend[blendPath] = snapPath
                }
            } catch {
                logger.log(
                    "Batch snapshot fallback to disk for '\(URL(fileURLWithPath: blendPath).lastPathComponent)': \(error.localizedDescription)",
                    category: "render"
                )
            }
        }
        return snapshotsByBlend
    }

    /// Queues preview renders for the requested shots (by UUID or name), or defaults to all
    /// enabled shots that are dirty or have no preview yet.
    public func queuePreviews(
        filmId: UUID,
        shotIdentifiers: [String]? = nil
    ) async throws -> [RenderJob] {
        guard let initialFilm = films.first(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }

        let targetShots = selectTargetShots(
            in: initialFilm,
            identifiers: shotIdentifiers,
            includeAllEnabled: false,
            kind: .preview
        )
        guard !targetShots.isEmpty else {
            return []
        }

        let existingPreviewJobs = await renderQueue.getJobs().filter { $0.filmId == filmId && $0.kind == .preview }

        // Re-fetch film after awaiting renderQueue for actor-reentrancy safety.
        guard let filmIndex = films.firstIndex(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        var film = films[filmIndex]

        let maxShotPreviewRev = film.shots.compactMap(\.previewRev).max() ?? 0
        let maxJobPreviewRev = existingPreviewJobs.map(\.revision).max() ?? 0
        let maxExistingRev = max(maxShotPreviewRev, maxJobPreviewRev)
        let targetRev: Int
        if maxExistingRev == 0 {
            film.revision = max(1, film.revision)
            targetRev = film.revision
        } else {
            film.revision = max(film.revision + 1, maxExistingRev + 1)
            targetRev = film.revision
        }
        film.updatedAt = Date()
        try store.saveFilm(film)
        films[filmIndex] = film
        broadcast(.filmUpdated(film))
        broadcast(.filmsChanged(films))

        let snapshotsByBlend = await captureBatchSnapshots(for: film, shots: targetShots, revision: targetRev)

        let newJobs = targetShots.map { shot -> RenderJob in
            let absBlend = FilmStore.absoluteBlendPath(shot.blendFile, inFolder: film.folder)
            return RenderJob(
                filmId: film.id,
                shotId: shot.id,
                shotName: shot.name,
                kind: .preview,
                revision: targetRev,
                status: .queued,
                priority: settings.previewPriority,
                totalFrames: shot.frameCount,
                snapshotPath: snapshotsByBlend[absBlend]
            )
        }

        let enqueued = await renderQueue.enqueue(newJobs)
        logger.log("Queued \(enqueued.count) preview job(s) for '\(film.name)' (rev \(targetRev))", category: "render")
        return enqueued
    }

    /// Marks every enabled shot dirty, clears pending shared datablocks, and queues a fresh preview batch.
    public func markAllShotsDirtyAndPreview(filmId: UUID) async throws -> [RenderJob] {
        guard let filmIndex = films.firstIndex(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }

        var film = films[filmIndex]
        let reason: String
        if !film.pendingSharedDatablocks.isEmpty {
            reason = "Shared datablocks changed: \(film.pendingSharedDatablocks.joined(separator: ", "))"
        } else {
            reason = "Re-render all shots"
        }

        for idx in film.shots.indices where film.shots[idx].enabled {
            film.shots[idx].dirtyPreview = true
            film.shots[idx].dirtyFinal = true
            film.shots[idx].dirtyReason = reason
        }
        film.pendingSharedDatablocks = []
        film.updatedAt = Date()
        try store.saveFilm(film)
        films[filmIndex] = film
        broadcast(.filmUpdated(film))
        broadcast(.filmsChanged(films))

        return try await queuePreviews(filmId: filmId)
    }

    /// Dismisses the pending shared-datablock re-render banner without marking untouched shots dirty.
    @discardableResult
    public func dismissSharedDatablocks(filmId: UUID) throws -> Film {
        guard let filmIndex = films.firstIndex(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        var film = films[filmIndex]
        if !film.pendingSharedDatablocks.isEmpty {
            film.pendingSharedDatablocks = []
            film.updatedAt = Date()
            try store.saveFilm(film)
            films[filmIndex] = film
            broadcast(.filmUpdated(film))
            broadcast(.filmsChanged(films))
        }
        return film
    }

    /// Queues final renders for the requested shots, all enabled shots (`all == true`),
    /// or defaults to enabled shots that are dirty or have no final yet.
    public func queueFinals(
        filmId: UUID,
        shotIdentifiers: [String]? = nil,
        all: Bool = false
    ) async throws -> [RenderJob] {
        guard let initialFilm = films.first(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }

        let targetShots = selectTargetShots(
            in: initialFilm,
            identifiers: shotIdentifiers,
            includeAllEnabled: all,
            kind: .final
        )
        guard !targetShots.isEmpty else {
            return []
        }

        let existingFinalJobs = await renderQueue.getJobs().filter { $0.filmId == filmId && $0.kind == .final }

        // Re-fetch film after awaiting renderQueue for actor-reentrancy safety.
        guard let filmIndex = films.firstIndex(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        var film = films[filmIndex]

        let targetShotIds = Set(targetShots.map(\.id))
        let maxShotFinalRev = targetShots.compactMap(\.finalRev).max() ?? 0
        let maxNonQueuedJobRev = existingFinalJobs
            .filter { targetShotIds.contains($0.shotId) && $0.status != .queued }
            .map(\.revision)
            .max() ?? 0
        let maxExistingRev = max(maxShotFinalRev, maxNonQueuedJobRev)
        let targetRev: Int
        if film.revision <= maxExistingRev {
            film.revision = maxExistingRev + 1
            targetRev = film.revision
        } else {
            targetRev = film.revision
        }
        film.updatedAt = Date()
        try store.saveFilm(film)
        films[filmIndex] = film
        broadcast(.filmUpdated(film))
        broadcast(.filmsChanged(films))

        let snapshotsByBlend = await captureBatchSnapshots(for: film, shots: targetShots, revision: targetRev)

        let newJobs = targetShots.map { shot -> RenderJob in
            let absBlend = FilmStore.absoluteBlendPath(shot.blendFile, inFolder: film.folder)
            return RenderJob(
                filmId: film.id,
                shotId: shot.id,
                shotName: shot.name,
                kind: .final,
                revision: targetRev,
                status: .queued,
                priority: settings.finalPriority,
                totalFrames: shot.frameCount,
                snapshotPath: snapshotsByBlend[absBlend]
            )
        }

        let enqueued = await renderQueue.enqueue(newJobs)
        logger.log("Queued \(enqueued.count) final job(s) for '\(film.name)' (rev \(targetRev))", category: "render")
        return enqueued
    }

    public func cancelJob(id: UUID) async throws -> RenderJob {
        try await renderQueue.cancelJob(id: id)
    }

    public func pauseJob(id: UUID) async throws -> RenderJob {
        try await renderQueue.pauseJob(id: id)
    }

    public func pauseRunningFinal() async throws -> RenderJob {
        try await renderQueue.pauseRunningFinal()
    }

    public func resumeJob(id: UUID) async throws -> RenderJob {
        try await renderQueue.resumeJob(id: id)
    }

    private func selectTargetShots(
        in film: Film,
        identifiers: [String]?,
        includeAllEnabled: Bool,
        kind: RenderJobKind
    ) -> [Shot] {
        let ordered = film.shots.sorted { $0.order < $1.order }

        if let identifiers, !identifiers.isEmpty {
            var matched: [Shot] = []
            var seen: Set<UUID> = []
            for raw in identifiers {
                let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let found: Shot?
                if let uuid = UUID(uuidString: token) {
                    found = ordered.first { $0.id == uuid }
                } else {
                    found = ordered.first { $0.name.lowercased() == token.lowercased() }
                }
                if let found, seen.insert(found.id).inserted {
                    matched.append(found)
                }
            }
            return matched
        }

        let enabled = ordered.filter(\.enabled)
        if includeAllEnabled {
            return enabled
        }

        switch kind {
        case .preview:
            return enabled.filter { $0.dirtyPreview || $0.previewRev == nil }
        case .final:
            return enabled.filter { $0.dirtyFinal || $0.finalRev == nil }
        }
    }

    private func handleRenderQueueUpdated(jobs updatedJobs: [RenderJob], waitingOnFinal waiting: String?) {
        self.jobs = updatedJobs
        self.waitingOnFinal = waiting
        broadcast(.jobsChanged(updatedJobs, waitingOnFinal: waiting))
    }

    private func handleShotRendered(_ event: ShotRenderedEvent) async {
        guard let filmIndex = films.firstIndex(where: { $0.id == event.filmId }),
              let shotIndex = films[filmIndex].shots.firstIndex(where: { $0.id == event.shotId })
        else {
            return
        }

        var film = films[filmIndex]
        switch event.kind {
        case .preview:
            film.shots[shotIndex].previewRev = event.revision
            film.shots[shotIndex].dirtyPreview = false
        case .final:
            film.shots[shotIndex].finalRev = event.revision
            film.shots[shotIndex].dirtyFinal = false
        }
        if !film.shots[shotIndex].dirtyPreview && !film.shots[shotIndex].dirtyFinal {
            film.shots[shotIndex].dirtyReason = nil
        }
        film.updatedAt = Date()

        do {
            try store.saveFilm(film)
            films[filmIndex] = film
            broadcast(.filmUpdated(film))
            broadcast(.filmsChanged(films))
        } catch {
            logger.log("Failed saving film.json after render for \(film.name): \(error.localizedDescription)", category: "render")
            return
        }

        // Automatically assemble the stitched full film once all enabled shots have final movies
        // and no other final jobs for this film are queued, running, or paused (SPEC §9).
        if event.kind == .final && !event.hasOtherPendingFinals && allEnabledShotsHaveFinalMovies(in: film) {
            do {
                _ = try await assembleFinalFilm(filmId: film.id)
            } catch {
                logger.log(
                    "Automatic final film assembly failed for '\(film.name)': \(error.localizedDescription)",
                    category: "render"
                )
            }
        }
    }

    private func allEnabledShotsHaveFinalMovies(in film: Film) -> Bool {
        let enabled = film.enabledShots
        guard !enabled.isEmpty else { return false }
        let fm = FileManager.default
        return enabled.allSatisfy { shot in
            guard let rev = shot.finalRev else { return false }
            let movURL = AppPaths.shotMovieURL(
                forMainBlendPath: film.mainBlendPath,
                shotId: shot.id,
                kind: .final,
                revision: rev
            )
            return fm.fileExists(atPath: movURL.path)
        }
    }

    // MARK: - Persistence Helpers

    private func loadPersistedState() {
        settings = store.loadSettings()
        jobs = store.loadJobs()

        let entries = store.loadFilmLibrary()
        var loaded: [Film] = []
        for entry in entries {
            if let film = try? store.loadFilm(mainBlendPath: entry.mainBlendPath) {
                loaded.append(film)
                notesByFilm[film.id] = store.loadNotes(mainBlendPath: film.mainBlendPath)
                channelsByFilm[film.id] = store.loadChannel(mainBlendPath: film.mainBlendPath)
            }
        }
        films = loaded
    }

    private func upsertFilmInMemoryAndLibrary(_ film: Film, openedAt: Date) {
        if let idx = films.firstIndex(where: { $0.id == film.id }) {
            films[idx] = film
        } else {
            films.insert(film, at: 0)
        }

        var entries = store.loadFilmLibrary().filter { $0.id != film.id && $0.mainBlendPath != film.mainBlendPath }
        entries.insert(
            FilmLibraryEntry(
                id: film.id,
                name: film.name,
                mainBlendPath: film.mainBlendPath,
                lastOpenedAt: openedAt
            ),
            at: 0
        )
        try? store.saveFilmLibrary(entries)
    }

    private func noteCounts(for filmId: UUID) -> [String: Int] {
        let notes = notesByFilm[filmId] ?? []
        var counts: [String: Int] = [:]
        for status in NoteStatus.allCases {
            counts[status.rawValue] = 0
        }
        for note in notes {
            counts[note.status.rawValue, default: 0] += 1
        }
        return counts
    }

    private func openNoteCount(for filmId: UUID) -> Int {
        let notes = notesByFilm[filmId] ?? []
        return notes.filter {
            $0.status == .draft || $0.status == .sent || $0.status == .working || $0.status == .reopened || $0.status == .question
        }.count
    }

    // MARK: - HTTP Router

    public func handleHTTPRequest(_ request: HTTPRequest) async -> HTTPResponse {
        // Strict bearer token check on every endpoint (SPEC §11.2, §14).
        guard let presented = HubAuth.extractBearerToken(fromAuthorizationHeader: request.header("authorization")),
              HubAuth.verifyToken(presented, expected: token)
        else {
            return .error(status: 401, message: "Unauthorized")
        }

        let segments = request.path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)

        do {
            if request.method == "GET", segments == ["api", "ping"] {
                return .json(value: PingResponse())
            }

            if request.method == "GET", segments == ["api", "status"] {
                let currentStatus = await status()
                return .json(value: currentStatus)
            }

            if request.method == "GET", segments == ["api", "films"] {
                return .json(value: films)
            }

            if request.method == "POST", segments == ["api", "films", "open"] {
                let body = try decodeBody(OpenFilmRequest.self, from: request.body)
                let film = try await openFilm(at: body.path, focusUI: true)
                return .json(value: film)
            }

            if request.method == "GET", segments.count == 3, segments[0] == "api", segments[1] == "films" {
                let rawFilmId = segments[2]
                guard let filmId = UUID(uuidString: rawFilmId) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                guard let film = getFilm(id: filmId) else {
                    return .error(status: 404, message: "Film not found")
                }
                return .json(
                    value: FilmDetailResponse(
                        film: film,
                        noteCounts: noteCounts(for: film.id),
                        claudeState: claudeState(for: film.id)
                    )
                )
            }

            if request.method == "POST", segments.count == 4, segments[0] == "api", segments[1] == "films", segments[3] == "relink" {
                let rawFilmId = segments[2]
                guard let filmId = UUID(uuidString: rawFilmId) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                let body = try decodeBody(RelinkFilmRequest.self, from: request.body)
                let updated = try relinkFilm(filmId: filmId, newBlendPath: body.path)
                return .json(value: updated)
            }

            if request.method == "POST", segments.count == 4, segments[0] == "api", segments[1] == "films", segments[3] == "add-blend" {
                let rawFilmId = segments[2]
                guard let filmId = UUID(uuidString: rawFilmId) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                let body = try decodeBody(AddBlendRequest.self, from: request.body)
                let updated = try await addExtraBlend(filmId: filmId, rawPath: body.path)
                return .json(value: updated)
            }

            if request.method == "POST", segments.count == 4, segments[0] == "api", segments[1] == "films", segments[3] == "redetect" {
                let rawFilmId = segments[2]
                guard let filmId = UUID(uuidString: rawFilmId) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                let updated = try await redetectShots(filmId: filmId)
                return .json(value: updated)
            }

            if request.method == "POST", segments.count == 4, segments[0] == "api", segments[1] == "films", segments[3] == "preview" {
                let rawFilmId = segments[2]
                guard let filmId = UUID(uuidString: rawFilmId) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                let body: QueuePreviewRequest = request.body.isEmpty
                    ? QueuePreviewRequest()
                    : try decodeBody(QueuePreviewRequest.self, from: request.body)
                let queued = try await queuePreviews(filmId: filmId, shotIdentifiers: body.shots)
                return .json(value: queued)
            }

            if request.method == "POST", segments.count == 4, segments[0] == "api", segments[1] == "films", segments[3] == "preview-all" {
                let rawFilmId = segments[2]
                guard let filmId = UUID(uuidString: rawFilmId) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                let queued = try await markAllShotsDirtyAndPreview(filmId: filmId)
                return .json(value: queued)
            }

            if request.method == "POST", segments.count == 4, segments[0] == "api", segments[1] == "films", segments[3] == "dismiss-shared-datablocks" {
                let rawFilmId = segments[2]
                guard let filmId = UUID(uuidString: rawFilmId) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                let updated = try dismissSharedDatablocks(filmId: filmId)
                return .json(value: updated)
            }

            if request.method == "POST", segments.count == 4, segments[0] == "api", segments[1] == "films", segments[3] == "render" {
                let rawFilmId = segments[2]
                guard let filmId = UUID(uuidString: rawFilmId) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                let body: QueueRenderRequest = request.body.isEmpty
                    ? QueueRenderRequest()
                    : try decodeBody(QueueRenderRequest.self, from: request.body)
                let queued = try await queueFinals(
                    filmId: filmId,
                    shotIdentifiers: body.shots,
                    all: body.all ?? false
                )
                return .json(value: queued)
            }

            if request.method == "PATCH", segments.count == 4, segments[0] == "api", segments[1] == "films", segments[3] == "settings" {
                let rawFilmId = segments[2]
                guard let filmId = UUID(uuidString: rawFilmId) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                let patch = try decodeBody(PatchFilmSettingsRequest.self, from: request.body)
                let updated = try updateFilmSettings(
                    filmId: filmId,
                    rendersFolder: patch.rendersFolder,
                    clearRendersFolder: patch.clearRendersFolder ?? false,
                    previewSettings: patch.previewSettings,
                    renderWithUserAddons: patch.renderWithUserAddons
                )
                return .json(value: updated)
            }

            if request.method == "POST", segments.count == 4, segments[0] == "api", segments[1] == "films", segments[3] == "assemble-final" {
                let rawFilmId = segments[2]
                guard let filmId = UUID(uuidString: rawFilmId) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                let result = try await assembleFinalFilm(filmId: filmId)
                return .json(value: result)
            }

            if request.method == "GET", segments == ["api", "jobs"] {
                let currentJobs = await getJobs()
                return .json(value: currentJobs)
            }

            if request.method == "GET", segments.count == 3, segments[0] == "api", segments[1] == "jobs" {
                guard let jobId = UUID(uuidString: segments[2]) else {
                    return .error(status: 400, message: "Invalid job UUID")
                }
                guard let job = await getJob(id: jobId) else {
                    return .error(status: 404, message: "Job not found")
                }
                return .json(value: job)
            }

            if request.method == "POST", segments.count == 4, segments[0] == "api", segments[1] == "jobs", segments[3] == "cancel" {
                guard let jobId = UUID(uuidString: segments[2]) else {
                    return .error(status: 400, message: "Invalid job UUID")
                }
                let updated = try await cancelJob(id: jobId)
                return .json(value: updated)
            }

            if request.method == "POST", segments.count == 4, segments[0] == "api", segments[1] == "jobs", segments[3] == "pause" {
                guard let jobId = UUID(uuidString: segments[2]) else {
                    return .error(status: 400, message: "Invalid job UUID")
                }
                let updated = try await pauseJob(id: jobId)
                return .json(value: updated)
            }

            if request.method == "POST", segments.count == 4, segments[0] == "api", segments[1] == "jobs", segments[3] == "resume" {
                guard let jobId = UUID(uuidString: segments[2]) else {
                    return .error(status: 400, message: "Invalid job UUID")
                }
                let updated = try await resumeJob(id: jobId)
                return .json(value: updated)
            }

            if request.method == "PATCH", segments.count == 5, segments[0] == "api", segments[1] == "films", segments[3] == "shots" {
                let rawFilmId = segments[2]
                let rawShotId = segments[4]
                guard let filmId = UUID(uuidString: rawFilmId), let shotId = UUID(uuidString: rawShotId) else {
                    return .error(status: 400, message: "Invalid film or shot UUID")
                }
                let patch = try decodeBody(PatchShotRequest.self, from: request.body)
                let updated = try patchShot(filmId: filmId, shotId: shotId, patch: patch)
                return .json(value: updated)
            }

            if request.method == "GET", segments.count == 4, segments[0] == "api", segments[1] == "films", segments[3] == "notes" {
                guard let filmId = UUID(uuidString: segments[2]) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                let statusFilter: NoteStatus?
                if let rawStatus = request.queryItems["status"], !rawStatus.isEmpty {
                    guard let parsed = NoteStatus(rawValue: rawStatus) else {
                        return .error(status: 400, message: "Invalid note status filter: \(rawStatus)")
                    }
                    statusFilter = parsed
                } else {
                    statusFilter = nil
                }
                let notes = try listNotes(filmId: filmId, status: statusFilter)
                return .json(value: notes)
            }

            if request.method == "POST", segments.count == 4, segments[0] == "api", segments[1] == "films", segments[3] == "notes" {
                guard let filmId = UUID(uuidString: segments[2]) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                let body = try decodeBody(CreateNoteRequest.self, from: request.body)
                let note = try createNote(
                    filmId: filmId,
                    shotId: body.shotId,
                    blendFrame: body.blendFrame,
                    filmFrame: body.filmFrame,
                    rangeEnd: body.rangeEnd,
                    text: body.text,
                    drawing: body.drawing,
                    madeOnRev: body.madeOnRev
                )
                return .json(status: 201, value: note)
            }

            if request.method == "PATCH", segments.count == 5, segments[0] == "api", segments[1] == "films", segments[3] == "notes" {
                guard let filmId = UUID(uuidString: segments[2]), let noteId = UUID(uuidString: segments[4]) else {
                    return .error(status: 400, message: "Invalid film or note UUID")
                }
                let body = try decodeBody(UpdateNoteRequest.self, from: request.body)
                let updated = try updateNote(filmId: filmId, noteId: noteId, request: body)
                return .json(value: updated)
            }

            if request.method == "PATCH", segments.count == 3, segments[0] == "api", segments[1] == "notes" {
                guard let noteId = UUID(uuidString: segments[2]) else {
                    return .error(status: 400, message: "Invalid note UUID")
                }
                let body = try decodeBody(UpdateNoteRequest.self, from: request.body)
                let updated = try updateNote(filmId: nil, noteId: noteId, request: body)
                return .json(value: updated)
            }

            if request.method == "DELETE", segments.count == 5, segments[0] == "api", segments[1] == "films", segments[3] == "notes" {
                guard let filmId = UUID(uuidString: segments[2]), let noteId = UUID(uuidString: segments[4]) else {
                    return .error(status: 400, message: "Invalid film or note UUID")
                }
                try deleteNote(filmId: filmId, noteId: noteId)
                return .empty(status: 204)
            }

            if request.method == "POST", segments.count == 4, segments[0] == "api", segments[1] == "films", segments[3] == "send" {
                guard let filmId = UUID(uuidString: segments[2]) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                let result = try await sendNotes(filmId: filmId)
                return .json(value: result)
            }

            if request.method == "GET", segments.count == 4, segments[0] == "api", segments[1] == "films", segments[3] == "channel" {
                guard let filmId = UUID(uuidString: segments[2]) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                guard films.contains(where: { $0.id == filmId }) else {
                    throw HubServiceError.filmNotFound(filmId)
                }
                return .json(value: getChannel(filmId: filmId))
            }

            if request.method == "POST", segments.count == 4, segments[0] == "api", segments[1] == "films", segments[3] == "questions" {
                guard let filmId = UUID(uuidString: segments[2]) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                let body = try decodeBody(AskQuestionRequest.self, from: request.body)
                let created = try askQuestion(
                    filmId: filmId,
                    question: body.question,
                    options: body.options,
                    multi: body.multi
                )
                return .json(status: 201, value: created)
            }

            if request.method == "POST", segments.count == 6, segments[0] == "api", segments[1] == "films", segments[3] == "questions", segments[5] == "answer" {
                guard let filmId = UUID(uuidString: segments[2]), let questionId = UUID(uuidString: segments[4]) else {
                    return .error(status: 400, message: "Invalid film or question UUID")
                }
                let body = try decodeBody(AnswerQuestionRequest.self, from: request.body)
                let answered = try answerQuestion(
                    filmId: filmId,
                    questionId: questionId,
                    selectedOptionIds: body.selectedOptionIds
                )
                return .json(value: answered)
            }

            if request.method == "GET", segments == ["api", "wait"] {
                let targetFilmId: UUID?
                if let rawFilm = request.queryItems["film"], !rawFilm.isEmpty {
                    guard let resolved = resolveFilmId(from: rawFilm) else {
                        return .error(status: 404, message: "Film not found: \(rawFilm)")
                    }
                    targetFilmId = resolved
                } else {
                    targetFilmId = nil
                }

                let seconds: Int
                if let rawSeconds = request.queryItems["seconds"], let parsed = Int(rawSeconds) {
                    seconds = parsed
                } else {
                    seconds = 90
                }

                let response = await waitForEvents(filmId: targetFilmId, seconds: seconds)
                return .json(value: response)
            }

            if request.method == "GET", segments == ["api", "bridge", "scene"] {
                let filmParam = request.queryItems["film"]
                let detail = request.queryItems["detail"]?.isEmpty == false
                    ? request.queryItems["detail"]!
                    : "summary"
                let sceneInfo = try await bridgeScene(filmIdentifier: filmParam, detail: detail)
                return .json(value: sceneInfo)
            }

            if request.method == "POST", segments == ["api", "bridge", "exec"] {
                let body = try decodeBody(BridgeExecRequest.self, from: request.body)
                let execResult = try await bridgeExec(
                    code: body.code,
                    label: body.label,
                    noteId: body.note,
                    filmIdentifier: body.film
                )
                return .json(value: execResult)
            }

            if request.method == "POST", segments == ["api", "bridge", "look"] {
                let body = try decodeBody(BridgeLookRequest.self, from: request.body)
                let lookResult = try await bridgeLook(
                    shotIdentifier: body.shot,
                    frame: body.frame,
                    width: body.width,
                    filmIdentifier: body.film
                )
                return .json(value: lookResult)
            }

            if request.method == "POST", segments == ["api", "bridge", "save"] {
                let body: BridgeSaveRequest = request.body.isEmpty
                    ? BridgeSaveRequest()
                    : try decodeBody(BridgeSaveRequest.self, from: request.body)
                let saveResult = try await bridgeSave(filmIdentifier: body.film)
                return .json(value: saveResult)
            }

            if request.method == "POST", segments == ["api", "open"] {
                let body = try decodeBody(OpenFilmRequest.self, from: request.body)
                let film = try await openFilm(at: body.path, focusUI: true)
                return .json(value: film)
            }

            if request.method == "GET", segments == ["api", "settings"] {
                return .json(value: settings)
            }

            if request.method == "PATCH", segments == ["api", "settings"] {
                let patch = try decodeBody(PatchSettingsRequest.self, from: request.body)
                let updated = try updateSettings(patch)
                return .json(value: updated)
            }

            return .error(status: 404, message: "Not found: \(request.method) \(request.path)")
        } catch let error as HubServiceError {
            switch error {
            case .filmNotFound, .filmIdentifierNotFound, .shotNotFound, .shotIdentifierNotFound, .noteNotFound, .questionNotFound:
                return .error(status: 404, message: error.localizedDescription)
            case .invalidBlendPath, .invalidSplitFrame, .validationError:
                return .error(status: 400, message: error.localizedDescription)
            case .bridgeUnavailable:
                return .error(status: 503, message: error.localizedDescription)
            }
        } catch let error as BridgeClientError {
            return .error(status: 502, message: error.localizedDescription)
        } catch let error as RenderQueueError {
            switch error {
            case .jobNotFound:
                return .error(status: 404, message: error.localizedDescription)
            case .noRunningFinalToPause, .jobCannotResume:
                return .error(status: 409, message: error.localizedDescription)
            default:
                return .error(status: 500, message: error.localizedDescription)
            }
        } catch let error as DecodingError {
            return .error(status: 400, message: "Invalid JSON body: \(error.localizedDescription)")
        } catch {
            logger.log("HTTP error for \(request.method) \(request.path): \(error.localizedDescription)", category: "http")
            return .error(status: 500, message: error.localizedDescription)
        }
    }

    private func decodeBody<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try ShotReviewJSON.makeDecoder().decode(type, from: data)
    }
}
