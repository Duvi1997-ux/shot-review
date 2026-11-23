import Foundation

// MARK: - Setup Models

public enum SetupCheckState: String, Codable, Equatable, Hashable, Sendable {
    case installed
    case needsUpdate
    case missing
    case warning
}

public struct SetupCheckStatus: Equatable, Hashable, Sendable {
    public let state: SetupCheckState
    public let detail: String

    public init(state: SetupCheckState, detail: String) {
        self.state = state
        self.detail = detail
    }
}

public struct SetupActionResult: Equatable, Hashable, Sendable {
    public let status: SetupCheckStatus
    public let message: String
    public let fallbackJSON: String?
    public let backupPath: String?

    public init(
        status: SetupCheckStatus,
        message: String,
        fallbackJSON: String? = nil,
        backupPath: String? = nil
    ) {
        self.status = status
        self.message = message
        self.fallbackJSON = fallbackJSON
        self.backupPath = backupPath
    }
}

public struct SetupSnapshot: Equatable, Hashable, Sendable {
    public let mcpServer: SetupCheckStatus
    public let skill: SetupCheckStatus
    public let blenderAddon: SetupCheckStatus
    public let blenderVersion: String?
    public let blenderFullVersion: String?

    public init(
        mcpServer: SetupCheckStatus,
        skill: SetupCheckStatus,
        blenderAddon: SetupCheckStatus,
        blenderVersion: String?,
        blenderFullVersion: String?
    ) {
        self.mcpServer = mcpServer
        self.skill = skill
        self.blenderAddon = blenderAddon
        self.blenderVersion = blenderVersion
        self.blenderFullVersion = blenderFullVersion
    }
}

// MARK: - Injectable Environment

public struct SetupEnvironment: Sendable {
    public var claudeJSONURL: URL
    public var skillDestinationDir: URL
    public var blenderUserSupportDir: URL
    public var mcpExecutablePath: String
    public var bundledSkillURL: URL?
    public var bundledAddonZipURL: URL?
    public var blenderPath: String
    public var claudeCLISearchPaths: [String]
    public var blenderVersionOverride: String?
    public var verifyDelaySeconds: TimeInterval
    public var skipBlenderCLIInstall: Bool

    public init(
        claudeJSONURL: URL,
        skillDestinationDir: URL,
        blenderUserSupportDir: URL,
        mcpExecutablePath: String,
        bundledSkillURL: URL?,
        bundledAddonZipURL: URL?,
        blenderPath: String = AppSettings.defaultBlenderPath,
        claudeCLISearchPaths: [String] = SetupEnvironment.defaultClaudeCLISearchPaths(),
        blenderVersionOverride: String? = nil,
        verifyDelaySeconds: TimeInterval = 5.0,
        skipBlenderCLIInstall: Bool = false
    ) {
        self.claudeJSONURL = claudeJSONURL
        self.skillDestinationDir = skillDestinationDir
        self.blenderUserSupportDir = blenderUserSupportDir
        self.mcpExecutablePath = mcpExecutablePath
        self.bundledSkillURL = bundledSkillURL
        self.bundledAddonZipURL = bundledAddonZipURL
        self.blenderPath = blenderPath
        self.claudeCLISearchPaths = claudeCLISearchPaths
        self.blenderVersionOverride = blenderVersionOverride
        self.verifyDelaySeconds = verifyDelaySeconds
        self.skipBlenderCLIInstall = skipBlenderCLIInstall
    }

    public static func live(blenderPath: String = AppSettings.defaultBlenderPath) -> SetupEnvironment {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        return SetupEnvironment(
            claudeJSONURL: home.appendingPathComponent(".claude.json"),
            skillDestinationDir: home
                .appendingPathComponent(".claude", isDirectory: true)
                .appendingPathComponent("skills", isDirectory: true)
                .appendingPathComponent("shot-review", isDirectory: true),
            blenderUserSupportDir: home
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Application Support", isDirectory: true)
                .appendingPathComponent("Blender", isDirectory: true),
            mcpExecutablePath: defaultMCPExecutablePath(),
            bundledSkillURL: defaultBundledSkillURL(),
            bundledAddonZipURL: defaultBundledAddonZipURL(),
            blenderPath: blenderPath,
            claudeCLISearchPaths: defaultClaudeCLISearchPaths(),
            blenderVersionOverride: nil,
            verifyDelaySeconds: 5.0,
            skipBlenderCLIInstall: false
        )
    }

    public static func defaultMCPExecutablePath() -> String {
        let fm = FileManager.default
        if Bundle.main.bundleURL.pathExtension == "app" {
            let bundled = Bundle.main.bundleURL
                .appendingPathComponent("Contents/MacOS/shotreview-mcp")
                .standardizedFileURL
            if fm.isExecutableFile(atPath: bundled.path) {
                return bundled.path
            }
        }
        return "/Applications/Shot Review.app/Contents/MacOS/shotreview-mcp"
    }

    public static func defaultBundledSkillURL() -> URL? {
        let fm = FileManager.default
        if let res = Bundle.main.resourceURL {
            let bundled = res.appendingPathComponent("Skill/shot-review/SKILL.md")
            if fm.fileExists(atPath: bundled.path) {
                return bundled
            }
        }
        return locateRepoFile(relativePath: "Skill/shot-review/SKILL.md")
    }

    public static func defaultBundledAddonZipURL() -> URL? {
        let fm = FileManager.default
        if let res = Bundle.main.resourceURL {
            let bundled = res.appendingPathComponent("shot_review_bridge.zip")
            if fm.fileExists(atPath: bundled.path) {
                return bundled
            }
        }
        return locateRepoFile(relativePath: "build/shot_review_bridge.zip")
    }

    public static func defaultClaudeCLISearchPaths() -> [String] {
        var candidates: [String] = []
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") where !dir.isEmpty {
                candidates.append(
                    URL(fileURLWithPath: String(dir), isDirectory: true)
                        .appendingPathComponent("claude")
                        .path
                )
            }
        }
        let home = NSHomeDirectory()
        candidates.append("\(home)/.claude/local/claude")
        candidates.append("\(home)/.local/bin/claude")
        return candidates
    }

    private static func locateRepoFile(relativePath: String) -> URL? {
        let fm = FileManager.default
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<8 {
            let candidate = dir.appendingPathComponent(relativePath)
            if fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }
        let cwdCandidate = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent(relativePath)
        return fm.fileExists(atPath: cwdCandidate.path) ? cwdCandidate : nil
    }
}

// MARK: - Claude & Blender Setup Service

public struct ClaudeSetup: Sendable {
    public static let mcpServerName = "shot-review"
    public static let addonDirectoryName = "shot_review_bridge"

    public let env: SetupEnvironment

    public init(env: SetupEnvironment = .live()) {
        self.env = env
    }

    // MARK: - Combined Status

    public func checkAll() -> SetupSnapshot {
        let versionInfo = detectBlenderVersionInfo()
        return SetupSnapshot(
            mcpServer: checkMCPServer(),
            skill: checkSkill(),
            blenderAddon: checkBlenderAddon(detectedMajorMinor: versionInfo?.majorMinor),
            blenderVersion: versionInfo?.majorMinor,
            blenderFullVersion: versionInfo?.full
        )
    }

    // MARK: - 1. MCP Server Registration

    public func expectedMCPSnippetJSON() -> String {
        let entry: [String: Any] = [
            "mcpServers": [
                Self.mcpServerName: [
                    "type": "stdio",
                    "command": env.mcpExecutablePath,
                    "args": [] as [String],
                ] as [String: Any],
            ] as [String: Any],
        ]
        if let data = try? JSONSerialization.data(
            withJSONObject: entry,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ), let str = String(data: data, encoding: .utf8) {
            return str
        }
        return """
        {
          "mcpServers": {
            "shot-review": {
              "type": "stdio",
              "command": "\(env.mcpExecutablePath)",
              "args": []
            }
          }
        }
        """
    }

    public func checkMCPServer() -> SetupCheckStatus {
        let fm = FileManager.default
        let url = env.claudeJSONURL
        guard fm.fileExists(atPath: url.path) else {
            return SetupCheckStatus(
                state: .missing,
                detail: "Not registered yet (\(url.path) does not exist)."
            )
        }

        guard let data = try? Data(contentsOf: url) else {
            return SetupCheckStatus(
                state: .warning,
                detail: "Could not read \(url.path)."
            )
        }

        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return SetupCheckStatus(
                state: .warning,
                detail: "\(url.path) is not a valid JSON object."
            )
        }

        guard let servers = root["mcpServers"] as? [String: Any],
              let entry = servers[Self.mcpServerName] as? [String: Any]
        else {
            return SetupCheckStatus(
                state: .missing,
                detail: "No \"\(Self.mcpServerName)\" entry in \(url.lastPathComponent)."
            )
        }

        let entryType = entry["type"] as? String
        let entryCommand = entry["command"] as? String
        let entryArgs = entry["args"] as? [Any]

        let typeMatches = entryType == "stdio"
        let commandMatches = entryCommand == env.mcpExecutablePath
        let argsMatch = (entryArgs?.isEmpty ?? true)

        if typeMatches && commandMatches && argsMatch {
            return SetupCheckStatus(
                state: .installed,
                detail: "Registered: \(env.mcpExecutablePath)"
            )
        }

        if let entryCommand, entryCommand != env.mcpExecutablePath {
            return SetupCheckStatus(
                state: .needsUpdate,
                detail: "Points to \(entryCommand) instead of \(env.mcpExecutablePath)."
            )
        }

        return SetupCheckStatus(
            state: .needsUpdate,
            detail: "MCP server entry needs update (expected type \"stdio\" with empty args)."
        )
    }

    public func installMCPServer() async -> SetupActionResult {
        let snippet = expectedMCPSnippetJSON()

        // 1. Prefer official `claude` CLI when available (SPEC §11.4). Claude Code owns ~/.claude.json
        //    and rewrites it often, so when the CLI exists we never edit the file ourselves.
        if let claudeCLI = findClaudeCLI() {
            // `claude mcp add` refuses a name that already exists, so remove an old entry first.
            if checkMCPServer().state != .missing {
                _ = runProcess(
                    executable: claudeCLI,
                    arguments: ["mcp", "remove", "--scope", "user", Self.mcpServerName]
                )
            }
            let cliResult = runProcess(
                executable: claudeCLI,
                arguments: ["mcp", "add", "--scope", "user", Self.mcpServerName, "--", env.mcpExecutablePath]
            )
            let checked = checkMCPServer()
            if cliResult.exitCode == 0, checked.state == .installed {
                return SetupActionResult(
                    status: checked,
                    message: "Registered via claude CLI. Start a new Claude chat to pick up the MCP server.",
                    fallbackJSON: nil,
                    backupPath: nil
                )
            }

            let cliError = [cliResult.stderr, cliResult.stdout]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? "exit \(cliResult.exitCode)"
            let warn = SetupCheckStatus(
                state: .warning,
                detail: "claude mcp add failed: \(cliError)"
            )
            return SetupActionResult(
                status: warn,
                message: "The claude CLI could not register the MCP server (\(cliError)). Copy the JSON snippet below into \(env.claudeJSONURL.path) and start a new Claude chat.",
                fallbackJSON: snippet,
                backupPath: nil
            )
        }

        // 2. No claude CLI: direct edit of ~/.claude.json with backup, atomic write, and post-delay verification.
        let fm = FileManager.default
        let targetURL = env.claudeJSONURL
        var backupURL: URL?
        // ~/.claude.json can hold API keys and OAuth state: the backup and the new file are only
        // readable by Duvan (0600, or the original's mode if that is stricter) (S2).
        let privateMode = Self.privateFileMode(forExisting: targetURL)

        if fm.fileExists(atPath: targetURL.path) {
            do {
                let bURL = makeBackupURL(for: targetURL)
                let originalData = try Data(contentsOf: targetURL)
                try AtomicStore.writeAtomic(data: originalData, to: bURL, permissions: privateMode)
                backupURL = bURL
            } catch {
                let warn = SetupCheckStatus(
                    state: .warning,
                    detail: "Failed to back up \(targetURL.path): \(error.localizedDescription)"
                )
                return SetupActionResult(
                    status: warn,
                    message: warn.detail,
                    fallbackJSON: snippet,
                    backupPath: nil
                )
            }
        }

        // Re-read immediately before writing to reduce race window with Claude Code.
        var rootDict: [String: Any]
        if fm.fileExists(atPath: targetURL.path) {
            do {
                let latestData = try Data(contentsOf: targetURL)
                guard let parsed = try JSONSerialization.jsonObject(with: latestData) as? [String: Any] else {
                    let warn = SetupCheckStatus(
                        state: .warning,
                        detail: "\(targetURL.path) does not contain a top-level JSON object."
                    )
                    return SetupActionResult(
                        status: warn,
                        message: "Could not safely merge into \(targetURL.lastPathComponent). Add the snippet manually.",
                        fallbackJSON: snippet,
                        backupPath: backupURL?.path
                    )
                }
                rootDict = parsed
            } catch {
                let warn = SetupCheckStatus(
                    state: .warning,
                    detail: "Failed to parse \(targetURL.path): \(error.localizedDescription)"
                )
                return SetupActionResult(
                    status: warn,
                    message: "Could not parse \(targetURL.lastPathComponent). Add the snippet manually.",
                    fallbackJSON: snippet,
                    backupPath: backupURL?.path
                )
            }
        } else {
            rootDict = [:]
        }

        var mcpServers = (rootDict["mcpServers"] as? [String: Any]) ?? [:]
        mcpServers[Self.mcpServerName] = [
            "type": "stdio",
            "command": env.mcpExecutablePath,
            "args": [] as [String],
        ] as [String: Any]
        rootDict["mcpServers"] = mcpServers

        do {
            var encoded = try JSONSerialization.data(
                withJSONObject: rootDict,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            encoded.append(0x0A) // trailing newline
            try AtomicStore.writeAtomic(data: encoded, to: targetURL, permissions: privateMode)
        } catch {
            let warn = SetupCheckStatus(
                state: .warning,
                detail: "Failed writing \(targetURL.path): \(error.localizedDescription)"
            )
            return SetupActionResult(
                status: warn,
                message: warn.detail,
                fallbackJSON: snippet,
                backupPath: backupURL?.path
            )
        }

        // Wait verifyDelaySeconds (5s in production) and confirm Claude Code did not overwrite our key.
        if env.verifyDelaySeconds > 0 {
            let nanos = UInt64((env.verifyDelaySeconds * 1_000_000_000.0).rounded())
            try? await Task.sleep(nanoseconds: nanos)
        }

        let verified = checkMCPServer()
        if verified.state == .installed {
            return SetupActionResult(
                status: verified,
                message: "MCP server registered and verified. Start a new Claude chat to pick it up.",
                fallbackJSON: nil,
                backupPath: backupURL?.path
            )
        }

        let overwriteStatus = SetupCheckStatus(
            state: .warning,
            detail: "Claude Code overwrote \(targetURL.lastPathComponent) after saving. Add the JSON snippet manually."
        )
        return SetupActionResult(
            status: overwriteStatus,
            message: "Claude Code overwrote \(targetURL.lastPathComponent) during verification. Copy the JSON snippet below into \(targetURL.path) and start a new Claude chat.",
            fallbackJSON: snippet,
            backupPath: backupURL?.path
        )
    }

    private func findClaudeCLI() -> String? {
        let fm = FileManager.default
        for candidate in env.claudeCLISearchPaths {
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    /// `0600`, narrowed further to the existing file's mode when that is stricter (e.g. `0400`).
    static func privateFileMode(forExisting url: URL) -> Int {
        let ownerReadWrite = 0o600
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let existing = (attributes[.posixPermissions] as? NSNumber)?.intValue
        else {
            return ownerReadWrite
        }
        let narrowed = existing & ownerReadWrite
        return narrowed == 0 ? ownerReadWrite : narrowed
    }

    private func makeBackupURL(for targetURL: URL) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let stamp = formatter.string(from: Date())

        let dir = targetURL.deletingLastPathComponent()
        let baseName = targetURL.lastPathComponent
        var candidate = dir.appendingPathComponent("\(baseName).shot-review-backup-\(stamp)")
        var suffix = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(baseName).shot-review-backup-\(stamp)-\(suffix)")
            suffix += 1
        }
        return candidate
    }

    // MARK: - 2. Claude Skill Installation

    public func checkSkill() -> SetupCheckStatus {
        let fm = FileManager.default
        let destFile = env.skillDestinationDir.appendingPathComponent("SKILL.md")

        guard fm.fileExists(atPath: destFile.path) else {
            return SetupCheckStatus(
                state: .missing,
                detail: "Not installed at \(destFile.path)."
            )
        }

        guard let bundledURL = env.bundledSkillURL,
              let bundledData = try? Data(contentsOf: bundledURL)
        else {
            return SetupCheckStatus(
                state: .installed,
                detail: "Installed at \(destFile.path)."
            )
        }

        guard let installedData = try? Data(contentsOf: destFile) else {
            return SetupCheckStatus(
                state: .warning,
                detail: "Could not read installed skill at \(destFile.path)."
            )
        }

        if installedData == bundledData {
            return SetupCheckStatus(
                state: .installed,
                detail: "Installed and up to date (\(destFile.path))."
            )
        }

        return SetupCheckStatus(
            state: .needsUpdate,
            detail: "Installed skill differs from the bundled version."
        )
    }

    public func installSkill() -> SetupActionResult {
        guard let bundledURL = env.bundledSkillURL,
              let data = try? Data(contentsOf: bundledURL)
        else {
            let warn = SetupCheckStatus(
                state: .warning,
                detail: "Bundled SKILL.md was not found inside Shot Review."
            )
            return SetupActionResult(status: warn, message: warn.detail)
        }

        let destFile = env.skillDestinationDir.appendingPathComponent("SKILL.md")
        do {
            try AtomicStore.writeAtomic(data: data, to: destFile)
            let checked = checkSkill()
            return SetupActionResult(
                status: checked,
                message: "Installed shot-review skill to \(destFile.path)."
            )
        } catch {
            let warn = SetupCheckStatus(
                state: .warning,
                detail: "Failed to install skill: \(error.localizedDescription)"
            )
            return SetupActionResult(status: warn, message: warn.detail)
        }
    }

    // MARK: - 3. Blender Add-on Installation

    public struct BlenderVersionInfo: Equatable, Hashable, Sendable {
        public let majorMinor: String
        public let full: String

        public init(majorMinor: String, full: String) {
            self.majorMinor = majorMinor
            self.full = full
        }
    }

    public func detectBlenderVersionInfo() -> BlenderVersionInfo? {
        if let override = env.blenderVersionOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            let majorMinor = Self.extractMajorMinor(from: override) ?? override
            return BlenderVersionInfo(majorMinor: majorMinor, full: override)
        }

        // Fast check 1: Inspect `<Blender.app>/Contents/Resources/<major.minor>`
        let blenderURL = URL(fileURLWithPath: env.blenderPath).standardizedFileURL
        let contentsDir = blenderURL.deletingLastPathComponent().deletingLastPathComponent()
        let resourcesDir = contentsDir.appendingPathComponent("Resources", isDirectory: true)
        var detectedFromResources: String?
        if let items = try? FileManager.default.contentsOfDirectory(
            at: resourcesDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            let versionDirs = items.compactMap { url -> (String, Int, Int)? in
                let name = url.lastPathComponent
                let parts = name.split(separator: ".")
                guard parts.count == 2,
                      let major = Int(parts[0]),
                      let minor = Int(parts[1])
                else {
                    return nil
                }
                return (name, major, minor)
            }
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                return lhs.2 > rhs.2
            }
            detectedFromResources = versionDirs.first?.0
        }

        // Fast check 2: Inspect `<Blender.app>/Contents/Info.plist` for full version string (e.g. 5.2.2)
        let infoPlistURL = contentsDir.appendingPathComponent("Info.plist")
        if let plistData = try? Data(contentsOf: infoPlistURL),
           let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
           let shortVer = plist["CFBundleShortVersionString"] as? String,
           let majorMinor = Self.extractMajorMinor(from: shortVer) {
            return BlenderVersionInfo(majorMinor: detectedFromResources ?? majorMinor, full: shortVer)
        }

        if let detectedFromResources {
            return BlenderVersionInfo(majorMinor: detectedFromResources, full: detectedFromResources)
        }

        // Fallback: Run `<blenderPath> --version` if executable.
        if FileManager.default.isExecutableFile(atPath: env.blenderPath) {
            let res = runProcess(executable: env.blenderPath, arguments: ["--version"])
            if res.exitCode == 0, let parsed = Self.parseBlenderVersionOutput(res.stdout) {
                return parsed
            }
        }

        // Last resort: scan user support directory for existing Blender version folders.
        if let items = try? FileManager.default.contentsOfDirectory(
            at: env.blenderUserSupportDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            let versionDirs = items.compactMap { url -> (String, Int, Int)? in
                let name = url.lastPathComponent
                let parts = name.split(separator: ".")
                guard parts.count == 2,
                      let major = Int(parts[0]),
                      let minor = Int(parts[1])
                else {
                    return nil
                }
                return (name, major, minor)
            }
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                return lhs.2 > rhs.2
            }
            if let best = versionDirs.first?.0 {
                return BlenderVersionInfo(majorMinor: best, full: best)
            }
        }

        return nil
    }

    public func addonDirectory(forMajorMinor majorMinor: String) -> URL {
        env.blenderUserSupportDir
            .appendingPathComponent(majorMinor, isDirectory: true)
            .appendingPathComponent("extensions", isDirectory: true)
            .appendingPathComponent("user_default", isDirectory: true)
            .appendingPathComponent(Self.addonDirectoryName, isDirectory: true)
    }

    public func checkBlenderAddon(detectedMajorMinor: String? = nil) -> SetupCheckStatus {
        let majorMinor = detectedMajorMinor ?? detectBlenderVersionInfo()?.majorMinor ?? "5.2"
        let addonDir = addonDirectory(forMajorMinor: majorMinor)
        let initFile = addonDir.appendingPathComponent("__init__.py")
        let manifestFile = addonDir.appendingPathComponent("blender_manifest.toml")
        let fm = FileManager.default

        let hasInit = fm.fileExists(atPath: initFile.path)
        let hasManifest = fm.fileExists(atPath: manifestFile.path)

        if hasInit && hasManifest {
            let installedVersion = Self.manifestVersion(at: manifestFile)
            // Only an older add-on needs an update; a newer one is never "updated" to an older one (B16).
            if let installedVersion,
               Self.compareVersions(installedVersion, ShotReviewInfo.bridgeVersion) == .orderedAscending {
                return SetupCheckStatus(
                    state: .needsUpdate,
                    detail: "Version \(installedVersion) is installed; this app needs \(ShotReviewInfo.bridgeVersion). Reinstall, then restart Blender."
                )
            }
            return SetupCheckStatus(
                state: .installed,
                detail: "Installed for Blender \(majorMinor) (\(addonDir.path))."
            )
        }

        if hasInit || hasManifest {
            return SetupCheckStatus(
                state: .needsUpdate,
                detail: "Incomplete installation for Blender \(majorMinor); reinstall recommended."
            )
        }

        return SetupCheckStatus(
            state: .missing,
            detail: "Not installed for Blender \(majorMinor)."
        )
    }

    /// The top-level `version = "x.y.z"` line of an extension's `blender_manifest.toml`.
    /// Handles CRLF line endings, `# comments`, single or double quotes, and stops at the first
    /// `[table]` (a `version` key there belongs to something else).
    public static func manifestVersion(at url: URL) -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return manifestVersion(fromTOML: text)
    }

    public static func manifestVersion(fromTOML text: String) -> String? {
        for rawLine in text.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("[") { break }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            guard key == "version" else { continue }
            line = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)

            let value: String
            if let quote = line.first, quote == "\"" || quote == "'" {
                // A quoted string: everything up to the closing quote (a '#' inside is kept).
                let rest = line.dropFirst()
                guard let close = rest.firstIndex(of: quote) else { return nil }
                value = String(rest[..<close])
            } else {
                // Unquoted (not valid TOML, but be lenient): cut at a comment.
                value = String(line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    /// Compares dotted versions numerically (`1.10.0` > `1.9.2`, `1.2` == `1.2.0`). A pre-release
    /// or build suffix (`1.2.0-beta`, `1.2.0+3`) is ignored on each part.
    public static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        func parts(_ version: String) -> [Int] {
            let core = version.trimmingCharacters(in: .whitespaces)
                .split(whereSeparator: { $0 == "-" || $0 == "+" }).first.map(String.init) ?? ""
            return core.split(separator: ".").map { component in
                Int(component.prefix(while: \.isNumber)) ?? 0
            }
        }
        let a = parts(lhs)
        let b = parts(rhs)
        for idx in 0..<max(a.count, b.count) {
            let x = idx < a.count ? a[idx] : 0
            let y = idx < b.count ? b[idx] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    public func installBlenderAddon() async -> SetupActionResult {
        guard let zipURL = env.bundledAddonZipURL,
              FileManager.default.fileExists(atPath: zipURL.path)
        else {
            let warn = SetupCheckStatus(
                state: .warning,
                detail: "Bundled shot_review_bridge.zip was not found."
            )
            return SetupActionResult(status: warn, message: warn.detail)
        }

        let majorMinor = detectBlenderVersionInfo()?.majorMinor ?? "5.2"

        // 1. Try Blender's built-in extension CLI first (SPEC §12).
        if !env.skipBlenderCLIInstall && FileManager.default.isExecutableFile(atPath: env.blenderPath) {
            let cliRes = runProcess(
                executable: env.blenderPath,
                arguments: [
                    "--command", "extension", "install-file",
                    "-r", "user_default",
                    "-e", zipURL.path,
                ]
            )
            if cliRes.exitCode == 0 {
                let checked = checkBlenderAddon(detectedMajorMinor: majorMinor)
                if checked.state == .installed {
                    return SetupActionResult(
                        status: checked,
                        message: "Installed and enabled Shot Review Bridge for Blender \(majorMinor). Restart Blender if it is already open."
                    )
                }
            }
        }

        // 2. Fallback: extract zip directly with /usr/bin/ditto -xk into user_default/shot_review_bridge/.
        let addonDir = addonDirectory(forMajorMinor: majorMinor)
        do {
            try FileManager.default.createDirectory(at: addonDir, withIntermediateDirectories: true)
        } catch {
            let warn = SetupCheckStatus(
                state: .warning,
                detail: "Could not create extension directory: \(error.localizedDescription)"
            )
            return SetupActionResult(status: warn, message: warn.detail)
        }

        let dittoRes = runProcess(
            executable: "/usr/bin/ditto",
            arguments: ["-xk", zipURL.path, addonDir.path]
        )

        if dittoRes.exitCode != 0 {
            let errText = dittoRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let warn = SetupCheckStatus(
                state: .warning,
                detail: "Failed to unpack extension archive: \(errText.isEmpty ? "exit \(dittoRes.exitCode)" : errText)"
            )
            return SetupActionResult(status: warn, message: warn.detail)
        }

        let checked = checkBlenderAddon(detectedMajorMinor: majorMinor)
        if checked.state == .installed {
            return SetupActionResult(
                status: checked,
                message: "Installed Shot Review Bridge for Blender \(majorMinor). Restart Blender or enable \"Shot Review Bridge\" in Preferences → Get Extensions."
            )
        }

        return SetupActionResult(
            status: checked,
            message: "Unpacked archive, but expected extension files were not found in \(addonDir.path)."
        )
    }

    // MARK: - Helpers

    public static func parseBlenderVersionOutput(_ output: String) -> BlenderVersionInfo? {
        guard let regex = try? NSRegularExpression(pattern: #"Blender\s+(\d+\.\d+(?:\.\d+)?)"#) else {
            return nil
        }
        let range = NSRange(output.startIndex..<output.endIndex, in: output)
        guard let match = regex.firstMatch(in: output, range: range),
              match.numberOfRanges >= 2,
              let fullRange = Range(match.range(at: 1), in: output)
        else {
            return nil
        }
        let full = String(output[fullRange])
        guard let majorMinor = extractMajorMinor(from: full) else { return nil }
        return BlenderVersionInfo(majorMinor: majorMinor, full: full)
    }

    public static func extractMajorMinor(from version: String) -> String? {
        let parts = version.split(separator: ".")
        guard parts.count >= 2,
              Int(parts[0]) != nil,
              Int(parts[1]) != nil
        else {
            return nil
        }
        return "\(parts[0]).\(parts[1])"
    }

    /// Runs a setup command, blocking until it ends or `timeoutSeconds` pass. A command that can't
    /// be started comes back as exit code -1 with the reason in `stderr`.
    private func runProcess(
        executable: String,
        arguments: [String],
        timeoutSeconds: TimeInterval = 120
    ) -> ProcessRunner.Output {
        do {
            return try ProcessRunner.runBlocking(executable: executable, arguments: arguments, timeout: timeoutSeconds)
        } catch {
            return ProcessRunner.Output(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }
    }
}
