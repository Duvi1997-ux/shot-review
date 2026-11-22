import Foundation
import os

// MARK: - JSON Coding

public enum ShotReviewJSON {
    public static func makeEncoder(prettyPrinted: Bool = true) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if prettyPrinted {
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        } else {
            encoder.outputFormatting = [.sortedKeys]
        }
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: string) {
                return date
            }
            let standard = ISO8601DateFormatter()
            standard.formatOptions = [.withInternetDateTime]
            if let date = standard.date(from: string) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO8601 date string: \(string)"
            )
        }
        return decoder
    }
}

// MARK: - Atomic File I/O

public enum AtomicStore {
    /// Atomically writes `data` to `url`. When `permissions` (e.g. `0o600`) is provided,
    /// the mode is applied to the temporary file prior to atomic rename.
    public static func writeAtomic(data: Data, to url: URL, permissions: Int? = nil) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let tmpURL = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        var created = false
        defer {
            if created {
                try? fm.removeItem(at: tmpURL)
            }
        }

        try data.write(to: tmpURL, options: [])
        created = true

        if let permissions {
            try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: tmpURL.path)
        }

        if rename(tmpURL.path, url.path) != 0 {
            let code = errno
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(code),
                userInfo: [
                    NSLocalizedDescriptionKey: "Atomic rename failed for \(url.path): \(String(cString: strerror(code)))"
                ]
            )
        }
        created = false
    }

    public static func encodeAndWriteAtomic<T: Encodable>(
        _ value: T,
        to url: URL,
        permissions: Int? = nil,
        prettyPrinted: Bool = true
    ) throws {
        let data = try ShotReviewJSON.makeEncoder(prettyPrinted: prettyPrinted).encode(value)
        try writeAtomic(data: data, to: url, permissions: permissions)
    }

    public static func readJSON<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        let data = try Data(contentsOf: url)
        return try ShotReviewJSON.makeDecoder().decode(type, from: data)
    }
}

// MARK: - 7-Day Rotating Logger

public final class RotatingLogger: Sendable {
    private let logsDir: URL
    private let retentionDays: Int
    private let lock = OSAllocatedUnfairLock()

    public init(logsDir: URL, retentionDays: Int = 7) {
        self.logsDir = logsDir
        self.retentionDays = max(1, retentionDays)
    }

    public func log(_ message: String, category: String = "hub") {
        let now = Date()
        let dayString = Self.dayString(from: now)
        let timestamp = Self.timestampString(from: now)
        let line = "[\(timestamp)] [\(category)] \(message)\n"
        guard let bytes = line.data(using: .utf8) else { return }

        lock.withLock {
            let fm = FileManager.default
            try? fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
            let fileURL = logsDir.appendingPathComponent("shotreview-\(dayString).log")
            if fm.fileExists(atPath: fileURL.path) {
                if let handle = try? FileHandle(forWritingTo: fileURL) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: bytes)
                }
            } else {
                try? bytes.write(to: fileURL, options: .atomic)
                pruneOldLogsLocked(now: now)
            }
        }
    }

    public func pruneOldLogs(now: Date = Date()) {
        lock.withLock {
            pruneOldLogsLocked(now: now)
        }
    }

    private func pruneOldLogsLocked(now: Date) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: logsDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86_400)
        for item in items where item.pathExtension == "log" {
            let vals = try? item.resourceValues(forKeys: [.contentModificationDateKey])
            if let modified = vals?.contentModificationDate, modified < cutoff {
                try? fm.removeItem(at: item)
            }
        }
    }

    private static func dayString(from date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    private static func timestampString(from date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }
}
