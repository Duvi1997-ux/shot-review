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
            if let date = DateFormatters.fractionalISO8601.date(from: string) {
                return date
            }
            if let date = DateFormatters.standardISO8601.date(from: string) {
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

/// Shared date formatters (P4): building one per decoded date or log line was measurable.
/// `ISO8601DateFormatter` is thread-safe for formatting and parsing once configured, and these are
/// never reconfigured after creation.
enum DateFormatters {
    nonisolated(unsafe) static let fractionalISO8601: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    nonisolated(unsafe) static let standardISO8601: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// `yyyy-MM-dd` in UTC (log file names).
    nonisolated(unsafe) static let utcDay: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.formatOptions = [.withFullDate, .withDashSeparatorInDate]
        return f
    }()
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

        if let permissions {
            // Create the file with its final mode, so the data is never readable by others, even
            // for a moment (the umask can only remove bits, so set the mode again afterwards).
            let fd = open(tmpURL.path, O_WRONLY | O_CREAT | O_EXCL, mode_t(permissions))
            guard fd >= 0 else {
                let code = errno
                throw NSError(
                    domain: NSPOSIXErrorDomain,
                    code: Int(code),
                    userInfo: [NSLocalizedDescriptionKey: "Could not create \(tmpURL.path): \(String(cString: strerror(code)))"]
                )
            }
            created = true
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.close()
            try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: tmpURL.path)
        } else {
            try data.write(to: tmpURL, options: [])
            created = true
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

    static func dayString(from date: Date) -> String {
        DateFormatters.utcDay.string(from: date)
    }

    private static func timestampString(from date: Date) -> String {
        DateFormatters.fractionalISO8601.string(from: date)
    }
}
