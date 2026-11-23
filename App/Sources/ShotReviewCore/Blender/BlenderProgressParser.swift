import Foundation

// MARK: - Progress Types

public struct BlenderProgressSnapshot: Equatable, Sendable {
    public let currentFrame: Int?
    public let completedFrames: Int
    public let totalFrames: Int
    public let sampleDone: Int?
    public let sampleTotal: Int?
    public let lastSavedPath: String?
    public let averageSecondsPerFrame: Double?
    public let etaSeconds: Double?

    public init(
        currentFrame: Int?,
        completedFrames: Int,
        totalFrames: Int,
        sampleDone: Int?,
        sampleTotal: Int?,
        lastSavedPath: String?,
        averageSecondsPerFrame: Double?,
        etaSeconds: Double?
    ) {
        self.currentFrame = currentFrame
        self.completedFrames = completedFrames
        self.totalFrames = totalFrames
        self.sampleDone = sampleDone
        self.sampleTotal = sampleTotal
        self.lastSavedPath = lastSavedPath
        self.averageSecondsPerFrame = averageSecondsPerFrame
        self.etaSeconds = etaSeconds
    }

    public var progress: Double {
        guard totalFrames > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedFrames) / Double(totalFrames)))
    }
}

public struct BlenderProgressUpdate: Equatable, Sendable {
    public let parsedFrame: Int?
    public let savedPath: String?
    public let sampleDone: Int?
    public let sampleTotal: Int?
    public let snapshot: BlenderProgressSnapshot

    public var didChangeProgress: Bool {
        parsedFrame != nil || savedPath != nil || sampleDone != nil
    }
}

// MARK: - Parser

/// Parses Blender background render stdout/stderr lines (`Fra:N`, `Saved: '...'`, `Sample X/Y`)
/// and computes frame completion count and ETA from average seconds per saved frame.
public struct BlenderProgressParser: Sendable {
    public let totalFrames: Int
    public let initiallyCompletedFrames: Int
    public let startedAt: Date

    private var firstFrameAt: Date?
    private var currentFrame: Int?
    private var sampleDone: Int?
    private var sampleTotal: Int?
    private var lastSavedPath: String?
    private var savedPaths: Set<String> = []
    private var savedTimestamps: [Date] = []

    public init(
        totalFrames: Int,
        initiallyCompletedFrames: Int = 0,
        startedAt: Date = Date()
    ) {
        self.totalFrames = max(0, totalFrames)
        self.initiallyCompletedFrames = max(0, initiallyCompletedFrames)
        self.startedAt = startedAt
    }

    public var snapshot: BlenderProgressSnapshot {
        let completed = min(
            max(totalFrames, initiallyCompletedFrames + savedPaths.count),
            initiallyCompletedFrames + savedPaths.count
        )
        let avg = computeAverageSecondsPerFrame()
        let eta: Double?
        if completed >= totalFrames && totalFrames > 0 {
            eta = 0
        } else if let avg {
            let remaining = max(0, totalFrames - completed)
            eta = Double(remaining) * avg
        } else {
            eta = nil
        }

        return BlenderProgressSnapshot(
            currentFrame: currentFrame,
            completedFrames: completed,
            totalFrames: totalFrames,
            sampleDone: sampleDone,
            sampleTotal: sampleTotal,
            lastSavedPath: lastSavedPath,
            averageSecondsPerFrame: avg,
            etaSeconds: eta
        )
    }

    @discardableResult
    public mutating func ingest(line: String, at timestamp: Date = Date()) -> BlenderProgressUpdate {
        let parsedFrame = Self.extractFrameNumber(from: line)
        let savedPath = Self.extractSavedPath(from: line)
        let parsedSample = Self.extractSampleProgress(from: line)

        if let parsedFrame {
            if firstFrameAt == nil {
                firstFrameAt = timestamp
            }
            if currentFrame != parsedFrame {
                currentFrame = parsedFrame
                sampleDone = nil
                sampleTotal = nil
            }
        }

        if let (done, total) = parsedSample {
            sampleDone = done
            sampleTotal = total
        }

        if let savedPath {
            lastSavedPath = savedPath
            if savedPaths.insert(savedPath).inserted {
                savedTimestamps.append(timestamp)
            }
        }

        return BlenderProgressUpdate(
            parsedFrame: parsedFrame,
            savedPath: savedPath,
            sampleDone: parsedSample?.0,
            sampleTotal: parsedSample?.1,
            snapshot: snapshot
        )
    }

    private func computeAverageSecondsPerFrame() -> Double? {
        guard !savedTimestamps.isEmpty, let last = savedTimestamps.last else {
            return nil
        }
        let anchor = firstFrameAt ?? startedAt
        let elapsed = last.timeIntervalSince(anchor)
        if elapsed > 0 {
            return elapsed / Double(savedTimestamps.count)
        }
        let fallbackElapsed = last.timeIntervalSince(startedAt)
        if fallbackElapsed > 0 {
            return fallbackElapsed / Double(savedTimestamps.count)
        }
        return nil
    }

    // MARK: - Line Matchers

    // Compiled once: the parser sees every line Blender prints during a render.
    private static let framePattern = try! NSRegularExpression(pattern: #"Fra:(-?\d+)"#)
    private static let savedSingleQuotedPattern = try! NSRegularExpression(pattern: #"Saved:\s*'([^']+)'"#)
    private static let savedDoubleQuotedPattern = try! NSRegularExpression(pattern: #"Saved:\s*"([^"]+)""#)
    private static let samplePattern = try! NSRegularExpression(pattern: #"Sample\s+(\d+)\s*/\s*(\d+)"#)

    /// The range of the first match of `regex` in `line`, like `range(of:options: .regularExpression)`.
    private static func firstMatch(of regex: NSRegularExpression, in line: String) -> Range<String.Index>? {
        let searchRange = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = regex.firstMatch(in: line, range: searchRange) else { return nil }
        return Range(match.range, in: line)
    }

    /// Extracts `N` from `Fra:<N>` (e.g. `Fra:12 Mem:45.2M ...`).
    public static func extractFrameNumber(from line: String) -> Int? {
        guard let range = firstMatch(of: framePattern, in: line) else {
            return nil
        }
        let token = line[range].dropFirst(4) // drop "Fra:"
        return Int(token)
    }

    /// Extracts `<path>` from `Saved: '<path>'` (or double-quoted variant).
    public static func extractSavedPath(from line: String) -> String? {
        if let range = firstMatch(of: savedSingleQuotedPattern, in: line) {
            let match = String(line[range])
            if let firstQuote = match.firstIndex(of: "'"),
               let lastQuote = match.lastIndex(of: "'"),
               firstQuote < lastQuote {
                return String(match[match.index(after: firstQuote)..<lastQuote])
            }
        }
        if let range = firstMatch(of: savedDoubleQuotedPattern, in: line) {
            let match = String(line[range])
            if let firstQuote = match.firstIndex(of: "\""),
               let lastQuote = match.lastIndex(of: "\""),
               firstQuote < lastQuote {
                return String(match[match.index(after: firstQuote)..<lastQuote])
            }
        }
        return nil
    }

    /// Extracts `(done, total)` from `Sample <done>/<total>`.
    public static func extractSampleProgress(from line: String) -> (Int, Int)? {
        guard let range = firstMatch(of: samplePattern, in: line) else {
            return nil
        }
        let slice = String(line[range])
        let numbers = slice
            .components(separatedBy: CharacterSet.decimalDigits.inverted)
            .compactMap { Int($0) }
        guard numbers.count >= 2 else { return nil }
        return (numbers[0], numbers[1])
    }

    // MARK: - ETA Formatting

    /// Human-readable ETA for banners (e.g. `"about 6 min"`, `"about 45 s"`).
    public static func formatETAProse(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        if clamped < 1 {
            return "less than a second"
        }
        if clamped < 60 {
            let s = Int(clamped.rounded())
            return "about \(s) s"
        }
        if clamped < 3600 {
            let mins = max(1, Int((clamped / 60).rounded()))
            return "about \(mins) min"
        }
        let totalMins = Int((clamped / 60).rounded())
        let hours = totalMins / 60
        let mins = totalMins % 60
        if mins == 0 {
            return "about \(hours) h"
        }
        return "about \(hours) h \(mins) min"
    }

    /// Compact ETA for table/queue readouts (e.g. `"~1m 24s"`, `"~42s"`).
    public static func formatETACompact(_ seconds: Double) -> String {
        let clamped = max(0, Int(seconds.rounded()))
        if clamped < 60 {
            return "~\(clamped)s"
        }
        let mins = clamped / 60
        let secs = clamped % 60
        if mins < 60 {
            return secs == 0 ? "~\(mins)m" : "~\(mins)m \(secs)s"
        }
        let hours = mins / 60
        let remMins = mins % 60
        return remMins == 0 ? "~\(hours)h" : "~\(hours)h \(remMins)m"
    }
}
