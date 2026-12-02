import Foundation

public enum HubClientError: Error, LocalizedError, Sendable {
    case invalidURL(String)
    case httpError(statusCode: Int, message: String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url):
            "Invalid Hub URL: \(url)"
        case .httpError(let code, let message):
            "Hub returned HTTP \(code): \(message)"
        case .invalidResponse:
            "Unexpected non-HTTP response from Hub."
        }
    }
}

public struct HubClient: Sendable {
    public let paths: AppPaths
    private let session: URLSession

    public init(paths: AppPaths = .default, session: URLSession = .shared) {
        self.paths = paths
        self.session = session
    }

    public func readDiscovery() throws -> HubDiscovery {
        try HubAuth.readDiscovery(from: paths.hubJSONURL)
    }

    public func ping() async throws -> PingResponse {
        try await send(method: "GET", path: "/api/ping")
    }

    public func status() async throws -> HubStatusResponse {
        try await send(method: "GET", path: "/api/status")
    }

    public func listFilms() async throws -> [Film] {
        try await send(method: "GET", path: "/api/films")
    }

    public func openFilm(path: String) async throws -> Film {
        try await openFilm(path: path, map: nil).film
    }

    /// Opens a `.blend` film or an exported film video (with its frame map, when Claude has one).
    public func openFilm(path: String, map: VideoMap?) async throws -> OpenVideoResult {
        try await send(method: "POST", path: "/api/films/open", body: OpenFilmRequest(path: path, map: map))
    }

    public func getFilm(id: UUID) async throws -> FilmDetailResponse {
        try await send(method: "GET", path: "/api/films/\(id.uuidString)")
    }

    /// Removes a film from the library; its files stay on disk (M6).
    public func removeFilm(id: UUID) async throws {
        _ = try await rawRequest(method: "DELETE", path: "/api/films/\(id.uuidString)")
    }

    public func patchShot(filmId: UUID, shotId: UUID, patch: PatchShotRequest) async throws -> Film {
        try await send(method: "PATCH", path: "/api/films/\(filmId.uuidString)/shots/\(shotId.uuidString)", body: patch)
    }

    public func getSettings() async throws -> AppSettings {
        try await send(method: "GET", path: "/api/settings")
    }

    public func updateSettings(_ patch: PatchSettingsRequest) async throws -> AppSettings {
        try await send(method: "PATCH", path: "/api/settings", body: patch)
    }

    public func queuePreviews(filmId: UUID, shots: [String]? = nil) async throws -> [RenderJob] {
        try await send(
            method: "POST",
            path: "/api/films/\(filmId.uuidString)/preview",
            body: QueuePreviewRequest(shots: shots)
        )
    }

    public func previewAllShots(filmId: UUID) async throws -> [RenderJob] {
        try await send(
            method: "POST",
            path: "/api/films/\(filmId.uuidString)/preview-all"
        )
    }

    public func dismissSharedDatablocks(filmId: UUID) async throws -> Film {
        try await send(
            method: "POST",
            path: "/api/films/\(filmId.uuidString)/dismiss-shared-datablocks"
        )
    }

    public func queueFinals(
        filmId: UUID,
        shots: [String]? = nil,
        all: Bool = false,
        renderOn: RenderTarget? = nil
    ) async throws -> [RenderJob] {
        try await send(
            method: "POST",
            path: "/api/films/\(filmId.uuidString)/render",
            body: QueueRenderRequest(shots: shots, all: all, renderOn: renderOn)
        )
    }

    public func updateFilmSettings(filmId: UUID, patch: PatchFilmSettingsRequest) async throws -> Film {
        try await send(
            method: "PATCH",
            path: "/api/films/\(filmId.uuidString)/settings",
            body: patch
        )
    }

    public func assembleFinalFilm(filmId: UUID) async throws -> AssembleFinalFilmResponse {
        try await send(
            method: "POST",
            path: "/api/films/\(filmId.uuidString)/assemble-final"
        )
    }

    public func getJob(id: UUID) async throws -> RenderJob {
        try await send(method: "GET", path: "/api/jobs/\(id.uuidString)")
    }

    public func cancelJob(id: UUID) async throws -> RenderJob {
        try await send(method: "POST", path: "/api/jobs/\(id.uuidString)/cancel")
    }

    public func pauseJob(id: UUID) async throws -> RenderJob {
        try await send(method: "POST", path: "/api/jobs/\(id.uuidString)/pause")
    }

    public func moveJobToThisMac(id: UUID) async throws -> RenderJob {
        try await send(method: "POST", path: "/api/jobs/\(id.uuidString)/move-to-this-mac")
    }

    public func renderPCStatus(refresh: Bool = false) async throws -> RenderPCStatus {
        try await send(method: "GET", path: "/api/render-pc/status" + (refresh ? "?refresh=1" : ""))
    }

    public func resumeJob(id: UUID) async throws -> RenderJob {
        try await send(method: "POST", path: "/api/jobs/\(id.uuidString)/resume")
    }

    // MARK: - Notes, Questions & Long-Poll Wait

    public func listNotes(filmId: UUID, status: NoteStatus? = nil) async throws -> [Note] {
        var path = "/api/films/\(filmId.uuidString)/notes"
        if let status {
            path += "?status=\(status.rawValue)"
        }
        return try await send(method: "GET", path: path)
    }

    public func createNote(filmId: UUID, request: CreateNoteRequest) async throws -> Note {
        try await send(
            method: "POST",
            path: "/api/films/\(filmId.uuidString)/notes",
            body: request
        )
    }

    public func updateNote(filmId: UUID, noteId: UUID, request: UpdateNoteRequest) async throws -> Note {
        try await send(
            method: "PATCH",
            path: "/api/films/\(filmId.uuidString)/notes/\(noteId.uuidString)",
            body: request
        )
    }

    public func updateNote(noteId: UUID, request: UpdateNoteRequest) async throws -> Note {
        try await send(
            method: "PATCH",
            path: "/api/notes/\(noteId.uuidString)",
            body: request
        )
    }

    public func deleteNote(filmId: UUID, noteId: UUID) async throws {
        _ = try await rawRequest(
            method: "DELETE",
            path: "/api/films/\(filmId.uuidString)/notes/\(noteId.uuidString)"
        )
    }

    public func archiveNotes(filmId: UUID, noteIds: [UUID]) async throws -> [Note] {
        try await send(
            method: "POST",
            path: "/api/films/\(filmId.uuidString)/notes/archive",
            body: ArchiveNotesRequest(noteIds: noteIds)
        )
    }

    public func archiveDoneNotes(filmId: UUID) async throws -> [Note] {
        try await send(
            method: "POST",
            path: "/api/films/\(filmId.uuidString)/notes/archive",
            body: ArchiveNotesRequest(allDone: true)
        )
    }

    public func unarchiveNotes(filmId: UUID, noteIds: [UUID]) async throws -> [Note] {
        try await send(
            method: "POST",
            path: "/api/films/\(filmId.uuidString)/notes/unarchive",
            body: UnarchiveNotesRequest(noteIds: noteIds)
        )
    }

    public func archivedNotes(filmId: UUID) async throws -> [Note] {
        try await send(method: "GET", path: "/api/films/\(filmId.uuidString)/notes/archived")
    }

    public func deleteArchivedNote(filmId: UUID, noteId: UUID) async throws {
        _ = try await rawRequest(
            method: "DELETE",
            path: "/api/films/\(filmId.uuidString)/notes/archived/\(noteId.uuidString)"
        )
    }

    public func sendNotes(filmId: UUID) async throws -> SendNotesResponse {
        try await send(method: "POST", path: "/api/films/\(filmId.uuidString)/send")
    }

    public func getChannel(filmId: UUID) async throws -> ChannelState {
        try await send(method: "GET", path: "/api/films/\(filmId.uuidString)/channel")
    }

    public func askQuestion(filmId: UUID, request: AskQuestionRequest) async throws -> ClaudeQuestion {
        try await send(
            method: "POST",
            path: "/api/films/\(filmId.uuidString)/questions",
            body: request
        )
    }

    public func answerQuestion(
        filmId: UUID,
        questionId: UUID,
        selectedOptionIds: [String]
    ) async throws -> ClaudeQuestion {
        try await send(
            method: "POST",
            path: "/api/films/\(filmId.uuidString)/questions/\(questionId.uuidString)/answer",
            body: AnswerQuestionRequest(selectedOptionIds: selectedOptionIds)
        )
    }

    public func waitForEvents(filmId: UUID? = nil, seconds: Int = 90, client: WaitClient? = nil) async throws -> WaitResponse {
        let clamped = max(1, min(100, seconds))
        var queryItems: [String] = ["seconds=\(clamped)"]
        if let filmId {
            queryItems.append("film=\(filmId.uuidString)")
        }
        if let client {
            let encodedId = client.id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? client.id
            queryItems.append("client=\(encodedId)")
            queryItems.append("seq=\(client.seq)")
        }
        let path = "/api/wait?\(queryItems.joined(separator: "&"))"
        return try await send(
            method: "GET",
            path: path,
            timeoutInterval: TimeInterval(clamped + 20)
        )
    }

    public func cancelWait(client: WaitClient) async throws {
        let _: JSONValue = try await send(method: "POST", path: "/api/wait/cancel", body: client)
    }

    /// Puts the events of a `shot_wait` reply that never reached Claude back in the inbox (B4).
    public func requeueWait(deliveryId: UUID) async throws {
        let _: JSONValue = try await send(
            method: "POST",
            path: "/api/wait/requeue",
            body: RequeueDeliveryRequest(deliveryId: deliveryId)
        )
    }

    /// Confirms imported notes (from a `.shotreview` folder made elsewhere) as Duvan's own, so they
    /// can reach Claude (S1). `noteIds == nil` confirms all of the film's imported notes.
    public func confirmImportedNotes(filmId: UUID, noteIds: [UUID]? = nil) async throws -> [Note] {
        try await send(
            method: "POST",
            path: "/api/films/\(filmId.uuidString)/notes/confirm-imported",
            body: ConfirmImportedNotesRequest(noteIds: noteIds)
        )
    }

    // MARK: - Blender Bridge Proxy

    public func bridgeScene(film: String? = nil, detail: String = "summary") async throws -> JSONValue {
        var queryItems: [String] = []
        let encodedDetail = detail.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? detail
        queryItems.append("detail=\(encodedDetail)")
        if let film, !film.isEmpty {
            let encodedFilm = film.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? film
            queryItems.append("film=\(encodedFilm)")
        }
        return try await send(
            method: "GET",
            path: "/api/bridge/scene?\(queryItems.joined(separator: "&"))",
            timeoutInterval: 45
        )
    }

    public func bridgeExec(_ request: BridgeExecRequest) async throws -> BridgeExecResult {
        try await send(
            method: "POST",
            path: "/api/bridge/exec",
            body: request,
            timeoutInterval: 150
        )
    }

    public func bridgeLook(_ request: BridgeLookRequest) async throws -> BridgeLookResult {
        try await send(
            method: "POST",
            path: "/api/bridge/look",
            body: request,
            timeoutInterval: 135
        )
    }

    public func bridgeSave(film: String? = nil) async throws -> BridgeSaveResult {
        try await send(
            method: "POST",
            path: "/api/bridge/save",
            body: BridgeSaveRequest(film: film),
            timeoutInterval: 45
        )
    }

    // MARK: - Generic Request Helpers

    public func send<Response: Decodable>(
        method: String,
        path: String,
        tokenOverride: String? = nil,
        timeoutInterval: TimeInterval = 120
    ) async throws -> Response {
        let data = try await rawRequest(
            method: method,
            path: path,
            tokenOverride: tokenOverride,
            timeoutInterval: timeoutInterval
        )
        return try LoopbackHTTP.decode(data)
    }

    public func send<Body: Encodable, Response: Decodable>(
        method: String,
        path: String,
        body: Body,
        tokenOverride: String? = nil,
        timeoutInterval: TimeInterval = 120
    ) async throws -> Response {
        let data = try await rawRequest(
            method: method,
            path: path,
            bodyData: LoopbackHTTP.encode(body),
            tokenOverride: tokenOverride,
            timeoutInterval: timeoutInterval
        )
        return try LoopbackHTTP.decode(data)
    }

    public func rawRequest(
        method: String,
        path: String,
        bodyData: Data? = nil,
        tokenOverride: String? = nil,
        includeAuthHeader: Bool = true,
        timeoutInterval: TimeInterval = 120
    ) async throws -> Data {
        let discovery = try readDiscovery()
        return try await LoopbackHTTP.request(
            session: session,
            port: discovery.port,
            method: method,
            path: path,
            bearerToken: includeAuthHeader ? (tokenOverride ?? discovery.token) : nil,
            bodyData: bodyData,
            timeout: timeoutInterval,
            errors: HubClientError.self
        )
    }
}
