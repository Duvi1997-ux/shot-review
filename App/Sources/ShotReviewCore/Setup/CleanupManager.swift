import Foundation

// MARK: - Cleanup Models

public enum CleanupCategory: String, Codable, Equatable, Hashable, Sendable {
    case oldSnapshot
    case oldPreview
    case oldFinal

    public var displayName: String {
        switch self {
        case .oldSnapshot: "Old Snapshot"
        case .oldPreview: "Old Preview"
        case .oldFinal: "Old Final"
        }
    }
}

public struct CleanupItem: Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public let url: URL
    public let category: CleanupCategory
    public let sizeBytes: Int64
    public let description: String

    public init(
        id: UUID = UUID(),
        url: URL,
        category: CleanupCategory,
        sizeBytes: Int64,
        description: String
    ) {
        self.id = id
        self.url = url
        self.category = category
        self.sizeBytes = max(0, sizeBytes)
        self.description = description
    }
}

public struct FilmStorageReport: Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID { filmId }

    public let filmId: UUID
    public let filmName: String
    public let dataDir: URL
    public let totalBytes: Int64
    public let reclaimableBytes: Int64
    public let reclaimableItems: [CleanupItem]

    public init(
        filmId: UUID,
        filmName: String,
        dataDir: URL,
        totalBytes: Int64,
        reclaimableBytes: Int64,
        reclaimableItems: [CleanupItem]
    ) {
        self.filmId = filmId
        self.filmName = filmName
        self.dataDir = dataDir
        self.totalBytes = max(0, totalBytes)
        self.reclaimableBytes = max(0, reclaimableBytes)
        self.reclaimableItems = reclaimableItems
    }
}

public struct CleanupResult: Equatable, Sendable {
    public let trashedCount: Int
    public let reclaimedBytes: Int64
    public let failures: [String: String]

    public init(trashedCount: Int, reclaimedBytes: Int64, failures: [String: String] = [:]) {
        self.trashedCount = trashedCount
        self.reclaimedBytes = reclaimedBytes
        self.failures = failures
    }
}

// MARK: - Safe Storage & Clean-Up Manager

/// The one rule for which `.blend` snapshots stay in `.shotreview/<stem>/snapshots/`: the newest
/// `keepNewest` by revision (the file name), then modification date, then name. Applied by the bridge
/// client after each new snapshot and by Clean Up (which also spares snapshots unfinished jobs need).
public enum SnapshotRetention {
    public static let keepNewest = 3

    /// The folder's `.blend` snapshots, newest first.
    public static func newestFirst(in snapshotsDir: URL) -> [URL] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: snapshotsDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        func modified(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        return urls
            .filter { $0.pathExtension.lowercased() == "blend" }
            .sorted { lhs, rhs in
                let lhsRev = Int(lhs.deletingPathExtension().lastPathComponent)
                let rhsRev = Int(rhs.deletingPathExtension().lastPathComponent)
                if let l = lhsRev, let r = rhsRev, l != r {
                    return l > r
                }
                let lDate = modified(lhs)
                let rDate = modified(rhs)
                if lDate != rDate {
                    return lDate > rDate
                }
                return lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedDescending
            }
    }

    /// Deletes every snapshot beyond the newest `keepNewest`.
    public static func prune(in snapshotsDir: URL, keepNewest: Int = SnapshotRetention.keepNewest) {
        for stale in newestFirst(in: snapshotsDir).dropFirst(keepNewest) {
            try? FileManager.default.removeItem(at: stale)
        }
    }
}

public struct CleanupManager: Sendable {
    public static let defaultRetainedSnapshots = SnapshotRetention.keepNewest

    public let retainedSnapshots: Int

    public init(retainedSnapshots: Int = CleanupManager.defaultRetainedSnapshots) {
        self.retainedSnapshots = max(1, retainedSnapshots)
    }

    /// Analyzes `.shotreview/<stem>/` for a film and returns total size and safely reclaimable items.
    ///
    /// Safety guarantees (SPEC §7, §13, §14):
    /// - Keeps the newest `retainedSnapshots` (default 3) snapshots in `snapshots/`.
    /// - Protects every shot's current `previewRev` AND every `madeOnRev` / `fixedInRev` referenced by
    ///   any open (non-approved, non-wontfix, non-noted) note so Check Fixes keeps its Before and After frames.
    /// - Protects every shot's current `finalRev`.
    /// - Protects the revision folder (and snapshot) of every render job that has not completed yet:
    ///   queued, running and paused jobs always, and failed or cancelled jobs (which can be resumed)
    ///   while their revision is newer than the shot's current one. A paused final keeps its frames
    ///   for resume, and a running render never loses the folder it is writing into.
    /// - Never touches `film.json`, `notes.json`, `channel.json`, `notes/`, `renders/`, or any
    ///   `.blend` file outside `.shotreview/<stem>/snapshots/`.
    public func analyze(film: Film, notes: [Note], jobs: [RenderJob] = []) -> FilmStorageReport {
        let dataDir = AppPaths.filmDataDir(forMainBlendPath: film.mainBlendPath)
        let fm = FileManager.default
        guard fm.fileExists(atPath: dataDir.path) else {
            return FilmStorageReport(
                filmId: film.id,
                filmName: film.name,
                dataDir: dataDir,
                totalBytes: 0,
                reclaimableBytes: 0,
                reclaimableItems: []
            )
        }

        let totalBytes = Self.directorySizeBytes(at: dataDir)
        let shotsById = Dictionary(uniqueKeysWithValues: film.shots.map { ($0.id, $0) })

        // Build protected preview revisions per shot.
        var protectedPreviewRevs: [UUID: Set<Int>] = [:]
        for shot in film.shots {
            if let rev = shot.previewRev {
                protectedPreviewRevs[shot.id, default: []].insert(rev)
            }
        }
        // Open notes, and fixes Duvan hasn't approved yet (Check Fixes compares their frames).
        for note in notes where note.status.isOpen || note.status == .fixed {
            protectedPreviewRevs[note.shotId, default: []].insert(note.madeOnRev)
            if let fixedRev = note.fixedInRev {
                protectedPreviewRevs[note.shotId, default: []].insert(fixedRev)
            }
        }

        // Build protected final revisions per shot.
        var protectedFinalRevs: [UUID: Set<Int>] = [:]
        for shot in film.shots {
            if let rev = shot.finalRev {
                protectedFinalRevs[shot.id, default: []].insert(rev)
            }
        }

        // Protect revisions and snapshots that unfinished render jobs still need.
        var protectedSnapshotPaths: Set<String> = []
        for job in jobs where job.filmId == film.id && job.status != .completed {
            let currentRev: Int? = switch job.kind {
            case .preview: shotsById[job.shotId]?.previewRev
            case .final: shotsById[job.shotId]?.finalRev
            }
            let isActive = job.status == .queued || job.status == .running || job.status == .paused
            let isResumableAndNewer = currentRev.map { job.revision > $0 } ?? true
            guard isActive || isResumableAndNewer else { continue }

            switch job.kind {
            case .preview:
                protectedPreviewRevs[job.shotId, default: []].insert(job.revision)
            case .final:
                protectedFinalRevs[job.shotId, default: []].insert(job.revision)
            }
            if let snapshotPath = job.snapshotPath {
                protectedSnapshotPaths.insert(URL(fileURLWithPath: snapshotPath).standardizedFileURL.path)
            }
        }

        var items: [CleanupItem] = []

        // 1. Old snapshots beyond the newest 3 in `.shotreview/<stem>/snapshots/`.
        let snapshotsDir = AppPaths.snapshotsDir(forMainBlendPath: film.mainBlendPath)
        let snapshots = SnapshotRetention.newestFirst(in: snapshotsDir)
        for oldSnap in snapshots.dropFirst(retainedSnapshots)
        where !protectedSnapshotPaths.contains(oldSnap.standardizedFileURL.path) {
            items.append(
                CleanupItem(
                    url: oldSnap,
                    category: .oldSnapshot,
                    sizeBytes: Self.fileSizeBytes(at: oldSnap),
                    description: "Old snapshot \(oldSnap.lastPathComponent)"
                )
            )
        }

        // 2. Old preview revision folders (`previews/<shotId>/<rev>/`).
        let previewsDir = AppPaths.previewsDir(forMainBlendPath: film.mainBlendPath)
        items.append(
            contentsOf: scanSupersededRevisions(
                in: previewsDir,
                category: .oldPreview,
                labelPrefix: "Old preview",
                shotsById: shotsById,
                protectedRevs: protectedPreviewRevs
            )
        )

        // 3. Old final revision folders (`finals/<shotId>/<rev>/`).
        let finalsDir = AppPaths.finalsDir(forMainBlendPath: film.mainBlendPath)
        items.append(
            contentsOf: scanSupersededRevisions(
                in: finalsDir,
                category: .oldFinal,
                labelPrefix: "Old final",
                shotsById: shotsById,
                protectedRevs: protectedFinalRevs
            )
        )

        items.sort { lhs, rhs in
            if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes > rhs.sizeBytes }
            return lhs.description.localizedStandardCompare(rhs.description) == .orderedAscending
        }

        let reclaimable = items.reduce(Int64(0)) { $0 + $1.sizeBytes }
        return FilmStorageReport(
            filmId: film.id,
            filmName: film.name,
            dataDir: dataDir,
            totalBytes: totalBytes,
            reclaimableBytes: reclaimable,
            reclaimableItems: items
        )
    }

    /// Moves each approved cleanup item to the macOS Trash. Never deletes permanently (SPEC §3, §14).
    public func executeCleanup(
        items: [CleanupItem],
        trashHandler: ((URL) throws -> Void)? = nil
    ) -> CleanupResult {
        let fm = FileManager.default
        var trashedCount = 0
        var reclaimedBytes: Int64 = 0
        var failures: [String: String] = [:]

        for item in items {
            guard fm.fileExists(atPath: item.url.path) else {
                continue
            }
            do {
                if let trashHandler {
                    try trashHandler(item.url)
                } else {
                    try fm.trashItem(at: item.url, resultingItemURL: nil)
                }
                trashedCount += 1
                reclaimedBytes += item.sizeBytes
            } catch {
                failures[item.url.path] = error.localizedDescription
            }
        }

        return CleanupResult(
            trashedCount: trashedCount,
            reclaimedBytes: reclaimedBytes,
            failures: failures
        )
    }

    // MARK: - Internal Helpers

    private func scanSupersededRevisions(
        in baseDir: URL,
        category: CleanupCategory,
        labelPrefix: String,
        shotsById: [UUID: Shot],
        protectedRevs: [UUID: Set<Int>]
    ) -> [CleanupItem] {
        let fm = FileManager.default
        guard let shotDirs = try? fm.contentsOfDirectory(
            at: baseDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var found: [CleanupItem] = []

        for shotDir in shotDirs {
            guard (try? shotDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                continue
            }
            guard let shotId = UUID(uuidString: shotDir.lastPathComponent) else {
                continue
            }

            let shotName = shotsById[shotId]?.name ?? String(shotId.uuidString.prefix(8))
            let protected = protectedRevs[shotId] ?? []

            guard let revDirs = try? fm.contentsOfDirectory(
                at: shotDir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            for revDir in revDirs {
                guard (try? revDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                      let rev = Int(revDir.lastPathComponent)
                else {
                    continue
                }

                if protected.contains(rev) {
                    continue
                }

                let size = Self.directorySizeBytes(at: revDir)
                found.append(
                    CleanupItem(
                        url: revDir,
                        category: category,
                        sizeBytes: size,
                        description: "\(labelPrefix): \(shotName) rev \(rev)"
                    )
                )
            }
        }

        return found
    }

    public static func fileSizeBytes(at url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return 0
        }
        if let size = values.fileSize, size > 0 {
            return Int64(size)
        }
        if let alloc = values.totalFileAllocatedSize ?? values.fileAllocatedSize {
            return Int64(alloc)
        }
        return 0
    }

    public static func directorySizeBytes(at url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return 0
        }
        if !isDir.boolValue {
            return fileSizeBytes(at: url)
        }

        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey]
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: nil
        ) else {
            return 0
        }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: Set(keys)),
                  vals.isRegularFile == true
            else {
                continue
            }
            if let size = vals.fileSize, size > 0 {
                total += Int64(size)
            } else if let alloc = vals.totalFileAllocatedSize {
                total += Int64(alloc)
            }
        }
        return total
    }
}
