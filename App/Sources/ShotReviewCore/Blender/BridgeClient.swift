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

/// Every bridge client can also hand the render queue a snapshot of the open file; the default
/// below asks the bridge for one, and test doubles may override it.
public protocol BridgeCommunicating: SnapshotProviding {
    func listBridges() async -> [BridgeRegistration]
    func findBridge(forFilmPath filmPath: String?) async -> BridgeRegistration?
    func ping(bridge: BridgeRegistration) async throws -> BridgePingResponse
    func scene(bridge: BridgeRegistration, detail: String) async throws -> JSONValue
    func exec(bridge: BridgeRegistration, code: String, label: String) async throws -> BridgeExecResult
    /// Runs code and lets the bridge report which of `shots` the edit touched.
    func exec(bridge: BridgeRegistration, code: String, label: String, shots: [BridgeShotRef]) async throws -> BridgeExecResult
    func snapshot(bridge: BridgeRegistration, path: String) async throws -> BridgeSnapshotResult
    func look(bridge: BridgeRegistration, camera: String?, scene: String?, frame: Int, width: Int, path: String) async throws -> BridgeLookResult
    func save(bridge: BridgeRegistration) async throws -> BridgeSaveResult
    func shots(bridge: BridgeRegistration) async throws -> DetectedFilmInfo
}

public extension BridgeCommunicating {
    func exec(bridge: BridgeRegistration, code: String, label: String, shots: [BridgeShotRef]) async throws -> BridgeExecResult {
        try await exec(bridge: bridge, code: code, label: label)
    }

    /// Saves a copy of `blendPath` to the film's snapshots folder when a bridge has it open, then
    /// applies `SnapshotRetention`. Returns nil when no bridge has the file open.
    func snapshotIfOpen(film: Film, blendPath: String, revision: Int) async throws -> String? {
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
        SnapshotRetention.prune(in: snapshotsDir)
        return result.path
    }
}

// MARK: - Bridge Client Actor

public actor BridgeClient: BridgeCommunicating {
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

    /// Whether a bridge's Blender process is still running. Blender always runs as the same user
    /// as Shot Review, so a process we may not signal (`EPERM`) belongs to someone else, typically a
    /// reused pid on a shared Mac, and must not get the hub token (S4).
    public static func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return Darwin.kill(pid, 0) == 0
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
        Self.match(in: await listBridges(), forFilmPath: filmPath)
    }

    /// The bridge with `filmPath` open (as typed, or with symlinks resolved); with no path, the
    /// only bridge when exactly one is connected.
    public static func match(in bridges: [BridgeRegistration], forFilmPath filmPath: String?) -> BridgeRegistration? {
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

    /// Runs code with no film known: the bridge works out the open file's shots itself.
    public func exec(bridge: BridgeRegistration, code: String, label: String) async throws -> BridgeExecResult {
        try await sendExec(bridge: bridge, payload: Self.execPayload(code: code, label: label, shots: nil))
    }

    /// Runs code for a known film. `shots` is sent even when empty (none of the film's shots are in
    /// the open file), so the bridge marks no shots instead of guessing from its own detection (B15).
    public func exec(
        bridge: BridgeRegistration,
        code: String,
        label: String,
        shots: [BridgeShotRef]
    ) async throws -> BridgeExecResult {
        try await sendExec(bridge: bridge, payload: Self.execPayload(code: code, label: label, shots: shots))
    }

    struct ExecPayload: Encodable {
        let code: String
        let label: String
        let shots: [BridgeShotRef]?

        func encode(to encoder: Encoder) throws {
            enum Keys: String, CodingKey { case code, label, shots }
            var c = encoder.container(keyedBy: Keys.self)
            try c.encode(code, forKey: .code)
            try c.encode(label, forKey: .label)
            try c.encodeIfPresent(shots, forKey: .shots)
        }
    }

    static func execPayload(code: String, label: String, shots: [BridgeShotRef]?) -> ExecPayload {
        ExecPayload(code: code, label: label, shots: shots)
    }

    private func sendExec(bridge: BridgeRegistration, payload: ExecPayload) async throws -> BridgeExecResult {
        try await send(bridge: bridge, method: "POST", path: "/exec", body: payload, timeout: 135)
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
        scene: String?,
        frame: Int,
        width: Int,
        path: String
    ) async throws -> BridgeLookResult {
        struct Payload: Encodable {
            let camera: String?
            let scene: String?
            let frame: Int
            let width: Int
            let path: String
        }
        return try await send(
            bridge: bridge,
            method: "POST",
            path: "/look",
            body: Payload(camera: camera, scene: scene, frame: frame, width: width, path: path),
            timeout: 120
        )
    }

    public func save(bridge: BridgeRegistration) async throws -> BridgeSaveResult {
        try await send(bridge: bridge, method: "POST", path: "/save", timeout: 30)
    }

    public func shots(bridge: BridgeRegistration) async throws -> DetectedFilmInfo {
        try await send(bridge: bridge, method: "GET", path: "/shots", timeout: 30)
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
        bodyData: Data? = nil,
        timeout: TimeInterval
    ) async throws -> Response {
        let data = try await LoopbackHTTP.request(
            session: session,
            port: bridge.port,
            method: method,
            path: path,
            bearerToken: try await resolveToken(),
            bodyData: bodyData,
            timeout: timeout,
            errors: BridgeClientError.self
        )
        return try LoopbackHTTP.decode(data)
    }

    private func send<Body: Encodable, Response: Decodable>(
        bridge: BridgeRegistration,
        method: String,
        path: String,
        body: Body,
        timeout: TimeInterval
    ) async throws -> Response {
        try await send(bridge: bridge, method: method, path: path, bodyData: LoopbackHTTP.encode(body), timeout: timeout)
    }
}
