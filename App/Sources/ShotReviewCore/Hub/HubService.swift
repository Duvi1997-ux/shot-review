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
    /// The render PC's last known state; nil when the hub has no checker or has not checked yet.
    public let renderPC: RenderPCStatus?

    public init(
        ok: Bool = true,
        version: String = ShotReviewInfo.version,
        pid: Int32 = ProcessInfo.processInfo.processIdentifier,
        port: Int,
        bridges: [BridgeRegistration],
        films: [FilmSummary],
        queue: QueueSummary,
        renderPC: RenderPCStatus? = nil
    ) {
        self.ok = ok
        self.version = version
        self.pid = pid
        self.port = port
        self.bridges = bridges
        self.films = films
        self.queue = queue
        self.renderPC = renderPC
    }

    /// `renderPC` is always written (null when unknown) so clients can rely on the key.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(ok, forKey: .ok)
        try c.encode(version, forKey: .version)
        try c.encode(pid, forKey: .pid)
        try c.encode(port, forKey: .port)
        try c.encode(bridges, forKey: .bridges)
        try c.encode(films, forKey: .films)
        try c.encode(queue, forKey: .queue)
        try c.encode(renderPC, forKey: .renderPC)
    }
}

public struct OpenFilmRequest: Codable, Equatable, Sendable {
    public let path: String
    /// The frame map for an exported film video (ignored for a `.blend`).
    public let map: VideoMap?

    public init(path: String, map: VideoMap? = nil) {
        self.path = path
        self.map = map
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
    /// Where to run the finals; absent uses the setting.
    public var renderOn: RenderTarget?

    public init(shots: [String]? = nil, all: Bool? = nil, renderOn: RenderTarget? = nil) {
        self.shots = shots
        self.all = all
        self.renderOn = renderOn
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
    public var previewTarget: RenderTarget?
    public var finalTarget: RenderTarget?
    public var renderPCAddress: String?
    public var renderPCSharePath: String?
    public var renderPCRendersRoot: String?
    /// Voice notes: seconds a note is pinned before the first word (kept between 0 and 2).
    public var voiceReactionDelay: Double?

    public init(
        blenderPath: String? = nil,
        defaultPreviewSettings: PreviewSettings? = nil,
        previewPriority: RenderPriority? = nil,
        finalPriority: RenderPriority? = nil,
        previewTarget: RenderTarget? = nil,
        finalTarget: RenderTarget? = nil,
        renderPCAddress: String? = nil,
        renderPCSharePath: String? = nil,
        renderPCRendersRoot: String? = nil,
        voiceReactionDelay: Double? = nil
    ) {
        self.blenderPath = blenderPath
        self.defaultPreviewSettings = defaultPreviewSettings
        self.previewPriority = previewPriority
        self.finalPriority = finalPriority
        self.previewTarget = previewTarget
        self.finalTarget = finalTarget
        self.renderPCAddress = renderPCAddress
        self.renderPCSharePath = renderPCSharePath
        self.renderPCRendersRoot = renderPCRendersRoot
        self.voiceReactionDelay = voiceReactionDelay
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

public struct OpenVideoResult: Codable, Sendable {
    public let film: Film
    public let warnings: [VideoMapWarning]

    public init(film: Film, warnings: [VideoMapWarning]) {
        self.film = film
        self.warnings = warnings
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
    case noteArchived(UUID)
    case questionNotFound(UUID)
    case invalidBlendPath(String)
    case invalidSplitFrame(Int, Int, Int)
    case validationError(String)
    case invalidSettings(String)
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
        case .noteArchived:
            "This note is archived; Duvan put it away."
        case .questionNotFound(let id):
            "Question not found: \(id.uuidString)"
        case .invalidBlendPath(let path):
            "Invalid or missing .blend file: \(path)"
        case .invalidSplitFrame(let frame, let start, let end):
            "Split frame \(frame) must be strictly greater than \(start) and less than or equal to \(end)."
        case .validationError(let message):
            message
        case .invalidSettings(let message):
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
        let client: WaitClient?
        let continuation: CheckedContinuation<WaitResponse, Never>
        let timeoutTask: Task<Void, Never>
    }

    /// Events handed to a `shot_wait`, kept for a while so they can go back in the inbox if the
    /// reply never reached Claude (see `requeueDelivery`).
    private struct RecentDelivery {
        let filmId: UUID
        let events: [InboxEvent]
        /// Notes this delivery moved from `sent` to `working`.
        let workingNoteIds: [UUID]
        /// Carried notes moved to `working` in their owner's notes: owner film id to note ids.
        var carriedWorking: [UUID: [UUID]] = [:]
        let deliveredAt: Date
    }

    /// How long a delivery can still be put back in the inbox.
    static let requeueWindow: TimeInterval = 15 * 60

    /// How long after a delivery Claude is assumed to still be holding its notes (they can't be archived).
    static let heldByClaudeWindow: TimeInterval = 10 * 60

    nonisolated public let paths: AppPaths
    public let renderQueue: RenderQueue
    let store: FilmStore
    private let detector: any ShotDetecting
    private let bridgeClient: any BridgeCommunicating
    private let snapshotProvider: any SnapshotProviding
    private let renderExecutor: any RenderExecutor
    private let remoteRenderExecutor: (any RenderExecutor)?
    private let renderPCChecker: RenderPCChecker?
    private var cachedRenderPCStatus: (status: RenderPCStatus, at: Date)?
    private var renderPCRefreshTask: Task<RenderPCStatus, Never>?
    /// Bumped when the render PC settings change, so a check still running for the old ones isn't cached.
    private var renderPCStatusGeneration = 0
    /// How long a render PC check is reused.
    static let renderPCStatusTTL: TimeInterval = 30
    private let renderScriptURLOverride: URL?
    private let tokenBox: OSAllocatedUnfairLock<String>
    private let logger: RotatingLogger
    private let portRange: ClosedRange<UInt16>
    /// Moves a file to the Trash (injectable so tests never touch the real Trash).
    private let trashItem: @Sendable (URL) throws -> Void

    private var token: String = ""
    private var server: HTTPServer?
    private var discovery: HubDiscovery?

    // These two are not private: `HubService+Versions.swift` reads and updates them.
    var films: [Film] = []
    var notesByFilm: [UUID: [Note]] = [:]
    /// Notes Duvan put away, per film (`notes-archive.json`). Claude never sees them.
    var archivedNotesByFilm: [UUID: [Note]] = [:]
    /// Films whose archive file couldn't be read or moved aside: it is left alone, so archive changes are refused.
    private var archiveLockedFilmIds: Set<UUID> = []
    private var channelsByFilm: [UUID: ChannelState] = [:]
    private var settings: AppSettings = AppSettings()
    private var jobs: [RenderJob] = []
    private var waitingOnFinal: String?

    private var activeWaiters: [UUID: ActiveWaiter] = [:]
    /// Newest `shot_wait` call seen per MCP client; older calls from that client end at once.
    private var latestWaitSeq: [String: Int] = [:]
    private var lastWildcardWaitEndedAt: Date?
    private var graceExpiryTasks: [String: Task<Void, Never>] = [:]
    private var recentDeliveries: [UUID: RecentDelivery] = [:]
    /// Fingerprints of the films and notes saved on this Mac (S1).
    private var trust = LocalTrustRecord()
    private var subscribers: [UUID: AsyncStream<HubEvent>.Continuation] = [:]

    public init(
        paths: AppPaths = .default,
        detector: any ShotDetecting = ShotDetector(),
        executor: any RenderExecutor = BlenderRenderExecutor(),
        remoteExecutor: (any RenderExecutor)? = nil,
        renderPCChecker: RenderPCChecker? = nil,
        snapshotProvider: (any SnapshotProviding)? = nil,
        bridgeClient: (any BridgeCommunicating)? = nil,
        renderScriptURLOverride: URL? = nil,
        portRange: ClosedRange<UInt16> = 7790...7799,
        trashItem: @escaping @Sendable (URL) throws -> Void = { url in
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
    ) {
        self.trashItem = trashItem
        self.paths = paths
        self.store = FilmStore(paths: paths)
        self.detector = detector
        self.renderExecutor = executor
        self.remoteRenderExecutor = remoteExecutor
        self.renderPCChecker = renderPCChecker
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
        let resolvedSnapshotProvider: any SnapshotProviding = snapshotProvider ?? resolvedBridge
        self.snapshotProvider = resolvedSnapshotProvider
        self.renderQueue = RenderQueue(
            paths: paths,
            executor: executor,
            snapshotProvider: resolvedSnapshotProvider,
            scriptURLOverride: renderScriptURLOverride,
            remoteExecutor: remoteExecutor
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
        startRenderPCHousekeeping()
    }

    /// Stops saved for the render PC go out in the background: at launch and after every check that
    /// found the PC (ready or busy), so nothing waits for the next render PC job to be sent.
    private func startRenderPCHousekeeping() {
        guard let remote = remoteRenderExecutor else { return }
        let settings = self.settings
        Task.detached { await remote.housekeeping(settings: settings) }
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

        let tokenBox = self.tokenBox
        let httpServer = HTTPServer(
            portRange: portRange,
            authorizeHeaders: { headers in
                let expected = tokenBox.withLock { $0 }
                guard !expected.isEmpty,
                      let presented = HubAuth.extractBearerToken(fromAuthorizationHeader: headers["authorization"])
                else { return false }
                return HubAuth.verifyToken(presented, expected: expected)
            }
        ) { [weak self] request in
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
                await self?.filmForRender(id: filmId)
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

    func broadcast(_ event: HubEvent) {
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

    /// How long a render job's film reload may read the disk before it counts as out of reach.
    private var filmReloadTimeout: Duration = .seconds(5)
    /// Reads a film's `film.json` for that reload (a test can make it hang like an unresponsive volume).
    private var readFilmForReload: @Sendable (FilmStore, String) throws -> Film? = { store, path in
        try store.loadFilm(mainBlendPath: path)
    }

    func setFilmReloadForTesting(timeout: Duration, read: @escaping @Sendable (FilmStore, String) throws -> Film?) {
        filmReloadTimeout = timeout
        readFilmForReload = read
    }

    /// The film a render job belongs to. A Blender film skipped at launch because its `film.json` was out
    /// of reach (its drive wasn't mounted) is looked for again, so a render PC job waiting for that drive
    /// carries on once it is back, without a relaunch. The disk is read off the hub, with a time limit,
    /// so a volume that hangs never stalls the hub.
    func filmForRender(id: UUID) async -> Film? {
        if let film = getFilm(id: id) { return film }
        let store = self.store
        let read = readFilmForReload
        let outcome = await RenderPCAsync.blocking(timeout: filmReloadTimeout) { () -> (Film, String)? in
            guard let entry = store.loadFilmLibrary().first(where: { $0.id == id }),
                  !VideoProbe.isVideoPath(entry.mainBlendPath),
                  let film = try read(store, entry.mainBlendPath)
            else { return nil }
            return (film, entry.mainBlendPath)
        }
        // Loaded meanwhile (another job of the same film): that one.
        if let film = getFilm(id: id) { return film }
        guard case .value(let loaded?) = outcome else { return nil }
        let (diskFilm, mainBlendPath) = loaded
        let (film, foreign) = adoptLoadedFilm(diskFilm, mainBlendPath: mainBlendPath)
        guard film.id == id, !films.contains(where: { $0.id == id }) else { return nil }
        films.append(film)
        loadNotesAndChannel(for: film, foreign: foreign)
        if foreign || film != diskFilm {
            try? persistFilm(film)
        }
        logger.log("Film '\(film.name)' is within reach again: loaded it for its render", category: "hub")
        broadcast(.filmsChanged(films))
        return film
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
        // Imported notes (S1) stay out of everything Claude reads until Duvan confirms them;
        // the app shows them through `getNotes`.
        let all = (notesByFilm[filmId] ?? []).filter { $0.imported != true }
        guard let status else { return all }
        return all.filter { $0.status == status }
    }

    /// Confirms notes that came with a `.shotreview` folder from somewhere else (S1): they become
    /// Duvan's own notes and can reach Claude. Notes that arrived as sent or in progress go back to
    /// draft, so they reach Claude only when Duvan sends them. `noteIds == nil` confirms all of them.
    @discardableResult
    public func confirmImportedNotes(filmId: UUID, noteIds: [UUID]? = nil) throws -> [Note] {
        guard let film = films.first(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        let wanted = noteIds.map(Set.init)
        var notes = notesByFilm[filmId] ?? []
        var confirmed: [Note] = []
        for idx in notes.indices where notes[idx].imported == true {
            guard wanted?.contains(notes[idx].id) ?? true else { continue }
            notes[idx].imported = nil
            if notes[idx].status == .sent || notes[idx].status == .working {
                notes[idx].status = .draft
                notes[idx].sentAt = nil
            }
            confirmed.append(notes[idx])
        }
        guard !confirmed.isEmpty else { return [] }
        notesByFilm[filmId] = notes
        try persistNotes(notes, film: film)
        broadcast(.notesChanged(filmId: filmId))
        logger.log("Duvan confirmed \(confirmed.count) imported note(s) on '\(film.name)'", category: "notes")
        return confirmed
    }

    /// Whether `noteId` is an imported note Duvan hasn't confirmed yet.
    public func isImportedNote(_ noteId: UUID) -> Bool {
        notesByFilm.values.contains { notes in
            notes.contains { $0.id == noteId && $0.imported == true }
        }
    }

    public func createNote(
        filmId: UUID,
        shotId: UUID,
        blendFrame: Int,
        filmFrame: Int,
        rangeEnd: Int? = nil,
        text: String,
        drawing: [DrawingShape] = [],
        madeOnRev: Int? = nil,
        madeByVoice: Bool = false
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
            madeOnRev: resolvedRev,
            videoSources: film.isVideo ? Self.resolveVideoSources(film: film, videoFrame: blendFrame, rangeEnd: validRangeEnd, drawing: drawing) : nil,
            madeByVoice: madeByVoice ? true : nil
        )

        var notes = notesByFilm[filmId] ?? []
        notes.append(note)
        notesByFilm[filmId] = notes
        try persistNotes(notes, film: film)
        broadcast(.notesChanged(filmId: filmId))
        logger.log("Created draft note \(note.id.uuidString) on '\(film.name)' (\(shot.name) f \(blendFrame))", category: "notes")
        return note
    }

    /// `allowImported: false` (Claude's calls) treats an unconfirmed imported note as missing (S1).
    public func updateNote(
        filmId: UUID? = nil,
        noteId: UUID,
        request: UpdateNoteRequest,
        allowImported: Bool = true
    ) throws -> Note {
        if !allowImported, isImportedNote(noteId) {
            throw HubServiceError.noteNotFound(noteId)
        }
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
        // Which half of a split shot a note points at follows its drawing, and which segments it names
        // follows its range, until it is sent.
        if film.isVideo, note.status.isUnsent, note.drawing != notes[noteIndex].drawing || note.rangeEnd != notes[noteIndex].rangeEnd {
            note.videoSources = Self.resolveVideoSources(
                film: film, videoFrame: note.blendFrame, rangeEnd: note.rangeEnd, drawing: note.drawing
            )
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
                // The fix shows up in the next preview of the note's shot; that render's
                // revision is recorded when it finishes (see `recordFixRevisions`).
                note.fixedInRev = nil
                note.fixedInRevRendered = nil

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

            case .question, .wontfix, .noted:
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
                // Reopened on its own version: it sends from here, not from a newer version it was once
                // shown on (`reopenCarriedNote` sets these again right after, when it is the newer one).
                note.shownOnFilmId = nil
                note.shownOnVideoFrame = nil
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
        try persistNotes(notes, film: film)

        if filmDidChange {
            film.updatedAt = Date()
            try commitFilm(film, at: filmIndex)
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
        guard notes[index].status == .draft || notes[index].imported == true else {
            throw HubServiceError.validationError("Only draft notes can be deleted.")
        }
        notes.remove(at: index)
        notesByFilm[filmId] = notes
        try persistNotes(notes, film: film)
        broadcast(.notesChanged(filmId: filmId))
    }

    // MARK: - Note archive

    public func archivedNotes(for filmId: UUID) -> [Note] {
        archivedNotesByFilm[filmId] ?? []
    }

    /// Ids of notes Claude was given recently (a delivery within `heldByClaudeWindow`), which he may still be working on.
    public func heldNoteIds(for filmId: UUID) -> Set<UUID> {
        let now = Date()
        var held: Set<UUID> = []
        for delivery in recentDeliveries.values where now.timeIntervalSince(delivery.deliveredAt) <= Self.heldByClaudeWindow {
            held.formUnion(delivery.workingNoteIds)
            held.formUnion(delivery.events.flatMap(\.noteIds))
            held.formUnion(delivery.carriedWorking[filmId] ?? [])
        }
        return held
    }

    @discardableResult
    public func archiveNotes(filmId: UUID, noteIds: [UUID]) throws -> [Note] {
        guard let film = films.first(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        try requireWritableArchive(filmId)
        let held = heldNoteIds(for: filmId)
        let wanted = Set(noteIds)
        var notes = notesByFilm[filmId] ?? []
        let toArchive = notes.filter { wanted.contains($0.id) }
        for note in toArchive where !note.canBeArchived(heldByClaude: held.contains(note.id)) {
            throw HubServiceError.validationError("Only finished notes, or notes Claude isn't working on, can be archived.")
        }
        guard !toArchive.isEmpty else { return [] }

        let now = Date()
        let archivedIds = Set(toArchive.map(\.id))
        let moved = toArchive.map { note -> Note in
            var copy = note
            copy.archivedAt = now
            return copy
        }
        notes.removeAll { archivedIds.contains($0.id) }
        var archive = archivedNotesByFilm[filmId] ?? []
        archive.append(contentsOf: moved)
        // Archive first: if the second write fails the note exists twice, not nowhere.
        try persistArchivedNotes(archive, film: film)
        notesByFilm[filmId] = notes
        archivedNotesByFilm[filmId] = archive
        try persistNotes(notes, film: film)
        // An archived note must not reach Claude through an event still waiting in the inbox.
        removeFromInbox(archivedIds, film: film)
        broadcast(.notesChanged(filmId: filmId))
        return moved
    }

    /// Drops these note ids from the events waiting in the film's inbox (and events left empty), so an
    /// archived or restored note never reaches Claude through an old event. A failed channel write is
    /// logged, not thrown: the archive change itself already happened.
    private func removeFromInbox(_ noteIds: Set<UUID>, film: Film) {
        var channel = channelsByFilm[film.id] ?? ChannelState()
        let before = channel.inbox
        channel.inbox = before.compactMap { event in
            guard !Set(event.noteIds).isDisjoint(with: noteIds) else { return event }
            var copy = event
            copy.noteIds.removeAll { noteIds.contains($0) }
            return copy.noteIds.isEmpty ? nil : copy
        }
        guard channel.inbox != before else { return }
        channelsByFilm[film.id] = channel
        do {
            try store.saveChannel(channel, mainBlendPath: film.mainBlendPath)
        } catch {
            logger.log("Failed saving channel.json for '\(film.name)' after an archive change: \(error.localizedDescription)", category: "channel")
        }
        broadcast(.channelChanged(filmId: film.id))
    }

    @discardableResult
    public func archiveDoneNotes(filmId: UUID) throws -> [Note] {
        let ids = (notesByFilm[filmId] ?? []).filter { $0.status.isDone && !$0.isUnconfirmedImport }.map(\.id)
        return try archiveNotes(filmId: filmId, noteIds: ids)
    }

    @discardableResult
    public func unarchiveNotes(filmId: UUID, noteIds: [UUID]) throws -> [Note] {
        guard let film = films.first(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        try requireWritableArchive(filmId)
        let wanted = Set(noteIds)
        var archive = archivedNotesByFilm[filmId] ?? []
        let found = archive.filter { wanted.contains($0.id) }
        guard !found.isEmpty else { return [] }

        let restored = found.map { note -> Note in
            var copy = note
            copy.archivedAt = nil
            if copy.status.isStuckCandidate {
                copy.status = .reopened
                copy.shownOnFilmId = nil
                copy.shownOnVideoFrame = nil
            }
            return copy
        }
        let restoredIds = Set(restored.map(\.id))
        archive.removeAll { restoredIds.contains($0.id) }
        var notes = notesByFilm[filmId] ?? []
        notes.append(contentsOf: restored)
        notes.sort { $0.createdAt < $1.createdAt }
        notesByFilm[filmId] = notes
        archivedNotesByFilm[filmId] = archive
        try persistNotes(notes, film: film)
        try persistArchivedNotes(archive, film: film)
        // A restored note goes out again only through a new Send, never through an event left over
        // from before it was archived (e.g. one a requeued delivery put back).
        removeFromInbox(restoredIds, film: film)
        broadcast(.notesChanged(filmId: filmId))
        return restored
    }

    public func deleteArchivedNote(filmId: UUID, noteId: UUID) throws {
        guard let film = films.first(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        try requireWritableArchive(filmId)
        var archive = archivedNotesByFilm[filmId] ?? []
        guard let index = archive.firstIndex(where: { $0.id == noteId }) else {
            throw HubServiceError.noteNotFound(noteId)
        }
        archive.remove(at: index)
        archivedNotesByFilm[filmId] = archive
        try persistArchivedNotes(archive, film: film)

        for url in [
            AppPaths.noteCompositedPNGURL(forMainBlendPath: film.mainBlendPath, noteId: noteId),
            AppPaths.noteCleanPNGURL(forMainBlendPath: film.mainBlendPath, noteId: noteId),
        ] where FileManager.default.fileExists(atPath: url.path) {
            do { try trashItem(url) } catch {
                logger.log("Could not move \(url.lastPathComponent) to the Trash: \(error)", category: "hub")
            }
        }
        broadcast(.notesChanged(filmId: filmId))
    }

    public func sendNotes(filmId: UUID) async throws -> SendNotesResponse {
        guard let film = films.first(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }

        let currentNotes = notesByFilm[filmId] ?? []
        // A note of this film that Duvan reopened on a newer version is sent from there, with that frame.
        let pendingNotes = currentNotes.filter {
            $0.isAwaitingSend && !VideoVersions.isSentFromNewerVersion($0, ownerId: filmId, films: films)
        }
        // On the newest version of a video, notes carried over from older ones that Duvan reopened on
        // this line of versions. They send from here, with this video's frame.
        let carriedPending = carriedNotes(for: filmId).filter {
            $0.note.isAwaitingSend
                && VideoVersions.isSentFromNewerVersion($0.note, ownerId: $0.ownerFilmId, films: films)
        }
        guard !pendingNotes.isEmpty || !carriedPending.isEmpty else {
            return SendNotesResponse(filmId: filmId, sentNotes: [], imagePaths: [:])
        }

        // Composite frame PNGs for each note outside mutable actor state mutations.
        // A note of this film sends from this film: its own frame, even if it was once shown on a newer
        // version that is now gone or unlinked (e.g. a version on an unplugged drive).
        let shotsById = Dictionary(uniqueKeysWithValues: film.shots.map { ($0.id, $0) })
        var imagePaths: [String: CompositedNoteImages] = [:]
        for note in pendingNotes {
            var own = note
            own.shownOnFilmId = nil
            own.shownOnVideoFrame = nil
            let composited = try await NoteImageCompositor.composite(
                note: own,
                film: film,
                shot: shotsById[note.shotId]
            )
            imagePaths[note.id.uuidString] = composited
        }
        // A carried note keeps its own drawing and owner; its picture is this video's matching frame.
        for carried in carriedPending {
            guard let owner = films.first(where: { $0.id == carried.ownerFilmId }) else { continue }
            imagePaths[carried.note.id.uuidString] = try await NoteImageCompositor.composite(
                note: Self.shownHere(carried, on: filmId),
                film: owner,
                shot: owner.shots.first { $0.id == carried.note.shotId },
                videoFilm: film
            )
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
                  notes[idx].status.isUnsent
            else {
                continue
            }
            notes[idx].status = .sent
            notes[idx].sentAt = now
            notes[idx].shownOnFilmId = nil
            notes[idx].shownOnVideoFrame = nil
            sentNotes.append(notes[idx])
            sentIds.append(notes[idx].id)
        }

        // Carried notes are marked sent in their owner's notes.json, shown on (and delivered through) this version.
        let carriedById = Dictionary(carriedPending.map { ($0.note.id, $0) }, uniquingKeysWith: { first, _ in first })
        var ownerUpdates: [(film: Film, notes: [Note])] = []
        for ownerId in Set(carriedPending.map(\.ownerFilmId)) {
            guard let ownerFilm = films.first(where: { $0.id == ownerId }) else { continue }
            var ownerNotes = notesByFilm[ownerId] ?? []
            var touched = false
            for idx in ownerNotes.indices where ownerNotes[idx].status.isUnsent {
                guard let carried = carriedById[ownerNotes[idx].id] else { continue }
                ownerNotes[idx].shownOnFilmId = filmId
                ownerNotes[idx].shownOnVideoFrame = carried.displayVideoFrame
                ownerNotes[idx].status = .sent
                ownerNotes[idx].sentAt = now
                sentNotes.append(ownerNotes[idx])
                sentIds.append(ownerNotes[idx].id)
                touched = true
            }
            if touched { ownerUpdates.append((ownerFilm, ownerNotes)) }
        }

        guard !sentIds.isEmpty else {
            return SendNotesResponse(filmId: filmId, sentNotes: [], imagePaths: [:])
        }

        notesByFilm[filmId] = notes
        try persistNotes(notes, film: latestFilm)
        for update in ownerUpdates {
            notesByFilm[update.film.id] = update.notes
            try persistNotes(update.notes, film: update.film)
            broadcast(.notesChanged(filmId: update.film.id))
        }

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
    ///
    /// With a `client`, a newer call from the same Claude session ends older ones without handing
    /// them events: when Duvan types in the chat, Claude Code moves the running `shot_wait` to the
    /// background, and his Shot Review answers should reach the wait Claude starts next instead.
    public func waitForEvents(filmId: UUID? = nil, seconds: Int = 90, client: WaitClient? = nil) async -> WaitResponse {
        let clampedSeconds = max(1, min(100, seconds))

        if let client {
            let latest = latestWaitSeq[client.id] ?? Int.min
            if client.seq < latest {
                return WaitResponse(
                    hasEvents: false,
                    filmId: filmId,
                    message: WaitResponse.supersededMessage,
                    endReason: "superseded"
                )
            }
            if client.seq > latest {
                latestWaitSeq[client.id] = client.seq
                endWaiters(
                    where: { $0.client?.id == client.id && ($0.client?.seq ?? Int.max) < client.seq },
                    message: WaitResponse.supersededMessage,
                    endReason: "superseded"
                )
            }
        }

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
                    client: client,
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
        var workingNoteIds: [UUID] = []
        for idx in notes.indices {
            // A note carried to another version is delivered only through that version's channel
            // (the same rule Send uses to leave it to that version).
            if notes[idx].status == .sent, notes[idx].imported != true,
               !VideoVersions.isSentFromNewerVersion(notes[idx], ownerId: filmId, films: films) {
                referencedNoteIds.insert(notes[idx].id)
                notes[idx].status = .working
                workingNoteIds.append(notes[idx].id)
                notesMutated = true
            }
        }
        if notesMutated {
            notesByFilm[filmId] = notes
            if let film {
                try? persistNotes(notes, film: film)
            }
            broadcast(.notesChanged(filmId: filmId))
        }

        // Notes carried over from older versions and sent from here live in their owner's notes.json.
        let carriedHere = notesDeliveredThrough(filmId).filter { referencedNoteIds.contains($0.note.id) || $0.note.status == .sent }
        var carriedDelivered: [Note] = []
        var carriedWorking: [UUID: [UUID]] = [:]
        for ownerId in Set(carriedHere.map(\.ownerFilmId)) {
            guard let ownerFilm = films.first(where: { $0.id == ownerId }) else { continue }
            var ownerNotes = notesByFilm[ownerId] ?? []
            let ids = Set(carriedHere.map(\.note.id))
            var touched = false
            for idx in ownerNotes.indices where ids.contains(ownerNotes[idx].id) {
                guard ownerNotes[idx].status == .sent || referencedNoteIds.contains(ownerNotes[idx].id) else { continue }
                if ownerNotes[idx].status == .sent {
                    ownerNotes[idx].status = .working
                    carriedWorking[ownerId, default: []].append(ownerNotes[idx].id)
                    touched = true
                }
                referencedNoteIds.insert(ownerNotes[idx].id)
                carriedDelivered.append(ownerNotes[idx])
            }
            if touched {
                notesByFilm[ownerId] = ownerNotes
                try? persistNotes(ownerNotes, film: ownerFilm)
                broadcast(.notesChanged(filmId: ownerId))
            }
        }

        // Notes from another Mac's `.shotreview` folder reach Claude only after Duvan confirms them (S1).
        // Only notes that are out with Claude go: an old event can still name a note that was reopened,
        // restored from the archive or answered since. An approval event still brings its approved note.
        let approvedIds = Set(events.filter { $0.kind == .noteApproved }.flatMap(\.noteIds))
        let deliveredNotes = (notes.filter { referencedNoteIds.contains($0.id) && $0.imported != true } + carriedDelivered)
            .filter { $0.status == .sent || $0.status == .working || ($0.status == .approved && approvedIds.contains($0.id)) }

        var imagePaths: [String: CompositedNoteImages] = [:]
        if let film {
            let fm = FileManager.default
            let carriedOwner = Dictionary(carriedHere.map { ($0.note.id, $0.ownerFilmId) }, uniquingKeysWith: { first, _ in first })
            for note in deliveredNotes {
                // A carried note's pictures were made in its owner's data folder.
                let imageFilm = carriedOwner[note.id].flatMap { id in films.first { $0.id == id } } ?? film
                let annotatedURL = AppPaths.noteCompositedPNGURL(forMainBlendPath: imageFilm.mainBlendPath, noteId: note.id)
                let cleanURL = AppPaths.noteCleanPNGURL(forMainBlendPath: imageFilm.mainBlendPath, noteId: note.id)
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

        pruneRecentDeliveries(now: now)
        let deliveryId = UUID()
        recentDeliveries[deliveryId] = RecentDelivery(
            filmId: filmId,
            events: events,
            workingNoteIds: workingNoteIds,
            carriedWorking: carriedWorking,
            deliveredAt: now
        )

        return WaitResponse(
            hasEvents: true,
            filmId: filmId,
            events: events,
            notes: deliveredNotes,
            noteImagePaths: imagePaths,
            questions: questions,
            message: nil,
            deliveryId: deliveryId,
            videoContext: film.flatMap { film in
                let shownOn: (UUID) -> Film? = { id in self.films.first { $0.id == id } }
                var contexts = VideoNoteContext.contexts(film: film, notes: deliveredNotes.filter { n in !carriedDelivered.contains { $0.id == n.id } }, shownOn: shownOn)
                // Carried notes are described by the film they are shown on, with their own sources.
                for ownerId in Set(carriedHere.map(\.ownerFilmId)) {
                    guard let owner = self.films.first(where: { $0.id == ownerId }) else { continue }
                    let theirs = carriedDelivered.filter { n in carriedHere.contains { $0.note.id == n.id && $0.ownerFilmId == ownerId } }
                    if let more = VideoNoteContext.contexts(film: owner, notes: theirs, shownOn: shownOn) {
                        contexts = (contexts ?? [:]).merging(more) { first, _ in first }
                    }
                }
                return contexts
            }
        )
    }

    private func pruneRecentDeliveries(now: Date) {
        recentDeliveries = recentDeliveries.filter { now.timeIntervalSince($0.value.deliveredAt) < Self.requeueWindow }
    }

    /// Puts the events of a `shot_wait` reply that never reached Claude back in the inbox, and moves
    /// the notes it marked `working` back to `sent`, so the next `shot_wait` gets them (B4, B5).
    /// Returns `false` for an unknown or expired delivery.
    @discardableResult
    public func requeueDelivery(id deliveryId: UUID) -> Bool {
        pruneRecentDeliveries(now: Date())
        guard let delivery = recentDeliveries.removeValue(forKey: deliveryId) else {
            return false
        }
        let filmId = delivery.filmId
        let film = films.first { $0.id == filmId }

        var channel = channelsByFilm[filmId] ?? ChannelState()
        let queuedIds = Set(channel.inbox.map(\.id))
        channel.inbox = delivery.events.filter { !queuedIds.contains($0.id) } + channel.inbox
        channelsByFilm[filmId] = channel
        if let film {
            try? store.saveChannel(channel, mainBlendPath: film.mainBlendPath)
        }

        var notes = notesByFilm[filmId] ?? []
        let reverted = Set(delivery.workingNoteIds)
        var notesMutated = false
        for idx in notes.indices where reverted.contains(notes[idx].id) && notes[idx].status == .working {
            notes[idx].status = .sent
            notesMutated = true
        }
        if notesMutated {
            notesByFilm[filmId] = notes
            if let film {
                try? persistNotes(notes, film: film)
            }
            broadcast(.notesChanged(filmId: filmId))
        }
        for (ownerId, ids) in delivery.carriedWorking {
            guard let ownerFilm = films.first(where: { $0.id == ownerId }) else { continue }
            var ownerNotes = notesByFilm[ownerId] ?? []
            var touched = false
            for idx in ownerNotes.indices where ids.contains(ownerNotes[idx].id) && ownerNotes[idx].status == .working {
                ownerNotes[idx].status = .sent
                touched = true
            }
            if touched {
                notesByFilm[ownerId] = ownerNotes
                try? persistNotes(ownerNotes, film: ownerFilm)
                broadcast(.notesChanged(filmId: ownerId))
            }
        }
        broadcast(.channelChanged(filmId: filmId))
        logger.log("Put \(delivery.events.count) undelivered event(s) back in the inbox", category: "channel")

        if !channel.inbox.isEmpty {
            wakeWaiters(for: filmId)
        }
        return true
    }

    /// Starts the 3 s grace period after a wait ends, so the Claude pill stays on "waiting" while
    /// Claude starts its next `shot_wait`, and reports the real state once the grace runs out.
    private func noteWaitEnded(filmId: UUID?) {
        let now = Date()
        if let fid = filmId {
            var channel = channelsByFilm[fid] ?? ChannelState()
            channel.lastWaitEndedAt = now
            channelsByFilm[fid] = channel
            // An unloaded placeholder's channel.json was never read: saving would replace it with an empty one.
            if let film = films.first(where: { $0.id == fid }), !isUnloadedPlaceholder(film) {
                try? store.saveChannel(channel, mainBlendPath: film.mainBlendPath)
            }
        } else {
            lastWildcardWaitEndedAt = now
        }
        scheduleGraceExpiryBroadcast(for: filmId)
    }

    private func completeWaiterOnTimeout(waiterId: UUID) {
        guard let waiter = activeWaiters.removeValue(forKey: waiterId) else {
            return
        }
        noteWaitEnded(filmId: waiter.filmId)
        broadcast(.claudeStateChanged(filmId: waiter.filmId, state: claudeConnectionState(for: waiter.filmId)))

        waiter.continuation.resume(
            returning: WaitResponse(
                hasEvents: false,
                filmId: waiter.filmId,
                message: "Nothing from Duvan yet; call shot_wait again."
            )
        )
    }

    /// Ends a `shot_wait` call Claude cancelled, leaving any events in the inbox for the next wait.
    public func cancelWait(client: WaitClient) {
        // Chunks of the cancelled call that are still on their way end at once as well.
        latestWaitSeq[client.id] = max(latestWaitSeq[client.id] ?? Int.min, client.seq + 1)
        endWaiters(
            where: { $0.client?.id == client.id && ($0.client?.seq ?? Int.max) <= client.seq },
            message: WaitResponse.cancelledMessage,
            endReason: "cancelled"
        )
    }

    private func endWaiters(where matches: (ActiveWaiter) -> Bool, message: String, endReason: String) {
        let ended = activeWaiters.values.filter(matches)
        guard !ended.isEmpty else { return }
        for waiter in ended {
            activeWaiters.removeValue(forKey: waiter.id)
            waiter.timeoutTask.cancel()
            // A superseded or cancelled wait is normally followed by a new one right away (B17).
            noteWaitEnded(filmId: waiter.filmId)
            broadcast(.claudeStateChanged(filmId: waiter.filmId, state: claudeConnectionState(for: waiter.filmId)))
            waiter.continuation.resume(
                returning: WaitResponse(
                    hasEvents: false,
                    filmId: waiter.filmId,
                    message: message,
                    endReason: endReason
                )
            )
        }
    }

    private func cancelWaiter(waiterId: UUID) {
        guard let waiter = activeWaiters.removeValue(forKey: waiterId) else {
            return
        }
        waiter.timeoutTask.cancel()
        noteWaitEnded(filmId: waiter.filmId)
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
                throw noteMissingError(noteId)
            }
            return (filmIndex, noteIndex)
        }

        for (filmIndex, film) in films.enumerated() {
            let notes = notesByFilm[film.id] ?? []
            if let noteIndex = notes.firstIndex(where: { $0.id == noteId }) {
                return (filmIndex, noteIndex)
            }
        }
        throw noteMissingError(noteId)
    }

    /// `.noteArchived` when the note is in some film's archive, else `.noteNotFound`.
    private func noteMissingError(_ noteId: UUID) -> HubServiceError {
        archivedNotesByFilm.values.contains { $0.contains { $0.id == noteId } }
            ? .noteArchived(noteId)
            : .noteNotFound(noteId)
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
        // Never waits for the render PC: answer with the cached check, or start one for next time.
        let renderPCStatus = cachedRenderPCStatus?.status
        if renderPCChecker != nil, !isRenderPCStatusFresh {
            Task { _ = await self.renderPCStatus(refresh: true) }
        }
        return HubStatusResponse(
            port: discovery?.port ?? 0,
            bridges: bridges,
            films: summaries,
            queue: queueSummary,
            renderPC: renderPCStatus
        )
    }

    private var isRenderPCStatusFresh: Bool {
        guard let cached = cachedRenderPCStatus else { return false }
        return Date().timeIntervalSince(cached.at) < Self.renderPCStatusTTL
    }

    /// The render PC's state, cached for 30 s (`refresh: true` checks again). Nil when this hub has no checker.
    /// One check runs at a time; callers during a check share its answer.
    public func renderPCStatus(refresh: Bool = false) async -> RenderPCStatus? {
        guard let checker = renderPCChecker else { return nil }
        if !refresh, isRenderPCStatusFresh { return cachedRenderPCStatus?.status }
        if let running = renderPCRefreshTask { return await running.value }
        let checkSettings = settings.renderPC
        let generation = renderPCStatusGeneration
        let task = Task { await checker.status(settings: checkSettings) }
        renderPCRefreshTask = task
        let result = await task.value
        // Settings changed during the check: its answer is about the old address, so it isn't kept.
        if generation == renderPCStatusGeneration {
            cachedRenderPCStatus = (result, Date())
            renderPCRefreshTask = nil
            if result.state == .ready || result.state == .busy {
                startRenderPCHousekeeping()
            }
        }
        return result
    }

    /// Forgets the cached status and any running check, so the next status reflects the current settings.
    private func dropRenderPCStatus() {
        renderPCStatusGeneration += 1
        cachedRenderPCStatus = nil
        renderPCRefreshTask = nil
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
        Film.match(identifier, in: films)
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

        let bridge: BridgeRegistration
        if targetFilm?.isVideo == true {
            // A video has no .blend of its own: the edit goes to the Blender that has the note's source open.
            bridge = try await bridgeForVideoNote(noteId: noteId)
            targetFilm = nil
        } else {
            bridge = try await resolveBridge(
                forFilmIdentifier: targetFilm?.mainBlendPath ?? filmIdentifier
            )
        }

        if targetFilm == nil, !bridge.filepath.isEmpty {
            targetFilm = resolveFilm(bridge.filepath)
        }

        // Shots that live in the .blend open in this Blender, so the bridge can tell which ones an edit
        // touches. With a known film the list is sent even when empty (the open file holds none of its
        // shots), so the bridge doesn't fall back to detecting shots of its own (B15).
        let shotsInBridgeBlend = targetFilm.map { Self.shotsInBlend(bridge.filepath, of: $0) } ?? []
        var result: BridgeExecResult
        if targetFilm != nil {
            let bridgeShots = shotsInBridgeBlend.map {
                BridgeShotRef(
                    id: $0.id.uuidString,
                    name: $0.name,
                    scene: $0.scene,
                    camera: $0.camera,
                    frameStart: $0.frameStart,
                    frameEnd: $0.frameEnd
                )
            }
            result = try await bridgeClient.exec(bridge: bridge, code: code, label: effectiveLabel, shots: bridgeShots)
        } else {
            result = try await bridgeClient.exec(bridge: bridge, code: code, label: effectiveLabel)
        }
        // Bridges from 1.1.0 report affected shots and shared changes themselves; older ones only list datablocks.
        let bridgeReportsShots = result.affectedShots != nil
        let shared = bridgeReportsShots
            ? result.sharedDatablocksChanged
            : BridgeDatablockAnalyzer.sharedDatablocks(from: result.changedDatablocks)
        result.sharedDatablocksChanged = shared

        // Mark the shots the edit touched dirty, and record pending shared datablocks (SPEC §9).
        if let film = targetFilm,
           let filmIndex = films.firstIndex(where: { $0.id == film.id }),
           !result.changedDatablocks.isEmpty {
            var updatedFilm = films[filmIndex]
            var filmMutated = false
            var markedDirtyNames: [String] = []
            let affectedReasons = Dictionary(
                (result.affectedShots ?? []).map { ($0.id, $0.reason) },
                uniquingKeysWith: { first, _ in first }
            )
            // Only shots stored in the .blend this Blender has open can be touched by the edit (B15).
            let editableShotIds = Set(shotsInBridgeBlend.map(\.id))
            for idx in updatedFilm.shots.indices {
                let shot = updatedFilm.shots[idx]
                guard editableShotIds.contains(shot.id) else { continue }
                // Ids, or shot names when the bridge fell back to its own shot detection.
                var reason = affectedReasons[shot.id.uuidString] ?? affectedReasons[shot.name]
                // Bridges before 1.1.0 report no shots: guess from changed camera names. A bridge
                // that reports shots already covers cameras, so no guessing then.
                if reason == nil, !bridgeReportsShots, let cam = shot.camera, !cam.isEmpty,
                   result.changedDatablocks.contains(where: { BridgeDatablockAnalyzer.matchesCamera($0, cameraName: cam) }) {
                    reason = "Camera \"\(cam)\" changed"
                }
                guard let reason else { continue }
                updatedFilm.shots[idx].dirtyPreview = true
                updatedFilm.shots[idx].dirtyFinal = true
                updatedFilm.shots[idx].dirtyReason = "\(effectiveLabel) (\(reason))"
                markedDirtyNames.append(shot.name)
                filmMutated = true
            }
            if !shared.isEmpty {
                for block in shared where !updatedFilm.pendingSharedDatablocks.contains(block) {
                    updatedFilm.pendingSharedDatablocks.append(block)
                    filmMutated = true
                }
            }
            if filmMutated {
                updatedFilm.updatedAt = Date()
                try commitFilm(updatedFilm, at: filmIndex)
                result.shotsMarkedDirty = markedDirtyNames
            }
        }

        // Append changed datablocks to the note when `noteId` is supplied.
        if let noteId, !result.changedDatablocks.isEmpty {
            if let located = try? locateNote(filmId: nil, noteId: noteId) {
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
                    try persistNotes(notes, film: noteFilm)
                    broadcast(.notesChanged(filmId: noteFilm.id))
                }
            }
        }

        logger.log("Executed bridge edit '\(effectiveLabel)' (ok=\(result.ok), datablocks=\(result.changedDatablocks.count))", category: "bridge")
        return result
    }

    /// Shots of `film` stored in the .blend at `blendPath` (all shots when the path is unknown).
    static func shotsInBlend(_ blendPath: String, of film: Film) -> [Shot] {
        guard !blendPath.isEmpty else { return film.shots }
        let target = URL(fileURLWithPath: blendPath).standardizedFileURL.path
        return film.shots.filter {
            URL(fileURLWithPath: FilmStore.absoluteBlendPath($0.blendFile, inFolder: film.folder))
                .standardizedFileURL.path == target
        }
    }

    /// The bridge that has one of a video note's source `.blend` files open. The note is found in any
    /// film: a note carried to a newer version still lives in its own version's notes.
    private func bridgeForVideoNote(noteId: UUID?) async throws -> BridgeRegistration {
        let hint = "This is a video. Pass the note's source .blend path as 'film'."
        guard let noteId, let located = try? locateNote(filmId: nil, noteId: noteId) else {
            throw HubServiceError.validationError(hint)
        }
        let owner = films[located.filmIndex]
        let sources = (notesByFilm[owner.id] ?? [])[located.noteIndex].videoSources ?? []
        guard !sources.isEmpty else { throw HubServiceError.validationError(hint) }
        let bridges = await bridgeClient.listBridges()
        for source in sources {
            let blendPath = FilmStore.absoluteBlendPath(source.blend, inFolder: owner.folder)
            if let bridge = BridgeClient.match(in: bridges, forFilmPath: blendPath) { return bridge }
        }
        let name = URL(fileURLWithPath: sources[0].blend).lastPathComponent
        throw HubServiceError.bridgeUnavailable("\(name) isn't open in Blender. Ask Duvan to open it, then try again.")
    }

    /// A quick look from a video's source `.blend`. Only a Blender that already has that file open can
    /// answer: there is no fallback render, and Duvan's Blender is never asked to open anything.
    public func bridgeLook(source: BridgeLookSource, width: Int? = nil) async throws -> BridgeLookResult {
        let blendName = URL(fileURLWithPath: source.blend).lastPathComponent
        let notOpen = HubServiceError.bridgeUnavailable("\(blendName) isn't open in Blender. Ask Duvan to open it, then look again.")
        let bridges = await bridgeClient.listBridges()
        guard source.blend.hasPrefix("/"), let bridge = BridgeClient.match(in: bridges, forFilmPath: source.blend) else {
            throw notOpen
        }
        let resolvedWidth = max(160, min(3840, width ?? 1280))
        let looksDir = AppPaths.looksDir(forMainBlendPath: source.blend)
        try FileManager.default.createDirectory(at: looksDir, withIntermediateDirectories: true)
        // Scene and camera both name the file: split halves (S4L / S4R) share a scene and a frame.
        let lookName = [source.scene, source.camera].compactMap { $0 }.joined(separator: "_")
        let outURL = AppPaths.lookPNGURL(
            forMainBlendPath: source.blend,
            shotName: lookName.isEmpty ? "source" : lookName,
            frame: source.frame
        )
        let lookRes: BridgeLookResult
        do {
            lookRes = try await bridgeClient.look(
                bridge: bridge, camera: source.camera, scene: source.scene,
                frame: source.frame, width: resolvedWidth, path: outURL.path
            )
        } catch {
            throw HubServiceError.bridgeUnavailable("Blender Bridge look failed (\(error.localizedDescription)).")
        }
        guard lookRes.ok, FileManager.default.fileExists(atPath: lookRes.path) else {
            throw HubServiceError.bridgeUnavailable(lookRes.error ?? "Bridge look did not produce an image.")
        }
        return BridgeLookResult(
            ok: true, path: lookRes.path, camera: lookRes.camera ?? source.camera,
            frame: source.frame, width: resolvedWidth, source: "bridge"
        )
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
        // One look at the bridges folder: the shot's file, else the film's main file, else the only bridge.
        let bridges = await bridgeClient.listBridges()
        let matchedBridge = BridgeClient.match(in: bridges, forFilmPath: shotBlendPath)
            ?? BridgeClient.match(in: bridges, forFilmPath: film.mainBlendPath)
            ?? BridgeClient.match(in: bridges, forFilmPath: nil)

        if let bridge = matchedBridge {
            do {
                let lookRes = try await bridgeClient.look(
                    bridge: bridge,
                    camera: shot.camera,
                    scene: nil,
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
                if film.isVideo {
                    throw HubServiceError.validationError("This is a video. Pass the note's source .blend path as 'film'.")
                }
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

    /// Detects the shots of a film's main `.blend` and of each extra `.blend` that still exists.
    private func detectFilmShots(
        mainBlendPath: String,
        folder: String,
        extraBlendFiles: [String]
    ) async throws -> (main: DetectedFilmInfo, byFile: [(blendFile: String, shots: [DetectedShot])]) {
        let main = try await detectShotsForBlend(at: mainBlendPath)
        var byFile: [(blendFile: String, shots: [DetectedShot])] = [
            (blendFile: FilmStore.relativeBlendPath(mainBlendPath, relativeToFolder: folder), shots: main.shots)
        ]
        for extraRel in extraBlendFiles {
            let absExtra = FilmStore.absoluteBlendPath(extraRel, inFolder: folder)
            if FileManager.default.fileExists(atPath: absExtra) {
                byFile.append((blendFile: extraRel, shots: try await detectShotsForBlend(at: absExtra).shots))
            }
        }
        return (main, byFile)
    }

    /// Applies a detection to a film: the main file's frame rate and resolution, and the detected
    /// shots merged into the film's existing ones (ids, revisions and settings kept).
    private static func applyDetection(
        _ detection: (main: DetectedFilmInfo, byFile: [(blendFile: String, shots: [DetectedShot])]),
        to film: inout Film
    ) {
        film.fps = detection.main.fps
        film.fpsBase = detection.main.fpsBase
        film.resolution = Resolution(width: detection.main.resolutionWidth, height: detection.main.resolutionHeight)
        film.shots = FilmStore.mergeDetectedShots(existing: film.shots, detectedByFile: detection.byFile)
    }

    public func openFilm(at rawPath: String, focusUI: Bool = true) async throws -> Film {
        if VideoProbe.isVideoPath(rawPath) {
            return try await openVideo(at: rawPath, map: nil, focusUI: focusUI).film
        }
        let blendURL = URL(fileURLWithPath: rawPath).standardizedFileURL
        let standardizedPath = blendURL.path
        guard blendURL.pathExtension.lowercased() == "blend",
              FileManager.default.fileExists(atPath: standardizedPath)
        else {
            throw HubServiceError.invalidBlendPath(standardizedPath)
        }

        let folderPath = blendURL.deletingLastPathComponent().path
        let filmName = blendURL.deletingPathExtension().lastPathComponent

        // Check in-memory first, then on-disk `.shotreview/<stem>/film.json`.
        var existingFilm = films.first { $0.mainBlendPath == standardizedPath }
        var loadedFromDisk = false
        var foreignFilm = false
        if existingFilm == nil, let diskFilm = try store.loadFilm(mainBlendPath: standardizedPath) {
            let adopted = adoptLoadedFilm(diskFilm, mainBlendPath: standardizedPath)
            existingFilm = adopted.film
            foreignFilm = adopted.foreign
            loadedFromDisk = true
        }

        let detection = try await detectFilmShots(
            mainBlendPath: standardizedPath,
            folder: folderPath,
            extraBlendFiles: existingFilm?.extraBlendFiles ?? []
        )

        let now = Date()
        // A new film starts with an empty channel even if an old channel.json is lying around.
        let channelUntrusted = foreignFilm || existingFilm == nil
        var film = existingFilm ?? Film(
            name: filmName,
            mainBlendPath: standardizedPath,
            folder: folderPath,
            previewSettings: settings.defaultPreviewSettings,
            renderWithUserAddons: false,
            revision: 1,
            createdAt: now,
            updatedAt: now
        )
        Self.applyDetection(detection, to: &film)
        film.updatedAt = now

        try persistFilm(film)
        upsertFilmInMemoryAndLibrary(film, openedAt: now)

        if loadedFromDisk || notesByFilm[film.id] == nil {
            loadNotesAndChannel(for: film, foreign: channelUntrusted)
        }

        logger.log("Opened film '\(film.name)' (\(film.shots.count) shots, strategy=\(detection.main.strategy))")
        broadcast(.filmsChanged(films))
        if focusUI {
            broadcast(.filmFocused(film))
        }
        return film
    }

    // MARK: - Video Items

    static let videoRefusal = "This is a video. Ask Claude to export a new version instead of rendering it in Shot Review."

    private func refuseVideo(_ film: Film?) throws {
        if film?.isVideo == true {
            throw HubServiceError.validationError(Self.videoRefusal)
        }
    }

    private static func canonicalJSON(_ map: VideoMap?) -> Data? {
        guard let map else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(map)
    }

    /// Opens an exported film video. The map is the inline one (written to a `<stem>.shotmap.json`
    /// sidecar, trashing a differing one), else the one already stored in film.json, else the sidecar,
    /// else none (a plain video).
    /// Hard map errors throw before anything is written.
    @discardableResult
    public func openVideo(
        at rawPath: String,
        map inlineMap: VideoMap?,
        focusUI: Bool = true,
        resolvePrevious: Bool = true
    ) async throws -> OpenVideoResult {
        let videoURL = URL(fileURLWithPath: rawPath).standardizedFileURL
        let path = videoURL.path
        let fm = FileManager.default
        guard VideoProbe.isVideoPath(path), fm.fileExists(atPath: path) else {
            throw HubServiceError.invalidBlendPath(path)
        }

        let info: VideoInfo
        do {
            info = try await VideoProbe.probe(videoURL)
        } catch {
            throw HubServiceError.validationError("Could not read \(videoURL.lastPathComponent) as a video: \(error.localizedDescription)")
        }

        let sidecarURL = AppPaths.sidecarMapURL(forVideoPath: path)
        var chosen: VideoMap?
        var extraWarnings: [VideoMapWarning] = []
        let inlineGiven = inlineMap != nil
        var sidecarData: Data?
        if fm.fileExists(atPath: sidecarURL.path) {
            sidecarData = try? Data(contentsOf: sidecarURL)
        }
        // The map this item already keeps in its film.json. Only an inline map replaces it: a sidecar
        // edited on disk does nothing until Claude's next `shot_open` with a map (spec Call 3), so the
        // sidecar is read only when there is no stored map yet.
        // A stored map from a film.json this Mac didn't save (S1) is used all the same, but flagged
        // `foreignMap` until Claude sends a map: nothing here has checked where it came from.
        let memoryFilm = films.first(where: { $0.mainBlendPath == path })
        var storedMap = memoryFilm?.video?.map
        var storedMapIsForeign = storedMap != nil && memoryFilm?.video?.warnings.contains { $0.code == "foreignMap" } == true
        if storedMap == nil, var diskFilm = (try? store.loadFilm(mainBlendPath: path)) ?? nil, let diskMap = diskFilm.video?.map {
            storedMap = diskMap
            storedMapIsForeign = diskFilm.video?.warnings.contains { $0.code == "foreignMap" } == true
            // Trusted like `adoptLoadedFilm` does: as the film at the place it is opened from.
            diskFilm.mainBlendPath = path
            diskFilm.folder = videoURL.deletingLastPathComponent().path
            if !trust.trusts(diskFilm) { storedMapIsForeign = true }
        }
        var usingStored = false
        if let inlineMap {
            chosen = inlineMap
        } else if let storedMap {
            chosen = storedMap
            usingStored = true
        } else if fm.fileExists(atPath: sidecarURL.path) {
            if let sidecarData, let parsed = try? VideoMapValidator.parse(sidecarData) {
                chosen = parsed
            } else {
                extraWarnings.append(.init(
                    code: "unreadableSidecar",
                    message: "\(sidecarURL.lastPathComponent) could not be read, so the video opened without a map."
                ))
            }
        }

        var validatedMap: VideoMap?
        var warnings: [VideoMapWarning] = []
        if let chosen {
            do {
                let result = try VideoMapValidator.validate(chosen, videoFrameCount: info.frameCount) { fm.fileExists(atPath: $0) }
                validatedMap = result.map
                warnings = result.warnings
            } catch {
                if inlineGiven {
                    throw HubServiceError.validationError("The map was refused: \(error.localizedDescription)")
                }
                // Only a stored map can get here: a sidecar already passed these hard checks in `parse`.
                extraWarnings.append(.init(code: "storedMapInvalid", message: "The map Shot Review had stored no longer fits this video, so it opened without a map: \(error.localizedDescription)."))
            }
        }
        if usingStored, storedMapIsForeign, validatedMap != nil {
            warnings.append(.init(
                code: "foreignMap",
                message: "This video's map came from another Mac or another folder and hasn't been checked. Ask Claude to open the video again with its map."
            ))
        }
        warnings += extraWarnings

        // The earlier version this map points at, when it can be trusted (see `resolvePreviousVideo`).
        var linkedPreviousId: UUID?
        var previousChosen = false
        if resolvePrevious, let validatedMap {
            previousChosen = true
            if let previous = validatedMap.previous, !previous.isEmpty {
                let ownId = films.first { $0.mainBlendPath == path }?.id
                let outcome = await resolvePreviousVideo(previous, videoURL: videoURL, ownFilmId: ownId)
                linkedPreviousId = outcome.filmId
                if let warning = outcome.warning { warnings.append(warning) }
            }
        }

        // Everything is valid: now it is safe to write.
        if let inlineMap {
            let existingMap = sidecarData.flatMap { try? VideoMapValidator.parse($0) }
            let same = existingMap != nil && Self.canonicalJSON(existingMap) == Self.canonicalJSON(inlineMap)
            if !same {
                if fm.fileExists(atPath: sidecarURL.path) {
                    do { try trashItem(sidecarURL) } catch {
                        throw HubServiceError.validationError("Could not move the old \(sidecarURL.lastPathComponent) to the Trash: \(error.localizedDescription). Nothing was changed.")
                    }
                }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try AtomicStore.writeAtomic(data: try encoder.encode(inlineMap), to: sidecarURL)
            }
        }

        let now = Date()
        var existingFilm = films.first { $0.mainBlendPath == path }
        var loadedFromDisk = false
        var foreignFilm = false
        // A placeholder made while the drive was unmounted knows nothing: reload the saved film instead.
        let isPlaceholder = existingFilm?.video?.missing == true && existingFilm?.shots.isEmpty == true
        if existingFilm == nil || isPlaceholder, let diskFilm = try store.loadFilm(mainBlendPath: path) {
            let adopted = adoptLoadedFilm(diskFilm, mainBlendPath: path)
            existingFilm = adopted.film
            foreignFilm = adopted.foreign
            loadedFromDisk = true
        }
        let oldMap = existingFilm?.video?.map
        let oldInfo = existingFilm?.video?.info

        var item = VideoItemInfo(
            info: info,
            map: validatedMap,
            warnings: warnings,
            previousFilmId: previousChosen ? linkedPreviousId : existingFilm?.video?.previousFilmId,
            changedSinceNotes: existingFilm?.video?.changedSinceNotes ?? false,
            missing: false
        )
        if let oldInfo,
           oldInfo.fileSize != info.fileSize
            // film.json stores whole seconds, so compare at that resolution.
            || Int64(oldInfo.modifiedAt.timeIntervalSince1970.rounded(.down)) != Int64(info.modifiedAt.timeIntervalSince1970.rounded(.down)) || oldInfo.frameCount != info.frameCount {
            item.changedSinceNotes = true
        }

        let channelUntrusted = foreignFilm || existingFilm == nil
        var film = existingFilm ?? Film(
            name: videoURL.deletingPathExtension().lastPathComponent,
            mainBlendPath: path,
            folder: videoURL.deletingLastPathComponent().path,
            createdAt: now,
            updatedAt: now,
            kind: .video
        )
        film.kind = .video
        film.fps = info.fps
        film.fpsBase = info.fpsBase
        film.resolution = Resolution(width: info.width, height: info.height)
        film.video = item
        film.shots = VideoSourceResolver.tiledShots(map: validatedMap, videoFrameCount: info.frameCount, existing: film.shots)
        film.updatedAt = now

        try persistFilm(film)
        upsertFilmInMemoryAndLibrary(film, openedAt: now)
        if loadedFromDisk || notesByFilm[film.id] == nil {
            loadNotesAndChannel(for: film, foreign: channelUntrusted)
        }
        if existingFilm != nil, Self.canonicalJSON(oldMap) != Self.canonicalJSON(validatedMap),
           let index = films.firstIndex(where: { $0.id == film.id }) {
            try remapNotesAfterMapChange(filmIndex: index, oldMap: oldMap, newMap: validatedMap)
        }

        logger.log("Opened video '\(film.name)' (\(info.frameCount) frames, mapped=\(validatedMap != nil), \(warnings.count) warning(s))")
        broadcast(.filmsChanged(films))
        if focusUI {
            broadcast(.filmFocused(film))
        }
        return OpenVideoResult(film: film, warnings: warnings)
    }

    /// The frame map of a video film changed. A note stays on its video frame (the picture Duvan marked
    /// has not moved), so what changes is where that frame comes from in Blender: unsent notes are
    /// re-resolved silently, sent ones keep what Claude was told and get a `mapNotice`.
    func remapNotesAfterMapChange(filmIndex: Int, oldMap: VideoMap?, newMap: VideoMap?) throws {
        let film = films[filmIndex]
        guard film.isVideo, var notes = notesByFilm[film.id], !notes.isEmpty else { return }
        var changed = false
        for idx in notes.indices {
            var note = notes[idx]
            // The shots were tiled again from the new map; keep each note in the shot that now holds its frame.
            if let shot = film.shots.first(where: { $0.frameStart <= note.blendFrame && note.blendFrame <= $0.frameEnd }) {
                note.shotId = shot.id
            }
            let fresh = Self.resolveVideoSources(film: film, videoFrame: note.blendFrame, rangeEnd: note.rangeEnd, drawing: note.drawing)
            if note.status.isUnsent {
                note.videoSources = fresh
                note.mapNotice = nil
            } else if fresh != (note.videoSources ?? []) {
                note.mapNotice = Self.mapNotice(for: fresh)
            }
            if note != notes[idx] {
                notes[idx] = note
                changed = true
            }
        }
        guard changed else { return }
        notesByFilm[film.id] = notes
        try persistNotes(notes, film: film)
        broadcast(.notesChanged(filmId: film.id))
    }

    static func resolveVideoSources(
        film: Film,
        videoFrame: Int,
        rangeEnd: Int? = nil,
        drawing: [DrawingShape]
    ) -> [VideoNoteSource] {
        guard let map = film.video?.map else { return [] }
        return VideoSourceResolver.sources(in: map, videoFrame: videoFrame, rangeEnd: rangeEnd, drawing: drawing)
    }

    static func mapNotice(for sources: [VideoNoteSource]) -> String {
        guard !sources.isEmpty else { return "Map changed — this frame is no longer mapped" }
        let described = sources.map { "\(($0.blend as NSString).lastPathComponent) f \($0.blendFrame)" }
        return "Map changed — source is now \(described.joined(separator: ", "))"
    }

    /// Relinks a film whose main `.blend` file was moved or renamed on disk (SPEC §7). A video film is
    /// relinked to its moved video file instead (same id, notes and data folder; its map stays as it was),
    /// and the file is read again, so its frame rate, size and frame count are the real ones.
    @discardableResult
    public func relinkFilm(filmId: UUID, newBlendPath: String) async throws -> Film {
        guard let current = films.first(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        guard current.isVideo else { return try relinkFilmFiles(filmId: filmId, newBlendPath: newBlendPath) }

        // Read the video before anything changes: a file that can't be read is refused, nothing moved.
        let newURL = URL(fileURLWithPath: newBlendPath).standardizedFileURL
        guard VideoProbe.isVideoPath(newURL.path), FileManager.default.fileExists(atPath: newURL.path) else {
            throw HubServiceError.invalidBlendPath(newURL.path)
        }
        do {
            _ = try await VideoProbe.probe(newURL)
        } catch {
            throw HubServiceError.validationError("Could not read \(newURL.lastPathComponent) as a video: \(error.localizedDescription) Nothing was changed.")
        }
        let relinked = try relinkFilmFiles(filmId: filmId, newBlendPath: newBlendPath)
        // The open path probes the file, lays the stored map over its real frames again and flags a
        // video that differs from the one the notes were made on. The version link stays as it was.
        do {
            return try await openVideo(at: relinked.mainBlendPath, map: nil, focusUI: false, resolvePrevious: false).film
        } catch {
            logger.log("Relinked '\(relinked.name)' but could not read it again: \(error.localizedDescription)", category: "hub")
            return relinked
        }
    }

    /// The file and library side of `relinkFilm`, in one step with no suspension.
    /// Updates `mainBlendPath`, `folder`, `name`, and `films.json`, moves `.shotreview/<stem>/`
    /// along with it, rebases extra `.blend` paths onto the new folder, and re-saves `film.json`,
    /// `notes.json`, and `channel.json` preserving all shots and notes.
    ///
    /// Safety: refuses a `.blend` that another film already uses, refuses to merge into an existing
    /// data folder, throws (changing nothing) if the data folder cannot be moved, and moves the data
    /// folder back if saving fails afterwards.
    @discardableResult
    private func relinkFilmFiles(filmId: UUID, newBlendPath: String) throws -> Film {
        guard let index = films.firstIndex(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }

        let fm = FileManager.default
        let newURL = URL(fileURLWithPath: newBlendPath).standardizedFileURL
        let newPath = newURL.path
        // A video is pointed at its moved video file, a film at its moved .blend; never one for the other.
        let isVideo = films[index].isVideo
        let rightKind = isVideo ? VideoProbe.isVideoPath(newPath) : newURL.pathExtension.lowercased() == "blend"
        guard rightKind, fm.fileExists(atPath: newPath) else {
            throw HubServiceError.invalidBlendPath(newPath)
        }
        let fileKind = isVideo ? "video" : ".blend file"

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
                    "\(newURL.lastPathComponent) is already open as the film \"\(other.name)\". Choose a different \(fileKind)."
                )
            }
            if let existing = try? store.loadFilm(mainBlendPath: newPath), existing.id != filmId {
                throw HubServiceError.validationError(
                    "\(newURL.lastPathComponent) already has its own Shot Review film (\"\(existing.name)\"). Choose a different \(fileKind)."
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

        // 2b. A video kept as a placeholder while its drive was unplugged never loaded its film.json,
        //     notes or channel. Load them from its data folder at the new place now; never save the empty
        //     placeholder over them. Nothing to load: put the data folder back and change nothing.
        let wasPlaceholder = isUnloadedPlaceholder(films[index])
        if wasPlaceholder {
            guard let diskFilm = (try? store.loadFilm(mainBlendPath: newPath)) ?? nil,
                  diskFilm.isVideo, diskFilm.id == filmId
            else {
                if movedDataDir {
                    try? fm.moveItem(at: newDataDir, to: oldDataDir)
                }
                throw HubServiceError.validationError(
                    "Shot Review couldn't find this video's notes next to \(newURL.lastPathComponent), so nothing was changed. Drop the video on Shot Review to open it again."
                )
            }
            let adopted = adoptLoadedFilm(diskFilm, mainBlendPath: newPath)
            film = adopted.film
            film.id = filmId
            loadNotesAndChannel(for: film, foreign: adopted.foreign)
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

        if isVideo {
            // A video's segments name the absolute .blend files the map points at: they stay as they are.
            film.video?.missing = false
        } else {
            for shotIdx in film.shots.indices {
                film.shots[shotIdx].blendFile = rebasedBlendPath(film.shots[shotIdx].blendFile)
            }
            film.extraBlendFiles = film.extraBlendFiles.map(rebasedBlendPath)
        }

        film.mainBlendPath = newPath
        film.folder = newFolder
        film.name = newName
        film.updatedAt = Date()

        let currentNotes = notesByFilm[film.id] ?? []
        let currentChannel = channelsByFilm[film.id] ?? ChannelState()

        do {
            try persistFilm(film)
            try persistNotes(currentNotes, film: film)
            try store.saveChannel(currentChannel, mainBlendPath: film.mainBlendPath)
        } catch {
            if wasPlaceholder {
                // Still the placeholder in memory: forget the notes loaded above so a retry loads them again.
                notesByFilm[filmId] = nil
                channelsByFilm[filmId] = nil
            }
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
        if wasPlaceholder {
            // Its version links came back with it: other versions' carried notes change too.
            broadcast(.filmsChanged(films))
        }
        return film
    }

    /// A video kept as a placeholder because its drive was unplugged at launch: its film.json, notes and
    /// channel were never loaded, so nothing of it may be saved over the real files.
    private func isUnloadedPlaceholder(_ film: Film) -> Bool {
        film.isVideo && notesByFilm[film.id] == nil
    }

    /// A video that was missing (its drive unplugged, so it may be an empty placeholder) whose file is
    /// back at the same path: load it again through the open path, so its shots, map, previous link and
    /// notes return. Returns nil when the video isn't missing or its file still isn't there.
    @discardableResult
    public func reloadVideoIfBack(filmId: UUID) async throws -> Film? {
        guard let film = films.first(where: { $0.id == filmId }), film.isVideo, film.video?.missing == true,
              FileManager.default.fileExists(atPath: film.mainBlendPath)
        else { return nil }
        return try await openVideo(at: film.mainBlendPath, map: nil, focusUI: false).film
    }

    /// Every video still shown as missing whose file is there again (its drive was plugged back in) is
    /// loaded again, selected or not. Called when a volume mounts or the app comes forward, never on a timer.
    /// Returns the ids of the videos that came back.
    @discardableResult
    public func reloadMissingVideos() async -> [UUID] {
        var reloaded: [UUID] = []
        for id in films.filter({ $0.isVideo && $0.video?.missing == true }).map(\.id) {
            do {
                if try await reloadVideoIfBack(filmId: id) != nil { reloaded.append(id) }
            } catch {
                logger.log("Could not reload video \(id.uuidString) after its file came back: \(error.localizedDescription)", category: "hub")
            }
        }
        return reloaded
    }

    /// Takes a film out of the library (M6). Nothing on disk is touched: the `.blend` files and
    /// `.shotreview/<stem>/` (film.json, notes, renders) stay, so opening the `.blend` again brings
    /// the film back with its shots and notes.
    ///
    /// Refuses while one of the film's renders is queued or running, so a job never finishes
    /// for a film the hub no longer knows. A `shot_wait` for this film ends with a message.
    public func removeFilm(filmId: UUID) async throws {
        guard let index = films.firstIndex(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        let film = films[index]

        let busyJobs = await renderQueue.getJobs().filter {
            $0.filmId == filmId && ($0.status == .queued || $0.status == .running)
        }
        guard busyJobs.isEmpty else {
            throw HubServiceError.validationError(
                "\(film.name) still has \(busyJobs.count) render(s) queued or running. Cancel them in Renders, then remove the film."
            )
        }

        var entries = store.loadFilmLibrary()
        entries.removeAll { $0.id == filmId || $0.mainBlendPath == film.mainBlendPath }
        try store.saveFilmLibrary(entries)

        films.remove(at: index)
        notesByFilm.removeValue(forKey: filmId)
        archivedNotesByFilm.removeValue(forKey: filmId)
        archiveLockedFilmIds.remove(filmId)
        channelsByFilm.removeValue(forKey: filmId)
        recentDeliveries = recentDeliveries.filter { $0.value.filmId != filmId }
        graceExpiryTasks.removeValue(forKey: filmId.uuidString)?.cancel()

        endWaiters(
            where: { $0.filmId == filmId },
            message: "\(film.name) was removed from Shot Review's library. Ask Duvan which film to review next.",
            endReason: "filmRemoved"
        )

        logger.log("Removed film '\(film.name)' from the library (files left on disk: \(film.mainBlendPath))")
        broadcast(.filmsChanged(films))
    }

    public func addExtraBlend(filmId: UUID, rawPath: String) async throws -> Film {
        guard let index = films.firstIndex(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        try refuseVideo(films[index])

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

        try commitFilm(film, at: index)
        logger.log("Added extra blend '\(relPath)' to film '\(film.name)' (+\(mergedForFile.count) shots)")
        return film
    }

    public func redetectShots(filmId: UUID) async throws -> Film {
        guard let index = films.firstIndex(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        try refuseVideo(films[index])

        var film = films[index]
        let detection = try await detectFilmShots(
            mainBlendPath: film.mainBlendPath,
            folder: film.folder,
            extraBlendFiles: film.extraBlendFiles
        )
        Self.applyDetection(detection, to: &film)
        film.updatedAt = Date()

        try commitFilm(film, at: index)
        logger.log("Re-detected shots for '\(film.name)' (\(film.shots.count) shots)")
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
        // A video's segments are tiled from its map so film frame n stays video frame n + 1:
        // they can't be turned off, split or moved.
        if patch.enabled != nil || patch.splitAtFrame != nil || patch.order != nil {
            try refuseVideo(film)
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
        try commitFilm(film, at: filmIndex)
        return film
    }

    public func updateSettings(_ patch: PatchSettingsRequest) throws -> AppSettings {
        // Validate first so a bad address leaves every other field in the patch unapplied.
        var renderPCAddress: String?
        if let raw = patch.renderPCAddress {
            guard let address = RenderPCSettings.normalizedAddress(raw) else {
                throw HubServiceError.invalidSettings("Enter the render PC's address like http://render-pc:8080.")
            }
            renderPCAddress = address
        }
        var renderPCRendersRoot: String?
        if let raw = patch.renderPCRendersRoot {
            let root = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard RenderPCSettings.isUsableRendersRoot(root) else {
                throw HubServiceError.invalidSettings("Enter the render PC's renders folder like D:/Flamenco/renders.")
            }
            renderPCRendersRoot = root
        }
        var renderPCSharePath: String?
        if let raw = patch.renderPCSharePath {
            guard let path = RenderPCSettings.normalizedSharePath(raw) else {
                throw HubServiceError.invalidSettings(
                    "Enter the folder where the Renders share appears on this Mac, like /Volumes/Renders."
                )
            }
            renderPCSharePath = path
        }
        let renderPCBefore = settings.renderPC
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
        if let previewTarget = patch.previewTarget {
            settings.previewTarget = previewTarget
        }
        if let finalTarget = patch.finalTarget {
            settings.finalTarget = finalTarget
        }
        if let renderPCAddress {
            settings.renderPC.address = renderPCAddress
        }
        if let renderPCSharePath {
            settings.renderPC.sharePath = renderPCSharePath
        }
        if let renderPCRendersRoot {
            settings.renderPC.rendersRoot = renderPCRendersRoot
        }
        if settings.renderPC != renderPCBefore {
            dropRenderPCStatus()
        }
        if let voiceReactionDelay = patch.voiceReactionDelay {
            settings.voiceReactionDelay = VoiceNoteTiming.clampedReactionDelay(voiceReactionDelay)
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
        // Saving would put the empty placeholder over the real film.json.
        guard !isUnloadedPlaceholder(film) else {
            throw HubServiceError.validationError("Shot Review hasn't loaded this video yet. Connect its drive and try again.")
        }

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
        try commitFilm(film, at: filmIndex)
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
        try refuseVideo(initialFilm)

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
        try commitFilm(updatedFilm, at: filmIndex)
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
        try await enqueueBatch(kind: .preview, filmId: filmId, shotIdentifiers: shotIdentifiers, includeAllEnabled: false)
    }

    /// Marks every enabled shot dirty, clears pending shared datablocks, and queues a fresh preview batch.
    /// The marks and the new revision are saved together, once.
    public func markAllShotsDirtyAndPreview(filmId: UUID) async throws -> [RenderJob] {
        try await enqueueBatch(kind: .preview, filmId: filmId, shotIdentifiers: nil, includeAllEnabled: false) { film in
            let reason = film.pendingSharedDatablocks.isEmpty
                ? "Re-render all shots"
                : "Shared datablocks changed: \(film.pendingSharedDatablocks.joined(separator: ", "))"
            for idx in film.shots.indices where film.shots[idx].enabled {
                film.shots[idx].dirtyPreview = true
                film.shots[idx].dirtyFinal = true
                film.shots[idx].dirtyReason = reason
            }
            film.pendingSharedDatablocks = []
        }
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
            try commitFilm(film, at: filmIndex)
        }
        return film
    }

    /// Queues final renders for the requested shots, all enabled shots (`all == true`),
    /// or defaults to enabled shots that are dirty or have no final yet.
    public func queueFinals(
        filmId: UUID,
        shotIdentifiers: [String]? = nil,
        all: Bool = false,
        renderOn: RenderTarget? = nil
    ) async throws -> [RenderJob] {
        try await enqueueBatch(kind: .final, filmId: filmId, shotIdentifiers: shotIdentifiers, includeAllEnabled: all, renderOn: renderOn)
    }

    /// Shared by preview and final batches: picks the shots, gives the batch a new film revision,
    /// saves the film once (with `prepare`'s changes, if any), takes one live snapshot per `.blend`
    /// and queues one job per shot.
    private func enqueueBatch(
        kind: RenderJobKind,
        filmId: UUID,
        shotIdentifiers: [String]?,
        includeAllEnabled: Bool,
        renderOn: RenderTarget? = nil,
        prepare: ((inout Film) -> Void)? = nil
    ) async throws -> [RenderJob] {
        guard let requested = films.first(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        try refuseVideo(requested)
        let existingJobs = await renderQueue.getJobs().filter { $0.filmId == filmId && $0.kind == kind }

        // Read the film after awaiting the render queue (actor reentrancy); nothing below awaits
        // until the film is saved.
        guard let filmIndex = films.firstIndex(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }
        var film = films[filmIndex]
        prepare?(&film)

        let targetShots = selectTargetShots(
            in: film,
            identifiers: shotIdentifiers,
            includeAllEnabled: includeAllEnabled,
            kind: kind
        )
        guard !targetShots.isEmpty else {
            if prepare != nil {
                film.updatedAt = Date()
                try commitFilm(film, at: filmIndex)
            }
            return []
        }

        let targetRev = Self.advanceRevision(of: &film, for: kind, targetShots: targetShots, existingJobs: existingJobs)
        film.updatedAt = Date()
        try commitFilm(film, at: filmIndex)

        let snapshotsByBlend = await captureBatchSnapshots(for: film, shots: targetShots, revision: targetRev)
        let priority = kind == .preview ? settings.previewPriority : settings.finalPriority
        let target = renderOn ?? (kind == .preview ? settings.previewTarget : settings.finalTarget)

        let newJobs = targetShots.map { shot -> RenderJob in
            let absBlend = FilmStore.absoluteBlendPath(shot.blendFile, inFolder: film.folder)
            return RenderJob(
                filmId: film.id,
                shotId: shot.id,
                shotName: shot.name,
                kind: kind,
                revision: targetRev,
                status: .queued,
                priority: priority,
                totalFrames: shot.frameCount,
                snapshotPath: snapshotsByBlend[absBlend],
                target: target
            )
        }

        let enqueued = await renderQueue.enqueue(newJobs)
        logger.log("Queued \(enqueued.count) \(kind.rawValue) job(s) for '\(film.name)' (rev \(targetRev))", category: "render")
        return enqueued
    }

    /// Picks the revision for a new batch and bumps `film.revision` to it.
    /// Previews: above every preview revision of the film's shots and preview jobs (the first batch
    /// uses the film's revision). Finals: above the target shots' final revisions and their
    /// non-queued final jobs, else the film's current revision.
    private static func advanceRevision(
        of film: inout Film,
        for kind: RenderJobKind,
        targetShots: [Shot],
        existingJobs: [RenderJob]
    ) -> Int {
        switch kind {
        case .preview:
            let maxShotRev = film.shots.compactMap(\.previewRev).max() ?? 0
            let maxJobRev = existingJobs.map(\.revision).max() ?? 0
            let maxExistingRev = max(maxShotRev, maxJobRev)
            film.revision = maxExistingRev == 0
                ? max(1, film.revision)
                : max(film.revision + 1, maxExistingRev + 1)
        case .final:
            let targetShotIds = Set(targetShots.map(\.id))
            let maxShotRev = targetShots.compactMap(\.finalRev).max() ?? 0
            let maxNonQueuedJobRev = existingJobs
                .filter { targetShotIds.contains($0.shotId) && $0.status != .queued }
                .map(\.revision)
                .max() ?? 0
            let maxExistingRev = max(maxShotRev, maxNonQueuedJobRev)
            if film.revision <= maxExistingRev {
                film.revision = maxExistingRev + 1
            }
        }
        return film.revision
    }

    public func cancelJob(id: UUID) async throws -> RenderJob {
        try await renderQueue.cancelJob(id: id)
    }

    public func pauseJob(id: UUID) async throws -> RenderJob {
        try await renderQueue.pauseJob(id: id)
    }

    /// Takes a render PC job back and runs it on this Mac.
    public func moveJobToThisMac(id: UUID) async throws -> RenderJob {
        try await renderQueue.moveToThisMac(id: id)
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
            return enabled.filter(\.needsPreview)
        case .final:
            return enabled.filter(\.needsFinal)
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
            try commitFilm(film, at: filmIndex)
        } catch {
            logger.log("Failed saving film.json after render for \(film.name): \(error.localizedDescription)", category: "render")
            return
        }

        if event.kind == .preview {
            recordFixRevisions(film: film, event: event)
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

    /// Stamps `fixedInRev` on fixed notes of this shot with the first preview queued after the fix,
    /// so Check Fixes compares the frame the note was made on with the render that shows the fix.
    private func recordFixRevisions(film: Film, event: ShotRenderedEvent) {
        var notes = notesByFilm[film.id] ?? []
        var changed = false
        for idx in notes.indices {
            let note = notes[idx]
            guard note.shotId == event.shotId,
                  note.status == .fixed || note.status == .approved,
                  note.fixedInRev == nil,
                  let fixedAt = note.fixedAt,
                  event.jobCreatedAt >= fixedAt,
                  event.revision > note.madeOnRev
            else { continue }
            notes[idx].fixedInRev = event.revision
            notes[idx].fixedInRevRendered = true
            changed = true
        }
        guard changed else { return }
        notesByFilm[film.id] = notes
        do {
            try persistNotes(notes, film: film)
        } catch {
            logger.log("Failed saving notes.json after preview for \(film.name): \(error.localizedDescription)", category: "notes")
        }
        broadcast(.notesChanged(filmId: film.id))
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

        // First run of a build with the S1 check: the films already in this Mac's library (and
        // their notes) were made here, so adopt them as local before anything is checked.
        let storedTrust = store.loadTrust()
        trust = storedTrust ?? LocalTrustRecord()
        let adoptLegacyData = !trust.legacyDataAdopted

        let entries = store.loadFilmLibrary()
        films = []
        for entry in entries {
            guard let diskFilm = try? store.loadFilm(mainBlendPath: entry.mainBlendPath) else {
                // A video on an unmounted drive: its film.json is out of reach too, so keep a placeholder.
                if VideoProbe.isVideoPath(entry.mainBlendPath), !FileManager.default.fileExists(atPath: entry.mainBlendPath) {
                    let url = URL(fileURLWithPath: entry.mainBlendPath).standardizedFileURL
                    let info = VideoInfo(frameCount: 0, fps: 24, fpsBase: 1.001, width: 1, height: 1, fileSize: 0, modifiedAt: .distantPast)
                    films.append(Film(
                        id: entry.id,
                        name: entry.name,
                        mainBlendPath: url.path,
                        folder: url.deletingLastPathComponent().path,
                        kind: .video,
                        video: VideoItemInfo(info: info, missing: true)
                    ))
                }
                continue
            }
            if adoptLegacyData {
                for note in store.loadNotes(mainBlendPath: entry.mainBlendPath) {
                    var adopted = note
                    adopted.imported = nil
                    trust.record(adopted)
                }
            }
            let (adoptedFilm, foreign) = adoptLoadedFilm(
                diskFilm,
                mainBlendPath: entry.mainBlendPath,
                adoptAsLocal: adoptLegacyData
            )
            var film = adoptedFilm
            if film.isVideo {
                // Shown as missing, not saved that way: the flag only reflects the file right now.
                film.video?.missing = !FileManager.default.fileExists(atPath: film.mainBlendPath)
            }
            films.append(film)
            loadNotesAndChannel(for: film, foreign: foreign)
            if foreign || adoptedFilm != diskFilm {
                try? persistFilm(adoptedFilm)
            }
        }

        if adoptLegacyData {
            trust.legacyDataAdopted = true
        }
        if adoptLegacyData || storedTrust == nil {
            saveTrustQuietly()
        }
    }

    // MARK: - Local Trust (S1) & Legacy Fix Revisions (B8)

    private func saveTrustQuietly() {
        do {
            try store.saveTrust(trust)
        } catch {
            logger.log("Failed saving trust.json: \(error.localizedDescription)", category: "hub")
        }
    }

    /// Saves `film.json` and records it as saved on this Mac.
    private func persistFilm(_ film: Film) throws {
        try store.saveFilm(film)
        if trust.record(film) {
            saveTrustQuietly()
        }
    }

    /// Saves a changed film, stores it in memory, and tells the app about this one film (P2).
    /// `.filmsChanged` (which makes the app reload every film) is only for films added or removed.
    private func commitFilm(_ film: Film, at index: Int) throws {
        try persistFilm(film)
        films[index] = film
        broadcast(.filmUpdated(film))
    }

    /// Saves `notes.json` and records every note except unconfirmed imports as saved on this Mac.
    func persistNotes(_ notes: [Note], film: Film) throws {
        try store.saveNotes(notes, mainBlendPath: film.mainBlendPath)
        var changed = false
        for note in notes where trust.record(note) {
            changed = true
        }
        if changed {
            saveTrustQuietly()
        }
    }

    private func requireWritableArchive(_ filmId: UUID) throws {
        guard !archiveLockedFilmIds.contains(filmId) else {
            throw HubServiceError.validationError("The archive file for this film couldn't be read or moved aside; nothing was changed.")
        }
    }

    /// Saves `notes-archive.json` and records its notes as saved on this Mac, like `persistNotes`.
    func persistArchivedNotes(_ notes: [Note], film: Film) throws {
        try requireWritableArchive(film.id)
        try store.saveArchivedNotes(notes, mainBlendPath: film.mainBlendPath)
        var changed = false
        for note in notes where trust.record(note) {
            changed = true
        }
        if changed {
            saveTrustQuietly()
        }
    }

    /// Makes a `film.json` read from disk safe to use (S1):
    /// - the film always lives where it was opened (`mainBlendPath`, `folder`), so a planted path
    ///   can't redirect where Shot Review saves;
    /// - an id that another open film already uses gets a new one;
    /// - a film this Mac didn't save (fingerprint mismatch) gets safe defaults: default renders
    ///   folder, factory-startup renders, its file name as its name, extra `.blend` files only
    ///   inside its folder, and no delivery path. Its `channel.json` is ignored (see callers).
    private func adoptLoadedFilm(
        _ diskFilm: Film,
        mainBlendPath: String,
        adoptAsLocal: Bool = false
    ) -> (film: Film, foreign: Bool) {
        let blendURL = URL(fileURLWithPath: mainBlendPath).standardizedFileURL
        var film = diskFilm
        film.mainBlendPath = blendURL.path
        film.folder = blendURL.deletingLastPathComponent().path
        if adoptAsLocal {
            trust.record(film)
        }

        let foreign = !trust.trusts(film)
        if foreign {
            film.name = blendURL.deletingPathExtension().lastPathComponent
            film.rendersFolder = nil
            film.renderWithUserAddons = false
            film.lastFinalFilmExportPath = nil
            film.extraBlendFiles = film.extraBlendFiles.filter { path in
                !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
            }
            for idx in film.shots.indices {
                film.shots[idx].dirtyReason = nil
            }
            logger.log("Film '\(film.name)' was not saved on this Mac: using safe defaults and asking before its notes reach Claude", category: "hub")
        }

        if films.contains(where: { $0.id == film.id && $0.mainBlendPath != film.mainBlendPath }) {
            film.id = UUID()
            logger.log("Film '\(film.name)' had the same id as another film: gave it a new one", category: "hub")
        }
        return (film, foreign)
    }

    /// Loads a film's notes (flagging the ones not saved on this Mac as imported, and fixing
    /// fix revisions written by older builds) and its channel (empty for a foreign film).
    private func loadNotesAndChannel(for film: Film, foreign: Bool) {
        var notes = flagImports(store.loadNotes(mainBlendPath: film.mainBlendPath))
        let archive = flagImports(loadArchiveKeepingUnreadable(for: film))
        archivedNotesByFilm[film.id] = archive
        // A note in both files (an interrupted archive) lives only in the archive.
        let archivedIds = Set(archive.map(\.id))
        let live = notes.filter { !archivedIds.contains($0.id) }
        if live.count != notes.count {
            logger.log("Dropped \(notes.count - live.count) note(s) of '\(film.name)' from notes.json: they are already in the archive", category: "hub")
            notes = live
        }
        let migrated = migrateLegacyFixRevisions(notes, filmId: film.id)
        notesByFilm[film.id] = migrated
        if migrated != notes {
            try? persistNotes(migrated, film: film)
        }

        if foreign {
            // Questions and inbox events in someone else's channel.json must not reach Claude.
            let channel = ChannelState()
            channelsByFilm[film.id] = channel
            try? store.saveChannel(channel, mainBlendPath: film.mainBlendPath)
        } else {
            channelsByFilm[film.id] = store.loadChannel(mainBlendPath: film.mainBlendPath)
        }
    }

    /// Marks notes this Mac didn't save as imported.
    private func flagImports(_ notes: [Note]) -> [Note] {
        var result = notes
        for idx in result.indices {
            result[idx].imported = trust.trusts(result[idx]) ? nil : true
        }
        return result
    }

    /// Reads the archive. A file that exists but can't be read is moved to `notes-archive.unreadable.json`
    /// (so a later save can't overwrite it) and the archive starts empty.
    private func loadArchiveKeepingUnreadable(for film: Film) -> [Note] {
        switch store.loadArchivedNotesResult(mainBlendPath: film.mainBlendPath) {
        case .notes(let notes):
            return notes
        case .unreadable:
            let url = AppPaths.notesArchiveJSONURL(forMainBlendPath: film.mainBlendPath)
            let fm = FileManager.default
            var aside = url.deletingLastPathComponent().appendingPathComponent("notes-archive.unreadable.json")
            if fm.fileExists(atPath: aside.path) {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyyMMdd-HHmmss"
                aside = aside.deletingLastPathComponent()
                    .appendingPathComponent("notes-archive.unreadable-\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(4)).json")
            }
            do {
                try fm.moveItem(at: url, to: aside)
                logger.log("Could not read the note archive of '\(film.name)'; kept it as \(aside.lastPathComponent) and started an empty archive", category: "hub")
            } catch {
                archiveLockedFilmIds.insert(film.id)
                logger.log("Could not read the note archive of '\(film.name)' and could not move it aside: \(error)", category: "hub")
            }
            return []
        }
    }

    /// Older builds stored the film revision at fix time as `fixedInRev`, which can be a render
    /// without the fix (B8). Such values are replaced by the first preview of the note's shot that
    /// was queued after the fix (from `jobs.json`), or cleared so the next preview records it.
    private func migrateLegacyFixRevisions(_ notes: [Note], filmId: UUID) -> [Note] {
        var result = notes
        for idx in result.indices {
            let note = result[idx]
            guard note.fixedInRev != nil, note.fixedInRevRendered != true else { continue }
            let firstPreviewAfterFix = jobs
                .filter { job in
                    job.filmId == filmId &&
                        job.shotId == note.shotId &&
                        job.kind == .preview &&
                        job.status == .completed &&
                        job.revision > note.madeOnRev &&
                        // Strictly later: stored dates have whole seconds, and counting a preview
                        // queued in the same second as the fix could show one without it.
                        note.fixedAt.map { job.createdAt > $0 } == true
                }
                .map(\.revision)
                .min()
            result[idx].fixedInRev = firstPreviewAfterFix
            result[idx].fixedInRevRendered = firstPreviewAfterFix == nil ? nil : true
        }
        return result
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
        counts["archived"] = archivedNotesByFilm[filmId]?.count ?? 0
        return counts
    }

    private func openNoteCount(for filmId: UUID) -> Int {
        (notesByFilm[filmId] ?? []).filter(\.status.isOpen).count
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
                if VideoProbe.isVideoPath(body.path) {
                    return .json(value: try await openVideo(at: body.path, map: body.map, focusUI: true))
                }
                let film = try await openFilm(at: body.path, focusUI: true)
                return .json(value: OpenVideoResult(film: film, warnings: []))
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

            if request.method == "DELETE", segments.count == 3, segments[0] == "api", segments[1] == "films" {
                guard let filmId = UUID(uuidString: segments[2]) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                try await removeFilm(filmId: filmId)
                return .empty(status: 204)
            }

            if request.method == "POST", segments.count == 4, segments[0] == "api", segments[1] == "films", segments[3] == "relink" {
                let rawFilmId = segments[2]
                guard let filmId = UUID(uuidString: rawFilmId) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                let body = try decodeBody(RelinkFilmRequest.self, from: request.body)
                let updated = try await relinkFilm(filmId: filmId, newBlendPath: body.path)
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
                    all: body.all ?? false,
                    renderOn: body.renderOn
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

            if request.method == "POST", segments.count == 4, segments[0] == "api", segments[1] == "jobs", segments[3] == "move-to-this-mac" {
                guard let jobId = UUID(uuidString: segments[2]) else {
                    return .error(status: 400, message: "Invalid job UUID")
                }
                let updated = try await moveJobToThisMac(id: jobId)
                return .json(value: updated)
            }

            if request.method == "GET", segments == ["api", "render-pc", "status"] {
                guard let status = await renderPCStatus(refresh: request.queryItems["refresh"] == "1") else {
                    return .error(status: 404, message: "No render PC configured in this hub")
                }
                return .json(value: status)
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
                    madeOnRev: body.madeOnRev,
                    madeByVoice: body.madeByVoice == true
                )
                return .json(status: 201, value: note)
            }

            if request.method == "PATCH", segments.count == 5, segments[0] == "api", segments[1] == "films", segments[3] == "notes" {
                guard let filmId = UUID(uuidString: segments[2]), let noteId = UUID(uuidString: segments[4]) else {
                    return .error(status: 400, message: "Invalid film or note UUID")
                }
                let body = try decodeBody(UpdateNoteRequest.self, from: request.body)
                let updated = try updateNote(filmId: filmId, noteId: noteId, request: body, allowImported: false)
                return .json(value: updated)
            }

            if request.method == "POST", segments.count == 5, segments[0] == "api", segments[1] == "films",
               segments[3] == "notes", segments[4] == "confirm-imported" {
                guard let filmId = UUID(uuidString: segments[2]) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                let body = request.body.isEmpty
                    ? ConfirmImportedNotesRequest()
                    : try decodeBody(ConfirmImportedNotesRequest.self, from: request.body)
                let confirmed = try confirmImportedNotes(filmId: filmId, noteIds: body.noteIds)
                return .json(value: confirmed)
            }

            if request.method == "POST", segments.count == 5, segments[0] == "api", segments[1] == "films",
               segments[3] == "notes", segments[4] == "archive" {
                guard let filmId = UUID(uuidString: segments[2]) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                let body = try decodeBody(ArchiveNotesRequest.self, from: request.body)
                let archived: [Note]
                if body.allDone == true {
                    archived = try archiveDoneNotes(filmId: filmId)
                } else {
                    archived = try archiveNotes(filmId: filmId, noteIds: body.noteIds ?? [])
                }
                return .json(value: archived)
            }

            if request.method == "POST", segments.count == 5, segments[0] == "api", segments[1] == "films",
               segments[3] == "notes", segments[4] == "unarchive" {
                guard let filmId = UUID(uuidString: segments[2]) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                let body = try decodeBody(UnarchiveNotesRequest.self, from: request.body)
                return .json(value: try unarchiveNotes(filmId: filmId, noteIds: body.noteIds))
            }

            if request.method == "GET", segments.count == 5, segments[0] == "api", segments[1] == "films",
               segments[3] == "notes", segments[4] == "archived" {
                guard let filmId = UUID(uuidString: segments[2]) else {
                    return .error(status: 400, message: "Invalid film UUID")
                }
                return .json(value: archivedNotes(for: filmId))
            }

            if request.method == "DELETE", segments.count == 6, segments[0] == "api", segments[1] == "films",
               segments[3] == "notes", segments[4] == "archived" {
                guard let filmId = UUID(uuidString: segments[2]), let noteId = UUID(uuidString: segments[5]) else {
                    return .error(status: 400, message: "Invalid film or note UUID")
                }
                try deleteArchivedNote(filmId: filmId, noteId: noteId)
                return .empty(status: 204)
            }

            if request.method == "PATCH", segments.count == 3, segments[0] == "api", segments[1] == "notes" {
                guard let noteId = UUID(uuidString: segments[2]) else {
                    return .error(status: 400, message: "Invalid note UUID")
                }
                let body = try decodeBody(UpdateNoteRequest.self, from: request.body)
                let updated = try updateNote(filmId: nil, noteId: noteId, request: body, allowImported: false)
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

                let client: WaitClient? = {
                    guard let id = request.queryItems["client"], !id.isEmpty,
                          let rawSeq = request.queryItems["seq"], let seq = Int(rawSeq)
                    else { return nil }
                    return WaitClient(id: id, seq: seq)
                }()
                let response = await waitForEvents(filmId: targetFilmId, seconds: seconds, client: client)
                return .json(value: response)
            }

            if request.method == "POST", segments == ["api", "wait", "requeue"] {
                let body = try decodeBody(RequeueDeliveryRequest.self, from: request.body)
                let requeued = requeueDelivery(id: body.deliveryId)
                return .json(value: ["ok": requeued])
            }

            if request.method == "POST", segments == ["api", "wait", "cancel"] {
                let client = try decodeBody(WaitClient.self, from: request.body)
                cancelWait(client: client)
                return .json(value: ["ok": true])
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
                if let source = body.source {
                    return .json(value: try await bridgeLook(source: source, width: body.width))
                }
                guard let shot = body.shot, !shot.isEmpty else {
                    return .error(status: 400, message: "Pass either 'shot' or 'source'.")
                }
                let lookResult = try await bridgeLook(
                    shotIdentifier: shot,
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
            case .filmNotFound, .filmIdentifierNotFound, .shotNotFound, .shotIdentifierNotFound, .noteNotFound, .noteArchived, .questionNotFound:
                return .error(status: 404, message: error.localizedDescription)
            case .invalidBlendPath, .invalidSplitFrame, .validationError, .invalidSettings:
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
            case .noRunningFinalToPause, .jobCannotResume, .renderPCNeedsApp:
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
