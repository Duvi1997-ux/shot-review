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
        try await send(method: "POST", path: "/api/films/open", body: OpenFilmRequest(path: path))
    }

    public func getFilm(id: UUID) async throws -> FilmDetailResponse {
        try await send(method: "GET", path: "/api/films/\(id.uuidString)")
    }

    public func addBlend(filmId: UUID, path: String) async throws -> Film {
        try await send(method: "POST", path: "/api/films/\(filmId.uuidString)/add-blend", body: AddBlendRequest(path: path))
    }

    public func redetectFilm(id: UUID) async throws -> Film {
        try await send(method: "POST", path: "/api/films/\(id.uuidString)/redetect")
    }

    public func patchShot(filmId: UUID, shotId: UUID, patch: PatchShotRequest) async throws -> Film {
        try await send(method: "PATCH", path: "/api/films/\(filmId.uuidString)/shots/\(shotId.uuidString)", body: patch)
    }

    public func triggerOpen(path: String) async throws -> Film {
        try await send(method: "POST", path: "/api/open", body: OpenFilmRequest(path: path))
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

    public func queueFinals(filmId: UUID, shots: [String]? = nil, all: Bool = false) async throws -> [RenderJob] {
        try await send(
            method: "POST",
            path: "/api/films/\(filmId.uuidString)/render",
            body: QueueRenderRequest(shots: shots, all: all)
        )
    }

    public func listJobs() async throws -> [RenderJob] {
        try await send(method: "GET", path: "/api/jobs")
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

    public func resumeJob(id: UUID) async throws -> RenderJob {
        try await send(method: "POST", path: "/api/jobs/\(id.uuidString)/resume")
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
            bodyData: nil,
            tokenOverride: tokenOverride,
            timeoutInterval: timeoutInterval
        )
        return try ShotReviewJSON.makeDecoder().decode(Response.self, from: data)
    }

    public func send<Body: Encodable, Response: Decodable>(
        method: String,
        path: String,
        body: Body,
        tokenOverride: String? = nil,
        timeoutInterval: TimeInterval = 120
    ) async throws -> Response {
        let bodyData = try ShotReviewJSON.makeEncoder(prettyPrinted: false).encode(body)
        let data = try await rawRequest(
            method: method,
            path: path,
            bodyData: bodyData,
            tokenOverride: tokenOverride,
            timeoutInterval: timeoutInterval
        )
        return try ShotReviewJSON.makeDecoder().decode(Response.self, from: data)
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
        let urlString = "http://127.0.0.1:\(discovery.port)\(path)"
        guard let url = URL(string: urlString) else {
            throw HubClientError.invalidURL(urlString)
        }

        var request = URLRequest(url: url, timeoutInterval: timeoutInterval)
        request.httpMethod = method
        if includeAuthHeader {
            let token = tokenOverride ?? discovery.token
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let bodyData {
            request.httpBody = bodyData
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HubClientError.invalidResponse
        }

        guard (200..<300).contains(http.statusCode) else {
            struct ErrorPayload: Decodable { let error: String }
            let message = (try? ShotReviewJSON.makeDecoder().decode(ErrorPayload.self, from: data).error)
                ?? String(data: data, encoding: .utf8)
                ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw HubClientError.httpError(statusCode: http.statusCode, message: message)
        }
        return data
    }
}
