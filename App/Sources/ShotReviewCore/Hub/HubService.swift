import Foundation

// MARK: - Hub Events & DTOs

public enum HubEvent: Sendable {
    case started(HubDiscovery)
    case filmsChanged([Film])
    case filmFocused(Film)
    case settingsChanged(AppSettings)
    case jobsChanged([RenderJob], waitingOnFinal: String?)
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
    case shotNotFound(UUID)
    case invalidBlendPath(String)
    case invalidSplitFrame(Int, Int, Int)

    public var errorDescription: String? {
        switch self {
        case .filmNotFound(let id):
            "Film not found: \(id.uuidString)"
        case .shotNotFound(let id):
            "Shot not found: \(id.uuidString)"
        case .invalidBlendPath(let path):
            "Invalid or missing .blend file: \(path)"
        case .invalidSplitFrame(let frame, let start, let end):
            "Split frame \(frame) must be strictly greater than \(start) and less than or equal to \(end)."
        }
    }
}

// MARK: - Hub Service Actor

public actor HubService {
    public let paths: AppPaths
    public let renderQueue: RenderQueue
    private let store: FilmStore
    private let detector: any ShotDetecting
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

    private var subscribers: [UUID: AsyncStream<HubEvent>.Continuation] = [:]

    public init(
        paths: AppPaths = .default,
        detector: any ShotDetecting = ShotDetector(),
        executor: any RenderExecutor = BlenderRenderExecutor(),
        snapshotProvider: (any SnapshotProviding)? = nil,
        renderScriptURLOverride: URL? = nil,
        portRange: ClosedRange<UInt16> = 7790...7799
    ) {
        self.paths = paths
        self.store = FilmStore(paths: paths)
        self.detector = detector
        self.renderQueue = RenderQueue(
            paths: paths,
            executor: executor,
            snapshotProvider: snapshotProvider,
            scriptURLOverride: renderScriptURLOverride
        )
        self.logger = RotatingLogger(logsDir: paths.logsDir)
        self.portRange = portRange
    }

    // MARK: - Lifecycle

    @discardableResult
    public func start() async throws -> HubDiscovery {
        if let existing = discovery {
            return existing
        }

        loadPersistedState()

        let callbacks = RenderQueueCallbacks(
            resolveFilm: { [weak self] filmId in
                await self?.getFilm(id: filmId)
            },
            resolveSettings: { [weak self] in
                await self?.getSettings() ?? AppSettings()
            },
            onJobsUpdated: { [weak self] updatedJobs, waiting in
                await self?.handleRenderQueueUpdated(jobs: updatedJobs, waitingOnFinal: waiting)
            },
            onShotRendered: { [weak self] filmId, shotId, kind, revision, outputMovPath in
                await self?.handleShotRendered(
                    filmId: filmId,
                    shotId: shotId,
                    kind: kind,
                    revision: revision,
                    outputMovPath: outputMovPath
                )
            }
        )
        await renderQueue.setCallbacks(callbacks)
        let loadedJobs = await renderQueue.loadPersistedJobs(startProcessing: true)
        self.jobs = loadedJobs
        self.waitingOnFinal = await renderQueue.waitingOnFinalDescription

        let generatedToken = try HubAuth.generateToken()
        self.token = generatedToken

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

    public func stop() async {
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

    public func claudeState(for filmId: UUID) -> ClaudeConnectionState {
        let channel = channelsByFilm[filmId] ?? ChannelState()
        let now = Date()
        if let waitEnded = channel.lastWaitEndedAt, now.timeIntervalSince(waitEnded) < 3.0 {
            return .waiting
        }
        if let delivered = channel.lastDeliveredAt, now.timeIntervalSince(delivered) < 1800.0 {
            return .working
        }
        return .disconnected
    }

    // MARK: - Film Operations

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

        let detectedMain = try await detector.detect(blendPath: standardizedPath, blenderPath: settings.blenderPath)

        var detectedByFile: [(blendFile: String, shots: [DetectedShot])] = [
            (blendFile: mainRelative, shots: detectedMain.shots)
        ]

        let extraBlends = existingFilm?.extraBlendFiles ?? []
        for extraRel in extraBlends {
            let absExtra = FilmStore.absoluteBlendPath(extraRel, inFolder: folderPath)
            if FileManager.default.fileExists(atPath: absExtra) {
                let extraInfo = try await detector.detect(blendPath: absExtra, blenderPath: settings.blenderPath)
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

        let detected = try await detector.detect(blendPath: standardizedPath, blenderPath: settings.blenderPath)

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
        let detectedMain = try await detector.detect(blendPath: film.mainBlendPath, blenderPath: settings.blenderPath)

        var detectedByFile: [(blendFile: String, shots: [DetectedShot])] = [
            (blendFile: mainRel, shots: detectedMain.shots)
        ]

        for extraRel in film.extraBlendFiles {
            let absExtra = FilmStore.absoluteBlendPath(extraRel, inFolder: film.folder)
            if FileManager.default.fileExists(atPath: absExtra) {
                let extraInfo = try await detector.detect(blendPath: absExtra, blenderPath: settings.blenderPath)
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

    /// Queues preview renders for the requested shots (by UUID or name), or defaults to all
    /// enabled shots that are dirty or have no preview yet.
    public func queuePreviews(
        filmId: UUID,
        shotIdentifiers: [String]? = nil
    ) async throws -> [RenderJob] {
        guard let filmIndex = films.firstIndex(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }

        var film = films[filmIndex]
        let targetShots = selectTargetShots(
            in: film,
            identifiers: shotIdentifiers,
            includeAllEnabled: false,
            kind: .preview
        )
        guard !targetShots.isEmpty else {
            return []
        }

        let maxExistingRev = targetShots.compactMap(\.previewRev).max() ?? 0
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
        broadcast(.filmsChanged(films))

        let newJobs = targetShots.map { shot in
            RenderJob(
                filmId: film.id,
                shotId: shot.id,
                shotName: shot.name,
                kind: .preview,
                revision: targetRev,
                status: .queued,
                priority: settings.previewPriority,
                totalFrames: shot.frameCount
            )
        }

        let enqueued = await renderQueue.enqueue(newJobs)
        logger.log("Queued \(enqueued.count) preview job(s) for '\(film.name)' (rev \(targetRev))", category: "render")
        return enqueued
    }

    /// Queues final renders for the requested shots, all enabled shots (`all == true`),
    /// or defaults to enabled shots that are dirty or have no final yet.
    public func queueFinals(
        filmId: UUID,
        shotIdentifiers: [String]? = nil,
        all: Bool = false
    ) async throws -> [RenderJob] {
        guard let filmIndex = films.firstIndex(where: { $0.id == filmId }) else {
            throw HubServiceError.filmNotFound(filmId)
        }

        var film = films[filmIndex]
        let targetShots = selectTargetShots(
            in: film,
            identifiers: shotIdentifiers,
            includeAllEnabled: all,
            kind: .final
        )
        guard !targetShots.isEmpty else {
            return []
        }

        let maxExistingRev = targetShots.compactMap(\.finalRev).max() ?? 0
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
        broadcast(.filmsChanged(films))

        let newJobs = targetShots.map { shot in
            RenderJob(
                filmId: film.id,
                shotId: shot.id,
                shotName: shot.name,
                kind: .final,
                revision: targetRev,
                status: .queued,
                priority: settings.finalPriority,
                totalFrames: shot.frameCount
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

    private func handleShotRendered(
        filmId: UUID,
        shotId: UUID,
        kind: RenderJobKind,
        revision: Int,
        outputMovPath: String
    ) {
        guard let filmIndex = films.firstIndex(where: { $0.id == filmId }),
              let shotIndex = films[filmIndex].shots.firstIndex(where: { $0.id == shotId })
        else {
            return
        }

        var film = films[filmIndex]
        switch kind {
        case .preview:
            film.shots[shotIndex].previewRev = revision
            film.shots[shotIndex].dirtyPreview = false
        case .final:
            film.shots[shotIndex].finalRev = revision
            film.shots[shotIndex].dirtyFinal = false
        }
        if !film.shots[shotIndex].dirtyPreview && !film.shots[shotIndex].dirtyFinal {
            film.shots[shotIndex].dirtyReason = nil
        }
        film.updatedAt = Date()

        do {
            try store.saveFilm(film)
            films[filmIndex] = film
            broadcast(.filmsChanged(films))
        } catch {
            logger.log("Failed saving film.json after render for \(film.name): \(error.localizedDescription)", category: "render")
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
                return .json(
                    value: HubStatusResponse(
                        port: discovery?.port ?? 0,
                        bridges: store.loadBridges(),
                        films: summaries,
                        queue: queueSummary
                    )
                )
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
            case .filmNotFound, .shotNotFound:
                return .error(status: 404, message: error.localizedDescription)
            case .invalidBlendPath, .invalidSplitFrame:
                return .error(status: 400, message: error.localizedDescription)
            }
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
