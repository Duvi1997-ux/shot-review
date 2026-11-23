import Foundation
import Network
import os

// MARK: - HTTP Types

public struct HTTPRequest: Sendable {
    public let method: String
    public let path: String
    public let rawTarget: String
    public let queryItems: [String: String]
    public let headers: [String: String]
    public let body: Data

    public init(
        method: String,
        path: String,
        rawTarget: String,
        queryItems: [String: String],
        headers: [String: String],
        body: Data
    ) {
        self.method = method
        self.path = path
        self.rawTarget = rawTarget
        self.queryItems = queryItems
        self.headers = headers
        self.body = body
    }

    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }
}

public struct HTTPResponse: Sendable {
    public let statusCode: Int
    public let reasonPhrase: String
    public let headers: [String: String]
    public let body: Data

    public init(
        statusCode: Int,
        reasonPhrase: String? = nil,
        headers: [String: String] = [:],
        body: Data = Data()
    ) {
        self.statusCode = statusCode
        self.reasonPhrase = reasonPhrase ?? Self.defaultReasonPhrase(for: statusCode)
        self.headers = headers
        self.body = body
    }

    public static func json<T: Encodable>(status: Int = 200, value: T) -> HTTPResponse {
        do {
            let data = try ShotReviewJSON.makeEncoder(prettyPrinted: false).encode(value)
            return HTTPResponse(
                statusCode: status,
                headers: ["Content-Type": "application/json; charset=utf-8"],
                body: data
            )
        } catch {
            return .error(status: 500, message: "Failed to encode response: \(error.localizedDescription)")
        }
    }

    public static func error(status: Int, message: String) -> HTTPResponse {
        struct ErrorBody: Encodable {
            let error: String
        }
        return .json(status: status, value: ErrorBody(error: message))
    }

    public static func empty(status: Int = 204) -> HTTPResponse {
        HTTPResponse(statusCode: status)
    }

    public func serialize() -> Data {
        var headerLines = ["HTTP/1.1 \(statusCode) \(reasonPhrase)"]
        var mergedHeaders = headers
        mergedHeaders["Content-Length"] = "\(body.count)"
        mergedHeaders["Connection"] = "close"
        for (key, value) in mergedHeaders.sorted(by: { $0.key < $1.key }) {
            headerLines.append("\(key): \(value)")
        }
        headerLines.append("")
        headerLines.append("")

        var data = Data(headerLines.joined(separator: "\r\n").utf8)
        data.append(body)
        return data
    }

    private static func defaultReasonPhrase(for code: Int) -> String {
        switch code {
        case 200: "OK"
        case 201: "Created"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 413: "Payload Too Large"
        case 500: "Internal Server Error"
        default: "Status \(code)"
        }
    }
}

public enum HTTPServerError: Error, LocalizedError, Sendable {
    case noAvailablePort(ClosedRange<UInt16>)
    case listenerFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noAvailablePort(let range):
            "Could not bind Hub HTTP server to any port in \(range.lowerBound)...\(range.upperBound) on 127.0.0.1."
        case .listenerFailed(let message):
            "Hub HTTP listener failed: \(message)"
        }
    }
}

// MARK: - Network.framework Loopback HTTP Server

public final class HTTPServer: @unchecked Sendable {
    public typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse
    /// Decides from the headers alone (lower-cased names) whether a request may be served; checked
    /// before any body is read, so an unauthenticated client can't make the hub buffer data (S3).
    public typealias HeaderAuthorizer = @Sendable (_ headers: [String: String]) -> Bool

    private let portRange: ClosedRange<UInt16>
    private let handler: Handler
    private let authorizeHeaders: HeaderAuthorizer?
    private let requestTimeout: TimeInterval
    private let queue = DispatchQueue(label: "com.duvanprieto.shotreview.httpserver", qos: .userInitiated)
    private let stateLock = OSAllocatedUnfairLock()
    private var listener: NWListener?
    private var boundPort: UInt16?
    private var activeConnections: [ObjectIdentifier: NWConnection] = [:]

    /// Largest request body the hub accepts. Hub bodies are small JSON (notes with drawings, code
    /// for Blender, questions); 8 MB leaves plenty of room.
    public static let maxRequestBodyBytes = 8 * 1024 * 1024

    /// - Parameters:
    ///   - authorizeHeaders: optional early check on the request headers (the bearer token).
    ///   - requestTimeout: a connection that hasn't sent a complete request within this many
    ///     seconds is closed (slow or idle clients can't hold connections open).
    public init(
        portRange: ClosedRange<UInt16> = 7790...7799,
        requestTimeout: TimeInterval = 30,
        authorizeHeaders: HeaderAuthorizer? = nil,
        handler: @escaping Handler
    ) {
        self.portRange = portRange
        self.requestTimeout = requestTimeout
        self.authorizeHeaders = authorizeHeaders
        self.handler = handler
    }

    public var port: Int? {
        stateLock.withLock { boundPort.map(Int.init) }
    }

    /// Starts the HTTP server bound strictly to `127.0.0.1` and returns the bound port.
    public func start() async throws -> Int {
        var lastError: Error?

        for candidatePort in portRange {
            do {
                let (newListener, actualPort) = try await tryStartListener(on: candidatePort)
                stateLock.withLock {
                    self.listener = newListener
                    self.boundPort = actualPort
                }
                return Int(actualPort)
            } catch {
                lastError = error
                continue
            }
        }

        if let lastError, portRange.lowerBound == portRange.upperBound {
            throw HTTPServerError.listenerFailed(lastError.localizedDescription)
        }
        throw HTTPServerError.noAvailablePort(portRange)
    }

    public func stop() {
        let (oldListener, connections): (NWListener?, [NWConnection]) = stateLock.withLock {
            let l = self.listener
            let conns = Array(self.activeConnections.values)
            self.listener = nil
            self.boundPort = nil
            self.activeConnections.removeAll()
            return (l, conns)
        }
        oldListener?.cancel()
        for conn in connections {
            conn.cancel()
        }
    }

    private func tryStartListener(on candidatePort: UInt16) async throws -> (NWListener, UInt16) {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port = candidatePort == 0
            ? .any
            : (NWEndpoint.Port(rawValue: candidatePort) ?? .any)
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)

        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }

        let resolvedPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)

            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let alreadyResumed = resumed.withLock { flag -> Bool in
                        if flag { return true }
                        flag = true
                        return false
                    }
                    guard !alreadyResumed else { return }
                    let actual = listener.port?.rawValue ?? candidatePort
                    continuation.resume(returning: actual)
                case .failed(let error):
                    let alreadyResumed = resumed.withLock { flag -> Bool in
                        if flag { return true }
                        flag = true
                        return false
                    }
                    if !alreadyResumed {
                        listener.cancel()
                        continuation.resume(throwing: error)
                    }
                case .cancelled:
                    let alreadyResumed = resumed.withLock { flag -> Bool in
                        if flag { return true }
                        flag = true
                        return false
                    }
                    if !alreadyResumed {
                        continuation.resume(throwing: HTTPServerError.listenerFailed("Listener cancelled before becoming ready."))
                    }
                default:
                    break
                }
            }

            listener.start(queue: queue)
        }

        return (listener, resolvedPort)
    }

    private func accept(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        stateLock.withLock {
            activeConnections[key] = connection
        }

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.removeConnection(key)
            default:
                break
            }
        }

        connection.start(queue: queue)

        // Close the connection if a full request doesn't arrive in time (S3). Long-poll waits are
        // not affected: the clock stops once the request has been read.
        let requestReceived = OSAllocatedUnfairLock(initialState: false)
        queue.asyncAfter(deadline: .now() + requestTimeout) { [weak connection] in
            guard let connection, !requestReceived.withLock({ $0 }) else { return }
            connection.cancel()
        }
        receiveLoop(connection: connection, buffer: Data(), requestReceived: requestReceived)
    }

    private func removeConnection(_ key: ObjectIdentifier) {
        _ = stateLock.withLock {
            activeConnections.removeValue(forKey: key)
        }
    }

    private func receiveLoop(
        connection: NWConnection,
        buffer: Data,
        requestReceived: OSAllocatedUnfairLock<Bool>
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] chunk, _, isComplete, error in
            guard let self else { return }

            var accumulated = buffer
            if let chunk, !chunk.isEmpty {
                accumulated.append(chunk)
            }

            switch Self.parseRequest(from: accumulated, authorizeHeaders: self.authorizeHeaders) {
            case .complete(let request):
                requestReceived.withLock { $0 = true }
                let handler = self.handler
                Task {
                    let response = await handler(request)
                    self.send(response: response, on: connection)
                }
            case .incomplete:
                if error != nil || isComplete {
                    if !accumulated.isEmpty {
                        self.send(response: .error(status: 400, message: "Incomplete HTTP request"), on: connection)
                    } else {
                        connection.cancel()
                    }
                } else {
                    self.receiveLoop(connection: connection, buffer: accumulated, requestReceived: requestReceived)
                }
            case .invalid(let status, let message):
                requestReceived.withLock { $0 = true }
                self.send(response: .error(status: status, message: message), on: connection)
            }
        }
    }

    private func send(response: HTTPResponse, on connection: NWConnection) {
        let payload = response.serialize()
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - HTTP/1.1 Parser

    public enum ParseResult: Sendable {
        case incomplete
        case complete(HTTPRequest)
        case invalid(status: Int, message: String)
    }

    private static let headerDelimiter = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n

    public static func parseRequest(from data: Data, authorizeHeaders: HeaderAuthorizer? = nil) -> ParseResult {
        guard let delimiterRange = data.range(of: headerDelimiter) else {
            if data.count > 65_536 {
                return .invalid(status: 400, message: "HTTP headers too large")
            }
            return .incomplete
        }

        let headerData = data[data.startIndex..<delimiterRange.lowerBound]
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            return .invalid(status: 400, message: "Invalid UTF-8 in HTTP headers")
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            return .invalid(status: 400, message: "Missing HTTP request line")
        }

        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            return .invalid(status: 400, message: "Malformed HTTP request line")
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty {
                headers[name] = value
            }
        }

        // Reject before looking at (or waiting for) the body.
        if let authorizeHeaders, !authorizeHeaders(headers) {
            return .invalid(status: 401, message: "Unauthorized")
        }
        if headers["transfer-encoding"] != nil {
            return .invalid(status: 400, message: "Chunked request bodies are not supported")
        }

        let contentLength: Int
        if let lengthStr = headers["content-length"] {
            guard let parsed = Int(lengthStr), parsed >= 0 else {
                return .invalid(status: 400, message: "Invalid Content-Length header")
            }
            if parsed > maxRequestBodyBytes {
                return .invalid(status: 413, message: "Request body exceeds limit")
            }
            contentLength = parsed
        } else {
            contentLength = 0
        }

        let bodyStart = delimiterRange.upperBound
        let availableBodyCount = data.count - bodyStart
        if availableBodyCount < contentLength {
            return .incomplete
        }

        let bodyEnd = bodyStart + contentLength
        let body = contentLength > 0 ? Data(data[bodyStart..<bodyEnd]) : Data()

        let (decodedPath, queryItems) = parseTarget(rawTarget)
        let request = HTTPRequest(
            method: method,
            path: decodedPath,
            rawTarget: rawTarget,
            queryItems: queryItems,
            headers: headers,
            body: body
        )
        return .complete(request)
    }

    private static func parseTarget(_ rawTarget: String) -> (String, [String: String]) {
        guard let components = URLComponents(string: "http://127.0.0.1" + rawTarget) else {
            let fallbackPath = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawTarget
            return (fallbackPath, [:])
        }
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }
        return (components.path, query)
    }
}
