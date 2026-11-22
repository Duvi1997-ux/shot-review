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

    public static func previewsDir(forMainBlendPath mainBlendPath: String) -> URL {
        filmDataDir(forMainBlendPath: mainBlendPath).appendingPathComponent("previews", isDirectory: true)
    }

    public static func finalsDir(forMainBlendPath mainBlendPath: String) -> URL {
        filmDataDir(forMainBlendPath: mainBlendPath).appendingPathComponent("finals", isDirectory: true)
    }

    public static func noteImagesDir(forMainBlendPath mainBlendPath: String) -> URL {
        filmDataDir(forMainBlendPath: mainBlendPath).appendingPathComponent("notes", isDirectory: true)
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
