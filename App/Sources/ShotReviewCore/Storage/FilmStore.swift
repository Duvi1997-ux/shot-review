import Foundation

public struct FilmStore: Sendable {
    public let paths: AppPaths

    public init(paths: AppPaths = .default) {
        self.paths = paths
    }

    // MARK: - App-level files

    public func loadFilmLibrary() -> [FilmLibraryEntry] {
        guard FileManager.default.fileExists(atPath: paths.filmsJSONURL.path) else {
            return []
        }
        return (try? AtomicStore.readJSON([FilmLibraryEntry].self, from: paths.filmsJSONURL)) ?? []
    }

    public func saveFilmLibrary(_ entries: [FilmLibraryEntry]) throws {
        try AtomicStore.encodeAndWriteAtomic(entries, to: paths.filmsJSONURL)
    }

    public func loadSettings() -> AppSettings {
        guard FileManager.default.fileExists(atPath: paths.settingsJSONURL.path) else {
            return AppSettings()
        }
        return (try? AtomicStore.readJSON(AppSettings.self, from: paths.settingsJSONURL)) ?? AppSettings()
    }

    public func saveSettings(_ settings: AppSettings) throws {
        try AtomicStore.encodeAndWriteAtomic(settings, to: paths.settingsJSONURL)
    }

    /// `nil` when there is no `trust.json` yet (first run of a build with the S1 check).
    public func loadTrust() -> LocalTrustRecord? {
        guard FileManager.default.fileExists(atPath: paths.trustJSONURL.path) else {
            return nil
        }
        // An unreadable file trusts nothing: notes then show up as imported for Duvan to confirm.
        return (try? AtomicStore.readJSON(LocalTrustRecord.self, from: paths.trustJSONURL))
            ?? LocalTrustRecord(legacyDataAdopted: true)
    }

    public func saveTrust(_ trust: LocalTrustRecord) throws {
        try AtomicStore.encodeAndWriteAtomic(trust, to: paths.trustJSONURL, permissions: 0o600, prettyPrinted: false)
    }

    public func loadJobs() -> [RenderJob] {
        guard FileManager.default.fileExists(atPath: paths.jobsJSONURL.path) else {
            return []
        }
        return (try? AtomicStore.readJSON([RenderJob].self, from: paths.jobsJSONURL)) ?? []
    }

    public func saveJobs(_ jobs: [RenderJob]) throws {
        try AtomicStore.encodeAndWriteAtomic(jobs, to: paths.jobsJSONURL)
    }

    // MARK: - Per-film files

    public func loadFilm(mainBlendPath: String) throws -> Film? {
        let url = AppPaths.filmJSONURL(forMainBlendPath: mainBlendPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return try AtomicStore.readJSON(Film.self, from: url)
    }

    public func saveFilm(_ film: Film) throws {
        let url = AppPaths.filmJSONURL(forMainBlendPath: film.mainBlendPath)
        try AtomicStore.encodeAndWriteAtomic(film, to: url)
    }

    public func loadNotes(mainBlendPath: String) -> [Note] {
        let url = AppPaths.notesJSONURL(forMainBlendPath: mainBlendPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return []
        }
        return (try? AtomicStore.readJSON([Note].self, from: url)) ?? []
    }

    public func saveNotes(_ notes: [Note], mainBlendPath: String) throws {
        let url = AppPaths.notesJSONURL(forMainBlendPath: mainBlendPath)
        try AtomicStore.encodeAndWriteAtomic(notes, to: url)
    }

    public enum ArchivedNotesLoad: Sendable {
        /// The archive's notes; empty when the file doesn't exist.
        case notes([Note])
        /// The file exists but couldn't be read or decoded.
        case unreadable
    }

    public func loadArchivedNotesResult(mainBlendPath: String) -> ArchivedNotesLoad {
        let url = AppPaths.notesArchiveJSONURL(forMainBlendPath: mainBlendPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .notes([])
        }
        guard let notes = try? AtomicStore.readJSON([Note].self, from: url) else {
            return .unreadable
        }
        return .notes(notes)
    }

    public func loadArchivedNotes(mainBlendPath: String) -> [Note] {
        if case .notes(let notes) = loadArchivedNotesResult(mainBlendPath: mainBlendPath) {
            return notes
        }
        return []
    }

    public func saveArchivedNotes(_ notes: [Note], mainBlendPath: String) throws {
        let url = AppPaths.notesArchiveJSONURL(forMainBlendPath: mainBlendPath)
        try AtomicStore.encodeAndWriteAtomic(notes, to: url)
    }

    public func loadChannel(mainBlendPath: String) -> ChannelState {
        let url = AppPaths.channelJSONURL(forMainBlendPath: mainBlendPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ChannelState()
        }
        return (try? AtomicStore.readJSON(ChannelState.self, from: url)) ?? ChannelState()
    }

    public func saveChannel(_ channel: ChannelState, mainBlendPath: String) throws {
        let url = AppPaths.channelJSONURL(forMainBlendPath: mainBlendPath)
        try AtomicStore.encodeAndWriteAtomic(channel, to: url)
    }

    // MARK: - Relative Path Helper

    public static func relativeBlendPath(_ blendPath: String, relativeToFolder folder: String) -> String {
        let blendURL = URL(fileURLWithPath: blendPath).standardizedFileURL
        let folderURL = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL
        let folderPrefix = folderURL.path.hasSuffix("/") ? folderURL.path : folderURL.path + "/"
        if blendURL.path.hasPrefix(folderPrefix) {
            return String(blendURL.path.dropFirst(folderPrefix.count))
        }
        return blendURL.path
    }

    public static func absoluteBlendPath(_ relativeOrAbsolute: String, inFolder folder: String) -> String {
        if relativeOrAbsolute.hasPrefix("/") {
            return URL(fileURLWithPath: relativeOrAbsolute).standardizedFileURL.path
        }
        return URL(fileURLWithPath: folder, isDirectory: true)
            .appendingPathComponent(relativeOrAbsolute)
            .standardizedFileURL
            .path
    }

    // MARK: - Shot Merge on Re-detection (preserves UUIDs & revision state)

    private struct ShotMatchKey: Hashable {
        let blendFile: String
        let scene: String
        let name: String
    }

    public static func mergeDetectedShots(
        existing: [Shot],
        detectedByFile: [(blendFile: String, shots: [DetectedShot])]
    ) -> [Shot] {
        var existingByKey: [ShotMatchKey: [Shot]] = [:]
        for shot in existing {
            let key = ShotMatchKey(blendFile: shot.blendFile, scene: shot.scene, name: shot.name)
            existingByKey[key, default: []].append(shot)
        }

        var merged: [Shot] = []
        var order = 0

        for (blendFile, detectedShots) in detectedByFile {
            for detected in detectedShots {
                let key = ShotMatchKey(blendFile: blendFile, scene: detected.scene, name: detected.name)
                if var matches = existingByKey[key], !matches.isEmpty {
                    var prior = matches.removeFirst()
                    existingByKey[key] = matches

                    let rangeOrCameraChanged =
                        prior.frameStart != detected.frameStart ||
                        prior.frameEnd != detected.frameEnd ||
                        prior.camera != detected.camera

                    prior.order = order
                    prior.camera = detected.camera
                    prior.frameStart = detected.frameStart
                    prior.frameEnd = max(detected.frameStart, detected.frameEnd)
                    if rangeOrCameraChanged {
                        prior.dirtyPreview = true
                        prior.dirtyFinal = true
                        prior.dirtyReason = "Shot camera or frame range changed"
                    }
                    merged.append(prior)
                } else {
                    merged.append(
                        Shot(
                            id: UUID(),
                            name: detected.name,
                            order: order,
                            blendFile: blendFile,
                            scene: detected.scene,
                            camera: detected.camera,
                            frameStart: detected.frameStart,
                            frameEnd: detected.frameEnd,
                            enabled: true,
                            previewRev: nil,
                            finalRev: nil,
                            dirtyPreview: true,
                            dirtyFinal: true,
                            dirtyReason: nil
                        )
                    )
                }
                order += 1
            }
        }

        return merged
    }
}
