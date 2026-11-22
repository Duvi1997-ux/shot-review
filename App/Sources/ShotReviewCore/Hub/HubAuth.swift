import Foundation
import Security

public struct HubDiscovery: Codable, Equatable, Hashable, Sendable {
    public var port: Int
    public var token: String
    public var pid: Int32
    public var version: String

    public init(port: Int, token: String, pid: Int32 = ProcessInfo.processInfo.processIdentifier, version: String = ShotReviewInfo.version) {
        self.port = port
        self.token = token
        self.pid = pid
        self.version = version
    }
}

public enum HubAuthError: Error, LocalizedError, Sendable {
    case randomGenerationFailed(OSStatus)
    case discoveryNotFound(URL)

    public var errorDescription: String? {
        switch self {
        case .randomGenerationFailed(let status):
            "Failed to generate cryptographically random Hub token (OSStatus \(status))."
        case .discoveryNotFound(let url):
            "Hub discovery file not found at \(url.path)."
        }
    }
}

public enum HubAuth {
    /// Generates a 32-byte cryptographically random token encoded as 64 lowercase hex characters.
    public static func generateToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw HubAuthError.randomGenerationFailed(status)
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Constant-time comparison of two UTF-8 strings.
    public static func verifyToken(_ candidate: String, expected: String) -> Bool {
        let a = Array(candidate.utf8)
        let b = Array(expected.utf8)
        guard !b.isEmpty else { return false }

        let maxCount = max(a.count, b.count)
        var diff: UInt8 = a.count == b.count ? 0 : 1
        for i in 0..<maxCount {
            let lhs: UInt8 = i < a.count ? a[i] : 0
            let rhs: UInt8 = i < b.count ? b[i] : 0
            diff |= (lhs ^ rhs)
        }
        return diff == 0
    }

    public static func extractBearerToken(fromAuthorizationHeader header: String?) -> String? {
        guard let header else { return nil }
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 7 else { return nil }
        let prefix = trimmed.prefix(7)
        guard prefix.lowercased() == "bearer " else { return nil }
        let token = trimmed.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

    public static func writeDiscovery(_ discovery: HubDiscovery, to url: URL) throws {
        try AtomicStore.encodeAndWriteAtomic(discovery, to: url, permissions: 0o600)
    }

    public static func readDiscovery(from url: URL) throws -> HubDiscovery {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw HubAuthError.discoveryNotFound(url)
        }
        return try AtomicStore.readJSON(HubDiscovery.self, from: url)
    }

    public static func removeDiscovery(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}
