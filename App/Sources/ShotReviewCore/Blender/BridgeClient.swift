import Darwin
import Foundation

// MARK: - Bridge Client Protocol & Errors

public enum BridgeClientError: Error, LocalizedError, Sendable {
    case missingHubToken
    case invalidURL(String)
    case httpError(statusCode: Int, message: String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .missingHubToken:
            "Hub auth token is unavailable for Blender Bridge communication."
        case .invalidURL(let url):
            "Invalid Bridge URL: \(url)"
        case .httpError(let code, let message):
            "Blender Bridge returned HTTP \(code): \(message)"
        case .invalidResponse:
            "Unexpected non-HTTP response from Blender Bridge."
        }
    }
}

public protocol BridgeCommunicating: Sendable {
    func listBridges() async -> [BridgeRegistration]
    func findBridge(forFilmPath filmPath: String?) async -> BridgeRegistration?
    func ping(bridge: BridgeRegistration) async throws -> BridgePingResponse
    func scene(bridge: BridgeRegistration, detail: String) async throws -> JSONValue
    func exec(bridge: BridgeRegistration, code: String, label: String) async throws -> BridgeExecResult
    func snapshot(bridge: BridgeRegistration, path: String) async throws -> BridgeSnapshotResult
    func look(bridge: BridgeRegistration, camera: String?, frame: Int, width: Int, path: String) async throws -> BridgeLookResult
    func save(bridge: BridgeRegistration) async throws -> BridgeSaveResult
    func shots(bridge: BridgeRegistration) async throws -> DetectedFilmInfo
}

// MARK: - Bridge Client Actor

public actor BridgeClient: BridgeCommunicating, SnapshotProviding {
    public let paths: AppPaths
    private let session: URLSession
    private let tokenProvider: (@Sendable () async -> String?)?

    public init(
        paths: AppPaths = .default,
        session: URLSession = .shared,
        tokenProvider: (@Sendable () async -> String?)? = nil
    ) {
        self.paths = paths
        self.session = session
        self.tokenProvider = tokenProvider
    }

    // MARK: - Discovery & Stale PID Pruning

    public static func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        let res = Darwin.kill(pid, 0)
        if res == 0 {
            return true
        }
        return errno == EPERM
    }

    public static func normalizedPath(_ rawPath: String) -> String {
        URL(fileURLWithPath: rawPath).standardizedFileURL.path
    }

    public static func resolvedPath(_ rawPath: String) -> String {
        URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().standardizedFileURL.path
    }

    public func listBridges() async -> [BridgeRegistration] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: paths.bridgesDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var alive: [BridgeRegistration] = []
        for url in urls where url.pathExtension == "json" {
            guard let reg = try? AtomicStore.readJSON(BridgeRegistration.self, from: url) else {
                continue
            }
            if Self.isProcessAlive(reg.pid) {
                alive.append(reg)
            } else {
                try? fm.removeItem(at: url)
            }
        }
        return alive.sorted { $0.startedAt > $1.startedAt }
    }

    public func findBridge(forFilmPath filmPath: String?) async -> BridgeRegistration? {
        let bridges = await listBridges()
        if let filmPath, !filmPath.isEmpty {
            let targetStd = Self.normalizedPath(filmPath)
            let targetResolved = Self.resolvedPath(filmPath)
            return bridges.first { bridge in
                guard !bridge.filepath.isEmpty else { return false }
                let bridgeStd = Self.normalizedPath(bridge.filepath)
                if bridgeStd == targetStd {
                    return true
                }
                return Self.resolvedPath(bridge.filepath) == targetResolved
            }
        }
        return bridges.count == 1 ? bridges[0] : nil
    }

    // MARK: - Bridge HTTP Endpoints

    public func ping(bridge: BridgeRegistration) async throws -> BridgePingResponse {
        try await send(bridge: bridge, method: "GET", path: "/ping", timeout: 15)
    }

    public func scene(bridge: BridgeRegistration, detail: String = "summary") async throws -> JSONValue {
        let encodedDetail = detail.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? detail
        return try await send(bridge: bridge, method: "GET", path: "/scene?detail=\(encodedDetail)", timeout: 30)
    }

    public func exec(bridge: BridgeRegistration, code: String, label: String) async throws -> BridgeExecResult {
        struct Payload: Encodable {
            let code: String
            let label: String
        }
        return try await send(
            bridge: bridge,
            method: "POST",
            path: "/exec",
            body: Payload(code: code, label: label),
            timeout: 135
        )
    }

    public func snapshot(bridge: BridgeRegistration, path: String) async throws -> BridgeSnapshotResult {
        struct Payload: Encodable {
            let path: String
        }
        return try await send(
            bridge: bridge,
            method: "POST",
            path: "/snapshot",
            body: Payload(path: path),
            timeout: 120
        )
    }

    public func look(
        bridge: BridgeRegistration,
        camera: String?,
        frame: Int,
        width: Int,
        path: String
    ) async throws -> BridgeLookResult {
        struct Payload: Encodable {
            let camera: String?
            let frame: Int
            let width: Int
            let path: String
        }
        return try await send(
            bridge: bridge,
            method: "POST",
            path: "/look",
            body: Payload(camera: camera, frame: frame, width: width, path: path),
            timeout: 120
        )
    }

    public func save(bridge: BridgeRegistration) async throws -> BridgeSaveResult {
        try await send(bridge: bridge, method: "POST", path: "/save", timeout: 30)
    }

    public func shots(bridge: BridgeRegistration) async throws -> DetectedFilmInfo {
        try await send(bridge: bridge, method: "GET", path: "/shots", timeout: 30)
    }

    // MARK: - SnapshotProviding

    public func snapshotIfOpen(film: Film, blendPath: String, revision: Int) async throws -> String? {
        guard let bridge = await findBridge(forFilmPath: blendPath) else {
            return nil
        }
        let snapshotsDir = AppPaths.snapshotsDir(forMainBlendPath: film.mainBlendPath)
        try FileManager.default.createDirectory(at: snapshotsDir, withIntermediateDirectories: true)
        let destination = AppPaths.snapshotURL(forMainBlendPath: film.mainBlendPath, revision: revision)
        let result = try await snapshot(bridge: bridge, path: destination.path)
        guard result.ok, FileManager.default.fileExists(atPath: result.path) else {
            return nil
        }
        Self.pruneSnapshots(in: snapshotsDir, keepNewest: 3)
        return result.path
    }

    /// Retains only the newest `keepNewest` `.blend` snapshots per SPEC §7.
    public static func pruneSnapshots(in snapshotsDir: URL, keepNewest: Int = 3) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: snapshotsDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let blends = urls
            .filter { $0.pathExtension.lowercased() == "blend" }
            .sorted { lhs, rhs in
                let lRev = Int(lhs.deletingPathExtension().lastPathComponent) ?? -1
                let rRev = Int(rhs.deletingPathExtension().lastPathComponent) ?? -1
                if lRev != rRev {
                    return lRev > rRev
                }
                let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return lDate > rDate
            }
        guard blends.count > keepNewest else { return }
        for stale in blends.dropFirst(keepNewest) {
            try? fm.removeItem(at: stale)
        }
    }

    // MARK: - HTTP Helpers

    private func resolveToken() async throws -> String {
        if let provided = await tokenProvider?(), !provided.isEmpty {
            return provided
        }
        if let disc = try? HubAuth.readDiscovery(from: paths.hubJSONURL), !disc.token.isEmpty {
            return disc.token
        }
        throw BridgeClientError.missingHubToken
    }

    private func send<Response: Decodable>(
        bridge: BridgeRegistration,
        method: String,
        path: String,
        timeout: TimeInterval
    ) async throws -> Response {
        let data = try await rawRequest(bridge: bridge, method: method, path: path, bodyData: nil, timeout: timeout)
        return try ShotReviewJSON.makeDecoder().decode(Response.self, from: data)
    }

    private func send<Body: Encodable, Response: Decodable>(
        bridge: BridgeRegistration,
        method: String,
        path: String,
        body: Body,
        timeout: TimeInterval
    ) async throws -> Response {
        let bodyData = try ShotReviewJSON.makeEncoder(prettyPrinted: false).encode(body)
        let data = try await rawRequest(bridge: bridge, method: method, path: path, bodyData: bodyData, timeout: timeout)
        return try ShotReviewJSON.makeDecoder().decode(Response.self, from: data)
    }

    private func rawRequest(
        bridge: BridgeRegistration,
        method: String,
        path: String,
        bodyData: Data?,
        timeout: TimeInterval
    ) async throws -> Data {
        let token = try await resolveToken()
        let urlString = "http://127.0.0.1:\(bridge.port)\(path)"
        guard let url = URL(string: urlString) else {
            throw BridgeClientError.invalidURL(urlString)
        }

        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let bodyData {
            request.httpBody = bodyData
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BridgeClientError.invalidResponse
        }

        guard (200..<300).contains(http.statusCode) else {
            struct ErrorPayload: Decodable { let error: String }
            let message = (try? ShotReviewJSON.makeDecoder().decode(ErrorPayload.self, from: data).error)
                ?? String(data: data, encoding: .utf8)
                ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw BridgeClientError.httpError(statusCode: http.statusCode, message: message)
        }
        return data
    }
}

/// Bridges any `BridgeCommunicating` implementation into `SnapshotProviding` for `RenderQueue`.
public struct BridgeSnapshotAdapter: SnapshotProviding, Sendable {
    private let bridgeClient: any BridgeCommunicating

    public init(bridgeClient: any BridgeCommunicating) {
        self.bridgeClient = bridgeClient
    }

    public func snapshotIfOpen(film: Film, blendPath: String, revision: Int) async throws -> String? {
        if let native = bridgeClient as? (any SnapshotProviding) {
            return try await native.snapshotIfOpen(film: film, blendPath: blendPath, revision: revision)
        }
        guard let bridge = await bridgeClient.findBridge(forFilmPath: blendPath) else {
            return nil
        }
        let snapshotsDir = AppPaths.snapshotsDir(forMainBlendPath: film.mainBlendPath)
        try FileManager.default.createDirectory(at: snapshotsDir, withIntermediateDirectories: true)
        let destination = AppPaths.snapshotURL(forMainBlendPath: film.mainBlendPath, revision: revision)
        let result = try await bridgeClient.snapshot(bridge: bridge, path: destination.path)
        guard result.ok, FileManager.default.fileExists(atPath: result.path) else {
            return nil
        }
        BridgeClient.pruneSnapshots(in: snapshotsDir, keepNewest: 3)
        return result.path
    }
}
