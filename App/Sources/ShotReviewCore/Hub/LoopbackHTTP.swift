import Foundation

/// Errors a loopback client reports. `HubClientError` and `BridgeClientError` satisfy it with
/// their enum cases, so the shared request code throws each client's own error type.
protocol LoopbackClientError: Error {
    static func invalidURL(_ url: String) -> Self
    static var invalidResponse: Self { get }
    static func httpError(statusCode: Int, message: String) -> Self
}

extension HubClientError: LoopbackClientError {}
extension BridgeClientError: LoopbackClientError {}

/// One JSON request to a server on 127.0.0.1 (the hub or a Blender bridge), shared by
/// `HubClient` and `BridgeClient`.
enum LoopbackHTTP {
    private struct ErrorPayload: Decodable { let error: String }

    static func encode<Body: Encodable>(_ body: Body) throws -> Data {
        try ShotReviewJSON.makeEncoder(prettyPrinted: false).encode(body)
    }

    static func decode<Response: Decodable>(_ data: Data) throws -> Response {
        try ShotReviewJSON.makeDecoder().decode(Response.self, from: data)
    }

    /// Sends the request and returns the body of a 2xx reply. Any other status throws
    /// `E.httpError` with the server's `{"error": …}` message, or the raw body text.
    static func request<E: LoopbackClientError>(
        session: URLSession,
        port: Int,
        method: String,
        path: String,
        bearerToken: String?,
        bodyData: Data?,
        timeout: TimeInterval,
        errors _: E.Type
    ) async throws -> Data {
        let urlString = "http://127.0.0.1:\(port)\(path)"
        guard let url = URL(string: urlString) else {
            throw E.invalidURL(urlString)
        }

        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        if let bearerToken {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
        if let bodyData {
            request.httpBody = bodyData
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw E.invalidResponse
        }

        guard (200..<300).contains(http.statusCode) else {
            let message = (try? ShotReviewJSON.makeDecoder().decode(ErrorPayload.self, from: data).error)
                ?? String(data: data, encoding: .utf8)
                ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw E.httpError(statusCode: http.statusCode, message: message)
        }
        return data
    }
}
