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

    /// Fingerprints of films and notes saved on this Mac (`LocalTrustRecord`, S1).
    public var trustJSONURL: URL {
        appSupportDir.appendingPathComponent("trust.json")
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
        // A video keeps its extension so it never collides with a `.blend` of the same stem.
        let stem = VideoProbe.isVideoPath(mainBlendPath)
            ? blendURL.lastPathComponent
            : blendURL.deletingPathExtension().lastPathComponent
        return folderURL
            .appendingPathComponent(".shotreview", isDirectory: true)
            .appendingPathComponent(stem, isDirectory: true)
    }

    /// `<video folder>/<video stem>.shotmap.json`
    public static func sidecarMapURL(forVideoPath videoPath: String) -> URL {
        let url = URL(fileURLWithPath: videoPath).standardizedFileURL
        return url.deletingLastPathComponent()
            .appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".shotmap.json")
    }

    public static func filmJSONURL(forMainBlendPath mainBlendPath: String) -> URL {
        filmDataDir(forMainBlendPath: mainBlendPath).appendingPathComponent("film.json")
    }

    public static func notesJSONURL(forMainBlendPath mainBlendPath: String) -> URL {
        filmDataDir(forMainBlendPath: mainBlendPath).appendingPathComponent("notes.json")
    }

    public static func notesArchiveJSONURL(forMainBlendPath mainBlendPath: String) -> URL {
        filmDataDir(forMainBlendPath: mainBlendPath).appendingPathComponent("notes-archive.json")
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

    /// Resolves the per-film final delivery folder: `film.rendersFolder` if non-empty, else `<film.folder>/renders`.
    public static func rendersDir(for film: Film) -> URL {
        if let custom = film.rendersFolder?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return URL(fileURLWithPath: film.folder, isDirectory: true)
            .appendingPathComponent("renders", isDirectory: true)
    }

    /// Sanitizes an arbitrary film or shot label for safe use in a delivery filename component.
    /// Preserves alphanumerics, `-`, and `_`, collapsing unsafe characters and whitespace into `_`.
    public static func sanitizedFilenameComponent(_ raw: String) -> String {
        var result = ""
        var lastWasUnderscore = false
        for scalar in raw.unicodeScalars {
            let isAllowed = CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_"
            if isAllowed {
                if scalar == "_" {
                    if !lastWasUnderscore {
                        result.append("_")
                        lastWasUnderscore = true
                    }
                } else {
                    result.unicodeScalars.append(scalar)
                    lastWasUnderscore = false
                }
            } else if !lastWasUnderscore {
                result.append("_")
                lastWasUnderscore = true
            }
        }
        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return trimmed.isEmpty ? "item" : trimmed
    }

    /// Sanitized main `.blend` filename stem used as prefix for final delivery `.mov` files.
    public static func filmFilenameStem(forMainBlendPath mainBlendPath: String) -> String {
        let stem = URL(fileURLWithPath: mainBlendPath)
            .standardizedFileURL
            .deletingPathExtension()
            .lastPathComponent
        return sanitizedFilenameComponent(stem)
    }

    public static func filmFilenameStem(for film: Film) -> String {
        filmFilenameStem(forMainBlendPath: film.mainBlendPath)
    }

    /// Computes the next non-overwriting versioned delivery URL `<rendersDir>/<prefix>_vNNN.mov`.
    /// Scans `rendersDir` for existing `<prefix>_v(\d{3,})\.mov` files and returns `maxVersion + 1` (starting at `1`),
    /// zero-padded to at least 3 digits. Never returns a path that already exists on disk.
    public static func nextDeliveryURL(in rendersDir: URL, prefix: String) -> URL {
        let safePrefix = sanitizedFilenameComponent(prefix)
        let fm = FileManager.default
        let pattern = "^\(NSRegularExpression.escapedPattern(for: safePrefix))_v(\\d{3,})\\.mov$"
        let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])

        var maxVersion = 0
        if let items = try? fm.contentsOfDirectory(
            at: rendersDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            for url in items {
                let name = url.lastPathComponent
                let nsRange = NSRange(name.startIndex..<name.endIndex, in: name)
                if let match = regex?.firstMatch(in: name, options: [], range: nsRange),
                   match.numberOfRanges >= 2,
                   let versionRange = Range(match.range(at: 1), in: name),
                   let version = Int(name[versionRange]) {
                    maxVersion = max(maxVersion, version)
                }
            }
        }

        var nextVersion = maxVersion + 1
        while true {
            let filename = String(format: "%@_v%03d.mov", safePrefix, nextVersion)
            let candidate = rendersDir.appendingPathComponent(filename)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            nextVersion += 1
        }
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
