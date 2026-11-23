import Foundation

// MARK: - Hub Transport Protocol

public enum HubTransportError: Error, LocalizedError, Sendable {
    case filmNotFound(String)
    case jobNotFound(UUID)
    case hubUnavailable(String)
    case appBundleNotFound

    public var errorDescription: String? {
        switch self {
        case .filmNotFound(let identifier):
            "Film not found: \(identifier)"
        case .jobNotFound(let id):
            "Render job not found: \(id.uuidString)"
        case .hubUnavailable(let reason):
            reason
        case .appBundleNotFound:
            "Could not locate Shot Review.app to auto-launch the Hub."
        }
    }
}

public protocol HubTransport: Sendable {
    func status() async throws -> HubStatusResponse
    func listFilms() async throws -> [Film]
    func openFilm(path: String, map: VideoMap?) async throws -> OpenVideoResult
    func getFilm(id: UUID) async throws -> FilmDetailResponse
    func resolveFilm(_ identifier: String) async throws -> Film
    func listNotes(filmId: UUID, status: NoteStatus?) async throws -> [Note]
    func updateNote(noteId: UUID, request: UpdateNoteRequest) async throws -> Note
    func askQuestion(filmId: UUID, request: AskQuestionRequest) async throws -> ClaudeQuestion
    func waitForEvents(filmId: UUID?, seconds: Int, client: WaitClient?) async throws -> WaitResponse
    func cancelWait(client: WaitClient) async throws
    /// Puts the events of a `shot_wait` reply that never reached Claude back in the hub's inbox.
    func requeueDelivery(id: UUID) async throws
    func queuePreviews(filmId: UUID, shots: [String]?) async throws -> [RenderJob]
    func queueFinals(filmId: UUID, shots: [String]?, all: Bool) async throws -> [RenderJob]
    func getJob(id: UUID) async throws -> RenderJob
    func bridgeScene(film: String?, detail: String) async throws -> JSONValue
    func bridgeExec(_ request: BridgeExecRequest) async throws -> BridgeExecResult
    func bridgeLook(_ request: BridgeLookRequest) async throws -> BridgeLookResult
    func bridgeSave(film: String?) async throws -> BridgeSaveResult
}

// MARK: - HTTP Hub Transport (Production)

public struct HTTPHubTransport: HubTransport, Sendable {
    public let client: HubClient
    public let launchTimeoutSeconds: TimeInterval
    private let environment: [String: String]
    private let launchApp: @Sendable (String) async throws -> Void

    public init(
        paths: AppPaths = .default,
        session: URLSession = .shared,
        launchTimeoutSeconds: TimeInterval = 20,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.init(
            paths: paths,
            session: session,
            launchTimeoutSeconds: launchTimeoutSeconds,
            environment: environment,
            launchApp: { try await Self.launchAppHidden(at: $0) }
        )
    }

    /// `launchApp` starts the app at the given bundle path (tests pass a stand-in).
    init(
        paths: AppPaths,
        session: URLSession,
        launchTimeoutSeconds: TimeInterval,
        environment: [String: String],
        launchApp: @escaping @Sendable (String) async throws -> Void
    ) {
        self.client = HubClient(paths: paths, session: session)
        self.launchTimeoutSeconds = launchTimeoutSeconds
        self.environment = environment
        self.launchApp = launchApp
    }

    /// Ensures the local Shot Review Hub is reachable; if not, launches the enclosing `.app` hidden
    /// (`open -g -a "<appPath>"`) and polls `hub.json` + `/api/ping` up to `launchTimeoutSeconds`.
    public func ensureHubReady() async throws {
        if (try? await client.ping()) != nil {
            return
        }
        try await launchHubAndWait()
    }

    /// Sends a request straight to the hub (no ping first, P5). Only when the hub isn't there at
    /// all (no `hub.json`, or nothing listening on its port, so the request never reached a hub)
    /// does it launch the app and try once more. Any other failure is returned as is, so a
    /// request that may have reached the hub (an edit in Blender, say) is never sent twice.
    func withHub<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch where Self.isHubNotRunning(error) {
            try await launchHubAndWait()
            return try await operation()
        }
    }

    /// Errors that prove the request never reached a running hub.
    static func isHubNotRunning(_ error: any Error) -> Bool {
        if let authError = error as? HubAuthError, case .discoveryNotFound = authError {
            return true
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotConnectToHost, .cannotFindHost:
                return true
            default:
                return false
            }
        }
        return false
    }

    private func launchHubAndWait() async throws {
        if environment["SHOTREVIEW_NO_AUTOLAUNCH"] == "1" {
            throw HubTransportError.hubUnavailable(
                "Shot Review Hub is not running (auto-launch disabled via SHOTREVIEW_NO_AUTOLAUNCH=1)."
            )
        }

        guard let appPath = Self.locateAppBundlePath(environment: environment) else {
            throw HubTransportError.appBundleNotFound
        }

        try await launchApp(appPath)

        let deadline = Date().addingTimeInterval(max(1, launchTimeoutSeconds))
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: client.paths.hubJSONURL.path),
               (try? await client.ping()) != nil {
                return
            }
            try await Task.sleep(for: .milliseconds(250))
        }

        throw HubTransportError.hubUnavailable(
            "Timed out waiting \(Int(launchTimeoutSeconds))s for Shot Review Hub after launching \(appPath)."
        )
    }

    public static func locateAppBundlePath(
        executableURL: URL? = Bundle.main.executableURL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        let fm = FileManager.default

        if let explicit = environment["SHOTREVIEW_APP_PATH"], !explicit.isEmpty,
           fm.fileExists(atPath: explicit) {
            return explicit
        }

        // Climb from executable path (`.../Shot Review.app/Contents/MacOS/shotreview-mcp`).
        if let execURL = executableURL?.resolvingSymlinksInPath() {
            var cursor = execURL.deletingLastPathComponent()
            for _ in 0..<8 {
                if cursor.pathExtension.lowercased() == "app" && fm.fileExists(atPath: cursor.path) {
                    return cursor.path
                }
                let parent = cursor.deletingLastPathComponent()
                if parent.path == cursor.path { break }
                cursor = parent
            }
        }

        let applicationsPath = "/Applications/\(ShotReviewInfo.appName).app"
        if fm.fileExists(atPath: applicationsPath) {
            return applicationsPath
        }

        return nil
    }

    /// Runs `open -g -a <app>` and waits for `open` to return without blocking a concurrency
    /// thread (P5).
    private static func launchAppHidden(at appPath: String) async throws {
        _ = try await ProcessRunner.run(
            executable: "/usr/bin/open",
            arguments: ["-g", "-a", appPath],
            captureOutput: false
        )
    }

    public func status() async throws -> HubStatusResponse {
        try await withHub { try await client.status() }
    }

    public func listFilms() async throws -> [Film] {
        try await withHub { try await client.listFilms() }
    }

    public func openFilm(path: String, map: VideoMap?) async throws -> OpenVideoResult {
        try await withHub { try await client.openFilm(path: path, map: map) }
    }

    public func getFilm(id: UUID) async throws -> FilmDetailResponse {
        try await withHub { try await client.getFilm(id: id) }
    }

    public func resolveFilm(_ identifier: String) async throws -> Film {
        let films = try await listFilms()
        if let matched = Film.match(identifier, in: films) {
            return matched
        }
        throw HubTransportError.filmNotFound(identifier)
    }

    public func listNotes(filmId: UUID, status: NoteStatus?) async throws -> [Note] {
        try await withHub { try await client.listNotes(filmId: filmId, status: status) }
    }

    public func updateNote(noteId: UUID, request: UpdateNoteRequest) async throws -> Note {
        try await withHub { try await client.updateNote(noteId: noteId, request: request) }
    }

    public func askQuestion(filmId: UUID, request: AskQuestionRequest) async throws -> ClaudeQuestion {
        try await withHub { try await client.askQuestion(filmId: filmId, request: request) }
    }

    public func waitForEvents(filmId: UUID?, seconds: Int, client waitClient: WaitClient?) async throws -> WaitResponse {
        try await withHub { try await client.waitForEvents(filmId: filmId, seconds: seconds, client: waitClient) }
    }

    public func cancelWait(client waitClient: WaitClient) async throws {
        try await client.cancelWait(client: waitClient)
    }

    public func requeueDelivery(id: UUID) async throws {
        try await client.requeueWait(deliveryId: id)
    }

    public func queuePreviews(filmId: UUID, shots: [String]?) async throws -> [RenderJob] {
        try await withHub { try await client.queuePreviews(filmId: filmId, shots: shots) }
    }

    public func queueFinals(filmId: UUID, shots: [String]?, all: Bool) async throws -> [RenderJob] {
        try await withHub { try await client.queueFinals(filmId: filmId, shots: shots, all: all) }
    }

    public func getJob(id: UUID) async throws -> RenderJob {
        try await withHub { try await client.getJob(id: id) }
    }

    public func bridgeScene(film: String?, detail: String) async throws -> JSONValue {
        try await withHub { try await client.bridgeScene(film: film, detail: detail) }
    }

    public func bridgeExec(_ request: BridgeExecRequest) async throws -> BridgeExecResult {
        try await withHub { try await client.bridgeExec(request) }
    }

    public func bridgeLook(_ request: BridgeLookRequest) async throws -> BridgeLookResult {
        try await withHub { try await client.bridgeLook(request) }
    }

    public func bridgeSave(film: String?) async throws -> BridgeSaveResult {
        try await withHub { try await client.bridgeSave(film: film) }
    }

}

// MARK: - In-Process Hub Transport (Testing & Sandbox CLI)

public struct InProcessHubTransport: HubTransport, Sendable {
    public let hub: HubService

    public init(hub: HubService) {
        self.hub = hub
    }

    public func status() async throws -> HubStatusResponse {
        await hub.status()
    }

    public func listFilms() async throws -> [Film] {
        await hub.getFilms()
    }

    public func openFilm(path: String, map: VideoMap?) async throws -> OpenVideoResult {
        if VideoProbe.isVideoPath(path) {
            return try await hub.openVideo(at: path, map: map, focusUI: true)
        }
        return OpenVideoResult(film: try await hub.openFilm(at: path, focusUI: true), warnings: [])
    }

    public func getFilm(id: UUID) async throws -> FilmDetailResponse {
        try await hub.getFilmDetail(id: id)
    }

    public func resolveFilm(_ identifier: String) async throws -> Film {
        guard let film = await hub.resolveFilm(identifier) else {
            throw HubTransportError.filmNotFound(identifier)
        }
        return film
    }

    public func listNotes(filmId: UUID, status: NoteStatus?) async throws -> [Note] {
        try await hub.listNotes(filmId: filmId, status: status)
    }

    public func updateNote(noteId: UUID, request: UpdateNoteRequest) async throws -> Note {
        try await hub.updateNote(filmId: nil, noteId: noteId, request: request, allowImported: false)
    }

    public func askQuestion(filmId: UUID, request: AskQuestionRequest) async throws -> ClaudeQuestion {
        try await hub.askQuestion(
            filmId: filmId,
            question: request.question,
            options: request.options,
            multi: request.multi
        )
    }

    public func waitForEvents(filmId: UUID?, seconds: Int, client: WaitClient?) async throws -> WaitResponse {
        await hub.waitForEvents(filmId: filmId, seconds: seconds, client: client)
    }

    public func cancelWait(client: WaitClient) async throws {
        await hub.cancelWait(client: client)
    }

    public func requeueDelivery(id: UUID) async throws {
        await hub.requeueDelivery(id: id)
    }

    public func queuePreviews(filmId: UUID, shots: [String]?) async throws -> [RenderJob] {
        try await hub.queuePreviews(filmId: filmId, shotIdentifiers: shots)
    }

    public func queueFinals(filmId: UUID, shots: [String]?, all: Bool) async throws -> [RenderJob] {
        try await hub.queueFinals(filmId: filmId, shotIdentifiers: shots, all: all)
    }

    public func getJob(id: UUID) async throws -> RenderJob {
        guard let job = await hub.getJob(id: id) else {
            throw HubTransportError.jobNotFound(id)
        }
        return job
    }

    public func bridgeScene(film: String?, detail: String) async throws -> JSONValue {
        try await hub.bridgeScene(filmIdentifier: film, detail: detail)
    }

    public func bridgeExec(_ request: BridgeExecRequest) async throws -> BridgeExecResult {
        try await hub.bridgeExec(
            code: request.code,
            label: request.label,
            noteId: request.note,
            filmIdentifier: request.film
        )
    }

    public func bridgeLook(_ request: BridgeLookRequest) async throws -> BridgeLookResult {
        if let source = request.source {
            return try await hub.bridgeLook(source: source, width: request.width)
        }
        guard let shot = request.shot, !shot.isEmpty else {
            throw HubServiceError.validationError("Pass either 'shot' or 'source'.")
        }
        return try await hub.bridgeLook(
            shotIdentifier: shot,
            frame: request.frame,
            width: request.width,
            filmIdentifier: request.film
        )
    }

    public func bridgeSave(film: String?) async throws -> BridgeSaveResult {
        try await hub.bridgeSave(filmIdentifier: film)
    }
}
