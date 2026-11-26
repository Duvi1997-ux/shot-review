import Foundation
import os

// MARK: - Job log

/// Appends to a job's log file (the Renders list's "Show Log"); a nil URL logs nowhere.
final class JobLogFile: Sendable {
    private let url: URL?
    private let lock = OSAllocatedUnfairLock()

    init(url: URL?) {
        self.url = url
        guard let url else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
    }

    func append(_ line: String) {
        appendRaw(Data((line.hasSuffix("\n") ? line : line + "\n").utf8))
    }

    func appendRaw(_ data: Data) {
        guard let url, !data.isEmpty else { return }
        lock.withLock {
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
    }
}
