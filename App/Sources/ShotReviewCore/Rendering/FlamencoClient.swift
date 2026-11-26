import Foundation

// MARK: - Errors

public enum FlamencoError: Error, LocalizedError, Sendable, Equatable {
    /// Connection failed or timed out. The message is user-facing.
    case unreachable(String)
    /// HTTP 404.
    case notFound
    /// Any other non-2xx answer (or a refused redirect, or an unreadable body).
    case server(status: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case .unreachable(let message): return message
        case .notFound: return "The render PC no longer has this job. Press Retry to send it again."
        case .server(let status, _):
            // The PC's own text stays out of what the app and Claude show; it is in the job log.
            return "The render PC sent an error (\(status)). Details are in the job log."
        }
    }
}

// MARK: - Models

public struct FlamencoWorker: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let status: String
    public init(id: String, name: String, status: String) {
        self.id = id; self.name = name; self.status = status
    }
}

public struct FlamencoJobType: Sendable, Equatable {
    public let name: String
    /// The integer `default` of the type's `script_version` setting; nil when it has none.
    public let scriptVersion: Int?
    public init(name: String, scriptVersion: Int?) {
        self.name = name; self.scriptVersion = scriptVersion
    }
}

public struct FlamencoJob: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let status: String
    public let type: String
    public let metadata: [String: String]?
    /// The job's string settings (`blendfile`, …); settings of other kinds, or unreadable ones, are left out.
    public let settings: [String: String]?
    public init(
        id: String, name: String, status: String, type: String, metadata: [String: String]? = nil,
        settings: [String: String]? = nil
    ) {
        self.id = id; self.name = name; self.status = status; self.type = type; self.metadata = metadata
        self.settings = settings
    }

    private enum CodingKeys: String, CodingKey { case id, name, status, type, metadata, settings }

    /// One setting value: kept only when it is a string.
    private struct LenientString: Decodable {
        let value: String?
        init(from decoder: Decoder) throws {
            value = try? decoder.singleValueContainer().decode(String.self)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        status = try c.decode(String.self, forKey: .status)
        type = try c.decode(String.self, forKey: .type)
        metadata = try c.decodeIfPresent([String: String].self, forKey: .metadata)
        settings = (try? c.decodeIfPresent([String: LenientString].self, forKey: .settings))?
            .flatMap { $0 }?.compactMapValues(\.value)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(status, forKey: .status)
        try c.encode(type, forKey: .type)
        try c.encodeIfPresent(metadata, forKey: .metadata)
        try c.encodeIfPresent(settings, forKey: .settings)
    }
}

public struct FlamencoTask: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let status: String
    public init(id: String, name: String, status: String) {
        self.id = id; self.name = name; self.status = status
    }
}

/// A job setting value; encodes as the bare JSON value.
public enum FlamencoSettingValue: Encodable, Sendable, Equatable {
    case string(String)
    case bool(Bool)
    case int(Int)

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        }
    }
}

public struct FlamencoSubmission: Encodable, Sendable {
    public var name: String
    public var type: String
    public var priority: Int
    public var settings: [String: FlamencoSettingValue]
    public var metadata: [String: String]
    public var shamanCheckoutId: String?

    public init(name: String, type: String, priority: Int,
                settings: [String: FlamencoSettingValue], metadata: [String: String],
                shamanCheckoutId: String?) {
        self.name = name; self.type = type; self.priority = priority
        self.settings = settings; self.metadata = metadata; self.shamanCheckoutId = shamanCheckoutId
    }

    private enum CodingKeys: String, CodingKey {
        case name, type, priority, settings, metadata, storage
        case submitterPlatform = "submitter_platform"
    }

    private enum StorageKeys: String, CodingKey { case shamanCheckoutId = "shaman_checkout_id" }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(type, forKey: .type)
        try c.encode(priority, forKey: .priority)
        try c.encode("darwin", forKey: .submitterPlatform)
        try c.encode(settings, forKey: .settings)
        try c.encode(metadata, forKey: .metadata)
        if let id = shamanCheckoutId {
            var s = c.nestedContainer(keyedBy: StorageKeys.self, forKey: .storage)
            try s.encode(id, forKey: .shamanCheckoutId)
        }
    }
}

// MARK: - Protocol

public protocol FlamencoAPI: Sendable {
    func version() async throws -> String
    func workers() async throws -> [FlamencoWorker]
    func jobTypes() async throws -> [FlamencoJobType]
    func shamanEnabled() async throws -> Bool
    func jobs() async throws -> [FlamencoJob]
    func submit(_ job: FlamencoSubmission) async throws -> FlamencoJob
    func job(id: String) async throws -> FlamencoJob
    func tasks(jobId: String) async throws -> [FlamencoTask]
    /// The last bytes of a task's log; "" when the Manager has none yet (204).
    func logTail(taskId: String) async throws -> String
    func setStatus(jobId: String, status: String, reason: String) async throws
    /// A job that is already gone (404) counts as deleted.
    func deleteJob(id: String) async throws
}

// MARK: - Client

public struct FlamencoClient: FlamencoAPI {
    private let baseURL: URL
    private let session: URLSession
    private let timeout: TimeInterval

    public init(baseURL: URL, session: URLSession = FlamencoClient.makeSession(), timeout: TimeInterval = 5) {
        self.baseURL = baseURL
        self.session = session
        self.timeout = timeout
    }

    /// Ephemeral, no cookies, no stored credentials, no proxy credentials, fails fast when offline.
    public static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.waitsForConnectivity = false
        config.connectionProxyDictionary = [:]
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }

    // MARK: Calls

    public func version() async throws -> String {
        struct Reply: Decodable { let version: String }
        return try await get(["api", "v3", "version"], as: Reply.self).version
    }

    public func workers() async throws -> [FlamencoWorker] {
        struct Reply: Decodable { let workers: [FlamencoWorker]? }
        return try await get(["api", "v3", "worker-mgt", "workers"], as: Reply.self).workers ?? []
    }

    public func jobTypes() async throws -> [FlamencoJobType] {
        struct Setting: Decodable {
            let key: String
            let defaultInt: Int?
            private enum CodingKeys: String, CodingKey { case key, `default` }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                key = (try? c.decode(String.self, forKey: .key)) ?? ""
                // `default` may be a number, string or bool depending on the setting.
                defaultInt = try? c.decodeIfPresent(Int.self, forKey: .default)
            }
        }
        struct JobType: Decodable { let name: String; let settings: [Setting]? }
        struct Reply: Decodable { let job_types: [JobType]? }
        let reply = try await get(["api", "v3", "jobs", "types"], as: Reply.self)
        return (reply.job_types ?? []).map { type in
            let version = type.settings?.first { $0.key == "script_version" }?.defaultInt
            return FlamencoJobType(name: type.name, scriptVersion: version)
        }
    }

    public func shamanEnabled() async throws -> Bool {
        struct Reply: Decodable { let shamanEnabled: Bool? }
        return try await get(["api", "v3", "configuration"], as: Reply.self).shamanEnabled ?? false
    }

    public func jobs() async throws -> [FlamencoJob] {
        struct Reply: Decodable { let jobs: [FlamencoJob]? }
        return try await get(["api", "v3", "jobs"], as: Reply.self).jobs ?? []
    }

    public func submit(_ job: FlamencoSubmission) async throws -> FlamencoJob {
        let body = try JSONEncoder().encode(job)
        let (data, _) = try await send("POST", ["api", "v3", "jobs"], body: body)
        return try decode(FlamencoJob.self, from: data)
    }

    public func job(id: String) async throws -> FlamencoJob {
        try Self.checkID(id)
        return try await get(["api", "v3", "jobs", id], as: FlamencoJob.self)
    }

    public func tasks(jobId: String) async throws -> [FlamencoTask] {
        try Self.checkID(jobId)
        struct Reply: Decodable { let tasks: [FlamencoTask]? }
        return try await get(["api", "v3", "jobs", jobId, "tasks"], as: Reply.self).tasks ?? []
    }

    public func logTail(taskId: String) async throws -> String {
        try Self.checkID(taskId)
        let (data, status) = try await send("GET", ["api", "v3", "tasks", taskId, "logtail"])
        if status == 204 { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    public func setStatus(jobId: String, status: String, reason: String) async throws {
        try Self.checkID(jobId)
        let body = try JSONEncoder().encode(["status": status, "reason": reason])
        _ = try await send("POST", ["api", "v3", "jobs", jobId, "setstatus"], body: body)
    }

    public func deleteJob(id: String) async throws {
        try Self.checkID(id)
        do {
            _ = try await send("DELETE", ["api", "v3", "jobs", id])
        } catch FlamencoError.notFound {
            return
        }
    }

    // MARK: Plumbing

    /// Ids come from server answers and go into URL paths: refuse anything that could reach another endpoint.
    private static func checkID(_ id: String) throws {
        let ok = !id.isEmpty && id != "." && id != ".."
            && id.utf8.allSatisfy { c in
                (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
                    || c == 0x2E || c == 0x5F || c == 0x2D
            }
        if !ok { throw FlamencoError.server(status: 0, message: "The render PC sent an id Shot Review can't use.") }
    }

    private func get<T: Decodable>(_ path: [String], as type: T.Type) async throws -> T {
        let (data, _) = try await send("GET", path)
        return try decode(type, from: data)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw FlamencoError.server(status: 200, message: "The render PC sent an answer Shot Review can't read.")
        }
    }

    private func send(_ method: String, _ path: [String], body: Data? = nil) async throws -> (Data, Int) {
        var url = baseURL
        for component in path { url.appendPathComponent(component) }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: SameHostRedirects())
        } catch let error as URLError where error.code != .cancelled {
            throw FlamencoError.unreachable(RenderPCState.unreachable.reason)
        }
        guard let http = response as? HTTPURLResponse else {
            throw FlamencoError.unreachable(RenderPCState.unreachable.reason)
        }
        switch http.statusCode {
        case 200..<300: return (data, http.statusCode)
        case 404: throw FlamencoError.notFound
        default: throw FlamencoError.server(status: http.statusCode, message: Self.errorMessage(from: data))
        }
    }

    private static func errorMessage(from data: Data) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let message = object["message"] as? String, !message.isEmpty {
            return message
        }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(text.prefix(200))
    }
}

/// Refuses a redirect to a different host, so the 3xx surfaces as an error instead of being followed.
private final class SameHostRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        let original = task.originalRequest?.url?.host?.lowercased()
        let target = request.url?.host?.lowercased()
        return original != nil && original == target ? request : nil
    }
}
