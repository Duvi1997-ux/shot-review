import Foundation

public struct AppPaths: Sendable {
    public let appSupportDir: URL

    public init(appSupportDir: URL? = nil) {
        if let appSupportDir {
            self.appSupportDir = appSupportDir
        } else if let envDir = ProcessInfo.processInfo.environment["SHOTREVIEW_DATA_DIR"], !envDir.isEmpty {
            self.appSupportDir = URL(fileURLWithPath: envDir, isDirectory: true)
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                    .appendingPathComponent("Library/Application Support", isDirectory: true)
            self.appSupportDir = base.appendingPathComponent(ShotReviewInfo.appName, isDirectory: true)
        }
    }

    public static var `default`: AppPaths {
        AppPaths()
    }

    // MARK: - App-level paths

    public var hubJSONURL: URL {
        appSupportDir.appendingPathComponent("hub.json")
    }

    public var bridgesDir: URL {
        appSupportDir.appendingPathComponent("bridges", isDirectory: true)
    }

    public var filmsJSONURL: URL {
        appSupportDir.appendingPathComponent("films.json")
    }

    public var jobsJSONURL: URL {
        appSupportDir.appendingPathComponent("jobs.json")
    }

    public var settingsJSONURL: URL {
        appSupportDir.appendingPathComponent("settings.json")
    }

    public var logsDir: URL {
        appSupportDir.appendingPathComponent("logs", isDirectory: true)
    }

    public func jobLogURL(jobId: UUID) -> URL {
        logsDir.appendingPathComponent("job-\(jobId.uuidString).log")
    }

    // MARK: - Per-film paths

    /// Hidden per-film data directory: `<folder>/.shotreview/<mainStem>/`
    public static func filmDataDir(forMainBlendPath mainBlendPath: String) -> URL {
        let blendURL = URL(fileURLWithPath: mainBlendPath).standardizedFileURL
        let folderURL = blendURL.deletingLastPathComponent()
        let stem = blendURL.deletingPathExtension().lastPathComponent
        return folderURL
            .appendingPathComponent(".shotreview", isDirectory: true)
            .appendingPathComponent(stem, isDirectory: true)
    }

    public static func filmJSONURL(forMainBlendPath mainBlendPath: String) -> URL {
        filmDataDir(forMainBlendPath: mainBlendPath).appendingPathComponent("film.json")
    }

    public static func notesJSONURL(forMainBlendPath mainBlendPath: String) -> URL {
        filmDataDir(forMainBlendPath: mainBlendPath).appendingPathComponent("notes.json")
    }

    public static func channelJSONURL(forMainBlendPath mainBlendPath: String) -> URL {
        filmDataDir(forMainBlendPath: mainBlendPath).appendingPathComponent("channel.json")
    }

    public static func snapshotsDir(forMainBlendPath mainBlendPath: String) -> URL {
        filmDataDir(forMainBlendPath: mainBlendPath).appendingPathComponent("snapshots", isDirectory: true)
    }

    public static func snapshotURL(forMainBlendPath mainBlendPath: String, revision: Int) -> URL {
        snapshotsDir(forMainBlendPath: mainBlendPath).appendingPathComponent("\(revision).blend")
    }

    public static func looksDir(forMainBlendPath mainBlendPath: String) -> URL {
        filmDataDir(forMainBlendPath: mainBlendPath).appendingPathComponent("looks", isDirectory: true)
    }

    public static func lookPNGURL(forMainBlendPath mainBlendPath: String, shotName: String, frame: Int) -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let sanitized = shotName.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let safeShot = String(sanitized).trimmingCharacters(in: CharacterSet(charactersIn: "_."))
        let prefix = safeShot.isEmpty ? "shot" : safeShot
        return looksDir(forMainBlendPath: mainBlendPath)
            .appendingPathComponent("\(prefix)-f\(max(0, frame)).png")
    }

    public static func previewsDir(forMainBlendPath mainBlendPath: String) -> URL {
        filmDataDir(forMainBlendPath: mainBlendPath).appendingPathComponent("previews", isDirectory: true)
    }

    public static func finalsDir(forMainBlendPath mainBlendPath: String) -> URL {
        filmDataDir(forMainBlendPath: mainBlendPath).appendingPathComponent("finals", isDirectory: true)
    }

    public static func shotFramesDir(
        forMainBlendPath mainBlendPath: String,
        shotId: UUID,
        kind: RenderJobKind,
        revision: Int
    ) -> URL {
        let base = kind == .preview
            ? previewsDir(forMainBlendPath: mainBlendPath)
            : finalsDir(forMainBlendPath: mainBlendPath)
        return base
            .appendingPathComponent(shotId.uuidString, isDirectory: true)
            .appendingPathComponent(String(revision), isDirectory: true)
    }

    public static func shotMovieURL(
        forMainBlendPath mainBlendPath: String,
        shotId: UUID,
        kind: RenderJobKind,
        revision: Int
    ) -> URL {
        shotFramesDir(
            forMainBlendPath: mainBlendPath,
            shotId: shotId,
            kind: kind,
            revision: revision
        ).appendingPathComponent("shot.mov")
    }

    public static func shotFramePNGURL(
        forMainBlendPath mainBlendPath: String,
        shotId: UUID,
        kind: RenderJobKind,
        revision: Int,
        blendFrame: Int
    ) -> URL {
        let filename = String(format: "%04d.png", max(0, blendFrame))
        return shotFramesDir(
            forMainBlendPath: mainBlendPath,
            shotId: shotId,
            kind: kind,
            revision: revision
        ).appendingPathComponent(filename)
    }

    /// Returns the middle rendered PNG frame for a shot (preferring latest preview, falling back to final).
    public static func shotThumbnailPNGURL(for film: Film, shot: Shot) -> URL? {
        let fm = FileManager.default
        let candidates: [(RenderJobKind, Int)] = [
            shot.previewRev.map { (.preview, $0) },
            shot.finalRev.map { (.final, $0) },
        ].compactMap { $0 }

        for (kind, rev) in candidates {
            let dir = shotFramesDir(
                forMainBlendPath: film.mainBlendPath,
                shotId: shot.id,
                kind: kind,
                revision: rev
            )
            let midFrame = shot.frameStart + max(0, (shot.frameCount - 1) / 2)
            let midURL = dir.appendingPathComponent(String(format: "%04d.png", midFrame))
            if fm.fileExists(atPath: midURL.path) {
                return midURL
            }
            if let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                let pngs = urls
                    .filter { $0.pathExtension.lowercased() == "png" }
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                if !pngs.isEmpty {
                    return pngs[pngs.count / 2]
                }
            }
        }
        return nil
    }

    /// Returns the film cover thumbnail: middle frame of the first rendered preview shot.
    public static func filmCoverThumbnailURL(for film: Film) -> URL? {
        for shot in film.enabledShots {
            if let url = shotThumbnailPNGURL(for: film, shot: shot) {
                return url
            }
        }
        for shot in film.shots.sorted(by: { $0.order < $1.order }) {
            if let url = shotThumbnailPNGURL(for: film, shot: shot) {
                return url
            }
        }
        return nil
    }

    public static func noteImagesDir(forMainBlendPath mainBlendPath: String) -> URL {
        filmDataDir(forMainBlendPath: mainBlendPath).appendingPathComponent("notes", isDirectory: true)
    }

    public static func noteCompositedPNGURL(forMainBlendPath mainBlendPath: String, noteId: UUID) -> URL {
        noteImagesDir(forMainBlendPath: mainBlendPath).appendingPathComponent("\(noteId.uuidString).png")
    }

    public static func noteCleanPNGURL(forMainBlendPath mainBlendPath: String, noteId: UUID) -> URL {
        noteImagesDir(forMainBlendPath: mainBlendPath).appendingPathComponent("\(noteId.uuidString)-clean.png")
    }

    public static func rendersDir(forMainBlendPath mainBlendPath: String, customRendersFolder: String? = nil) -> URL {
        if let customRendersFolder, !customRendersFolder.isEmpty {
            return URL(fileURLWithPath: customRendersFolder, isDirectory: true)
        }
        let blendURL = URL(fileURLWithPath: mainBlendPath).standardizedFileURL
        return blendURL.deletingLastPathComponent().appendingPathComponent("renders", isDirectory: true)
    }

    // MARK: - Bundled / Repo Script Locator

    public static func scriptURL(named scriptName: String) -> URL? {
        let fm = FileManager.default

        if let envDir = ProcessInfo.processInfo.environment["SHOTREVIEW_SCRIPTS_DIR"], !envDir.isEmpty {
            let candidate = URL(fileURLWithPath: envDir, isDirectory: true).appendingPathComponent(scriptName)
            if fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }

        if let resourceURL = Bundle.main.resourceURL {
            let bundled = resourceURL
                .appendingPathComponent("Scripts", isDirectory: true)
                .appendingPathComponent(scriptName)
            if fm.fileExists(atPath: bundled.path) {
                return bundled
            }
        }

        // Development & test fallback: walk up from this source file to repo root `Tools/`.
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<8 {
            let candidate = dir.appendingPathComponent("Tools", isDirectory: true).appendingPathComponent(scriptName)
            if fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }

        let cwdCandidate = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("Tools", isDirectory: true)
            .appendingPathComponent(scriptName)
        if fm.fileExists(atPath: cwdCandidate.path) {
            return cwdCandidate
        }

        return nil
    }
}
