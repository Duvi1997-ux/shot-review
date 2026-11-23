import Foundation
import ShotReviewCore
import Testing

// MARK: - Helpers

private struct M8StubDetector: ShotDetecting {
    let info: DetectedFilmInfo
    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo { info }
}

/// Watches `file`'s folder and, the first time `file` contains `savedMarker`, writes `originalBytes`
/// back over it (like Claude Code rewriting ~/.claude.json). Runs on its own dispatch queue.
private final class ClobberAfterSave: @unchecked Sendable {
    private let source: DispatchSourceFileSystemObject
    private let lock = NSLock()
    private var clobbered = false

    var didClobber: Bool { lock.withLock { clobbered } }

    init(file: URL, savedMarker: String, originalBytes: Data) throws {
        let folderFD = open(file.deletingLastPathComponent().path, O_EVTONLY)
        guard folderFD >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // An atomic save is a rename into the folder, which is a write on the folder itself.
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: folderFD, eventMask: .write, queue: DispatchQueue(label: "m8-clobber-after-save")
        )
        source.setEventHandler { [self] in
            guard !didClobber,
                  let text = try? String(contentsOf: file, encoding: .utf8),
                  text.contains(savedMarker) else { return }
            try? originalBytes.write(to: file, options: .atomic)
            lock.withLock { clobbered = true }
        }
        source.setCancelHandler { close(folderFD) }
        source.resume()
    }

    func cancel() { source.cancel() }
}

private func makeTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

// MARK: - ClaudeSetup Tests

@Test("ClaudeSetup installMCPServer backs up ~/.claude.json, preserves unrelated keys, writes shot-review, and verifies")
func testInstallMCPServerPreservesUnrelatedKeys() async throws {
    let tmp = try makeTempDir("shotreview-m8-mcp")
    defer { try? FileManager.default.removeItem(at: tmp) }

    let claudeJSON = tmp.appendingPathComponent(".claude.json")
    let initialRoot: [String: Any] = [
        "numStartups": 42,
        "theme": "dark",
        "projects": ["/Users/duvan/demo": ["allowedTools": ["Bash"]]],
        "mcpServers": [
            "videohub": [
                "type": "stdio",
                "command": "/Users/duvan/Applications/VideoHub/videohub-mcp",
                "args": [] as [String],
            ],
        ],
    ]
    let initialData = try JSONSerialization.data(withJSONObject: initialRoot, options: [.prettyPrinted, .sortedKeys])
    try initialData.write(to: claudeJSON)

    let expectedMCPPath = "/Applications/Shot Review.app/Contents/MacOS/shotreview-mcp"
    let env = SetupEnvironment(
        claudeJSONURL: claudeJSON,
        skillDestinationDir: tmp.appendingPathComponent("skills/shot-review", isDirectory: true),
        blenderUserSupportDir: tmp.appendingPathComponent("Blender", isDirectory: true),
        mcpExecutablePath: expectedMCPPath,
        bundledSkillURL: SetupEnvironment.defaultBundledSkillURL(),
        bundledAddonZipURL: SetupEnvironment.defaultBundledAddonZipURL(),
        blenderPath: "/nonexistent/Blender",
        claudeCLISearchPaths: [],
        blenderVersionOverride: "5.2",
        verifyDelaySeconds: 0.05,
        skipBlenderCLIInstall: true
    )

    let setup = ClaudeSetup(env: env)
    #expect(setup.checkMCPServer().state == .missing)

    let result = await setup.installMCPServer()
    #expect(result.status.state == .installed)
    #expect(result.fallbackJSON == nil)
    #expect(result.backupPath != nil)
    #expect(setup.checkMCPServer().state == .installed)

    // Verify timestamped backup exists and matches original content.
    let backupPath = try #require(result.backupPath)
    #expect(URL(fileURLWithPath: backupPath).lastPathComponent.hasPrefix(".claude.json.shot-review-backup-"))
    let backupData = try Data(contentsOf: URL(fileURLWithPath: backupPath))
    #expect(backupData == initialData)

    // Verify updated JSON preserves all unrelated keys and writes exact shot-review entry.
    let updatedData = try Data(contentsOf: claudeJSON)
    let updatedRoot = try #require(try JSONSerialization.jsonObject(with: updatedData) as? [String: Any])
    #expect(updatedRoot["numStartups"] as? Int == 42)
    #expect(updatedRoot["theme"] as? String == "dark")
    #expect((updatedRoot["projects"] as? [String: Any])?["/Users/duvan/demo"] != nil)

    let servers = try #require(updatedRoot["mcpServers"] as? [String: Any])
    let videohub = try #require(servers["videohub"] as? [String: Any])
    #expect(videohub["command"] as? String == "/Users/duvan/Applications/VideoHub/videohub-mcp")

    let shotReview = try #require(servers["shot-review"] as? [String: Any])
    #expect(shotReview["type"] as? String == "stdio")
    #expect(shotReview["command"] as? String == expectedMCPPath)
    #expect((shotReview["args"] as? [Any])?.isEmpty == true)
}

@Test("ClaudeSetup installMCPServer returns fallback JSON if Claude Code overwrites ~/.claude.json during verify window")
func testInstallMCPServerDetectsOverwriteConflict() async throws {
    let tmp = try makeTempDir("shotreview-m8-mcp-conflict")
    defer { try? FileManager.default.removeItem(at: tmp) }

    let claudeJSON = tmp.appendingPathComponent(".claude.json")
    let originalBytes = Data("{\"mcpServers\":{\"videohub\":{\"type\":\"stdio\",\"command\":\"/bin/vh\",\"args\":[]}}}\n".utf8)
    try originalBytes.write(to: claudeJSON)

    let expectedMCPPath = "/Applications/Shot Review.app/Contents/MacOS/shotreview-mcp"
    let env = SetupEnvironment(
        claudeJSONURL: claudeJSON,
        skillDestinationDir: tmp.appendingPathComponent("skills/shot-review", isDirectory: true),
        blenderUserSupportDir: tmp.appendingPathComponent("Blender", isDirectory: true),
        mcpExecutablePath: expectedMCPPath,
        bundledSkillURL: nil,
        bundledAddonZipURL: nil,
        blenderPath: "/nonexistent/Blender",
        claudeCLISearchPaths: [],
        blenderVersionOverride: "5.2",
        verifyDelaySeconds: 0.25,
        skipBlenderCLIInstall: true
    )

    let setup = ClaudeSetup(env: env)

    // Simulate Claude Code overwriting ~/.claude.json mid-verification: as soon as Shot Review's save
    // lands, put the original bytes back. This is driven by the save itself on a dispatch queue, not by a
    // Task.sleep: parallel tests can keep the Swift concurrency pool busy for hundreds of milliseconds,
    // so a sleeping task could wake after the 0.25 s verify window and the test would flake.
    let clobber = try ClobberAfterSave(file: claudeJSON, savedMarker: "\"shot-review\"", originalBytes: originalBytes)
    defer { clobber.cancel() }

    let result = await setup.installMCPServer()

    #expect(clobber.didClobber)
    #expect(result.status.state == .warning)
    let fallback = try #require(result.fallbackJSON)
    #expect(fallback.contains("\"shot-review\""))
    #expect(fallback.contains(expectedMCPPath))
}

@Test("ClaudeSetup installSkill installs bundled SKILL.md and detects drift")
func testInstallSkillAndDetectUpdate() throws {
    let tmp = try makeTempDir("shotreview-m8-skill")
    defer { try? FileManager.default.removeItem(at: tmp) }

    let bundledSkill = try #require(SetupEnvironment.defaultBundledSkillURL())
    let destDir = tmp.appendingPathComponent("skills/shot-review", isDirectory: true)
    let env = SetupEnvironment(
        claudeJSONURL: tmp.appendingPathComponent(".claude.json"),
        skillDestinationDir: destDir,
        blenderUserSupportDir: tmp.appendingPathComponent("Blender", isDirectory: true),
        mcpExecutablePath: "/Applications/Shot Review.app/Contents/MacOS/shotreview-mcp",
        bundledSkillURL: bundledSkill,
        bundledAddonZipURL: nil,
        claudeCLISearchPaths: [],
        blenderVersionOverride: "5.2",
        verifyDelaySeconds: 0.01,
        skipBlenderCLIInstall: true
    )

    let setup = ClaudeSetup(env: env)
    #expect(setup.checkSkill().state == .missing)

    let installResult = setup.installSkill()
    #expect(installResult.status.state == .installed)
    #expect(setup.checkSkill().state == .installed)

    let installedFile = destDir.appendingPathComponent("SKILL.md")
    let installedBytes = try Data(contentsOf: installedFile)
    let bundledBytes = try Data(contentsOf: bundledSkill)
    #expect(installedBytes == bundledBytes)

    // Mutate installed skill -> should report needsUpdate.
    try Data("outdated skill".utf8).write(to: installedFile)
    #expect(setup.checkSkill().state == .needsUpdate)

    // Re-install restores exact match.
    let updateResult = setup.installSkill()
    #expect(updateResult.status.state == .installed)
}

@Test("ClaudeSetup installBlenderAddon fallback unzips real shot_review_bridge.zip cleanly")
func testInstallBlenderAddonFallbackUnzipsRealArchive() async throws {
    let tmp = try makeTempDir("shotreview-m8-addon")
    defer { try? FileManager.default.removeItem(at: tmp) }

    let zipURL = try #require(SetupEnvironment.defaultBundledAddonZipURL())
    let blenderSupport = tmp.appendingPathComponent("BlenderSupport", isDirectory: true)

    let env = SetupEnvironment(
        claudeJSONURL: tmp.appendingPathComponent(".claude.json"),
        skillDestinationDir: tmp.appendingPathComponent("skills/shot-review", isDirectory: true),
        blenderUserSupportDir: blenderSupport,
        mcpExecutablePath: "/Applications/Shot Review.app/Contents/MacOS/shotreview-mcp",
        bundledSkillURL: nil,
        bundledAddonZipURL: zipURL,
        blenderPath: "/nonexistent/Blender",
        claudeCLISearchPaths: [],
        blenderVersionOverride: "5.2",
        verifyDelaySeconds: 0.01,
        skipBlenderCLIInstall: true
    )

    let setup = ClaudeSetup(env: env)
    #expect(setup.checkBlenderAddon().state == .missing)

    let result = await setup.installBlenderAddon()
    #expect(result.status.state == .installed)
    #expect(setup.checkBlenderAddon().state == .installed)

    let addonDir = setup.addonDirectory(forMajorMinor: "5.2")
    let initFile = addonDir.appendingPathComponent("__init__.py")
    let manifestFile = addonDir.appendingPathComponent("blender_manifest.toml")
    #expect(FileManager.default.fileExists(atPath: initFile.path))
    #expect(FileManager.default.fileExists(atPath: manifestFile.path))
    let manifestText = try String(contentsOf: manifestFile, encoding: .utf8)
    #expect(manifestText.contains("shot_review_bridge"))
}

// MARK: - CleanupManager Tests

@Test("CleanupManager flags old snapshots and superseded revisions while protecting active revisions and open note madeOnRev")
func testCleanupManagerSafetyRulesAndExecution() throws {
    let tmp = try makeTempDir("shotreview-m8-cleanup")
    defer { try? FileManager.default.removeItem(at: tmp) }

    let fm = FileManager.default
    let filmFolder = tmp.appendingPathComponent("FilmProject", isDirectory: true)
    try fm.createDirectory(at: filmFolder, withIntermediateDirectories: true)

    let mainBlend = filmFolder.appendingPathComponent("HeroFilm.blend")
    try Data(repeating: 0x42, count: 1024).write(to: mainBlend)

    let rendersDir = filmFolder.appendingPathComponent("renders", isDirectory: true)
    try fm.createDirectory(at: rendersDir, withIntermediateDirectories: true)
    let deliveredMov = rendersDir.appendingPathComponent("HeroFilm_film_v001.mov")
    try Data(repeating: 0x55, count: 4096).write(to: deliveredMov)

    let shot1 = Shot(
        id: UUID(),
        name: "sh010",
        order: 0,
        blendFile: "HeroFilm.blend",
        scene: "Scene",
        camera: "Cam1",
        frameStart: 1,
        frameEnd: 24,
        enabled: true,
        previewRev: 4,
        finalRev: 2,
        dirtyPreview: false,
        dirtyFinal: false
    )
    let film = Film(
        name: "HeroFilm",
        mainBlendPath: mainBlend.path,
        folder: filmFolder.path,
        revision: 4,
        shots: [shot1]
    )

    // Save core JSON metadata files (must NEVER be touched).
    let store = FilmStore(paths: AppPaths(appSupportDir: tmp.appendingPathComponent("AppSupport", isDirectory: true)))
    try store.saveFilm(film)

    let openFixedNote = Note(
        shotId: shot1.id,
        blendFrame: 10,
        filmFrame: 9,
        text: "Check rim highlight",
        status: .fixed,
        madeOnRev: 2
    )
    let approvedNote = Note(
        shotId: shot1.id,
        blendFrame: 12,
        filmFrame: 11,
        text: "Old approved note",
        status: .approved,
        madeOnRev: 3
    )
    let notes = [openFixedNote, approvedNote]
    try store.saveNotes(notes, mainBlendPath: film.mainBlendPath)
    try store.saveChannel(ChannelState(), mainBlendPath: film.mainBlendPath)

    // Create 5 snapshots: 1.blend..5.blend (keep 3, 4, 5; reclaim 1, 2).
    let snapsDir = AppPaths.snapshotsDir(forMainBlendPath: film.mainBlendPath)
    try fm.createDirectory(at: snapsDir, withIntermediateDirectories: true)
    for rev in 1...5 {
        let snap = AppPaths.snapshotURL(forMainBlendPath: film.mainBlendPath, revision: rev)
        try Data(repeating: UInt8(rev), count: 2048).write(to: snap)
    }

    // Create preview revisions 1, 2, 3, 4 for shot1:
    // - rev 1: superseded, no note -> reclaimable
    // - rev 2: referenced by open `.fixed` note `madeOnRev` -> PROTECTED
    // - rev 3: referenced ONLY by `.approved` note -> reclaimable
    // - rev 4: current `shot1.previewRev` -> PROTECTED
    for rev in 1...4 {
        let dir = AppPaths.shotFramesDir(forMainBlendPath: film.mainBlendPath, shotId: shot1.id, kind: .preview, revision: rev)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(repeating: 0xAA, count: 1500).write(to: dir.appendingPathComponent("0001.png"))
    }

    // Create final revisions 1, 2 for shot1:
    // - rev 1: superseded -> reclaimable
    // - rev 2: current `shot1.finalRev` -> PROTECTED
    for rev in 1...2 {
        let dir = AppPaths.shotFramesDir(forMainBlendPath: film.mainBlendPath, shotId: shot1.id, kind: .final, revision: rev)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(repeating: 0xBB, count: 3000).write(to: dir.appendingPathComponent("0001.png"))
    }

    let manager = CleanupManager()
    let report = manager.analyze(film: film, notes: notes)

    #expect(report.filmId == film.id)
    #expect(report.totalBytes > report.reclaimableBytes)
    #expect(report.reclaimableItems.count == 5) // snaps 1,2 + previews 1,3 + final 1

    let reclaimablePaths = Set(report.reclaimableItems.map { $0.url.standardizedFileURL.path })
    #expect(reclaimablePaths.contains(AppPaths.snapshotURL(forMainBlendPath: film.mainBlendPath, revision: 1).standardizedFileURL.path))
    #expect(reclaimablePaths.contains(AppPaths.snapshotURL(forMainBlendPath: film.mainBlendPath, revision: 2).standardizedFileURL.path))
    #expect(reclaimablePaths.contains(AppPaths.shotFramesDir(forMainBlendPath: film.mainBlendPath, shotId: shot1.id, kind: .preview, revision: 1).standardizedFileURL.path))
    #expect(reclaimablePaths.contains(AppPaths.shotFramesDir(forMainBlendPath: film.mainBlendPath, shotId: shot1.id, kind: .preview, revision: 3).standardizedFileURL.path))
    #expect(reclaimablePaths.contains(AppPaths.shotFramesDir(forMainBlendPath: film.mainBlendPath, shotId: shot1.id, kind: .final, revision: 1).standardizedFileURL.path))

    // Protected items MUST NOT appear in reclaimable list.
    #expect(!reclaimablePaths.contains(AppPaths.snapshotURL(forMainBlendPath: film.mainBlendPath, revision: 3).standardizedFileURL.path))
    #expect(!reclaimablePaths.contains(AppPaths.snapshotURL(forMainBlendPath: film.mainBlendPath, revision: 4).standardizedFileURL.path))
    #expect(!reclaimablePaths.contains(AppPaths.snapshotURL(forMainBlendPath: film.mainBlendPath, revision: 5).standardizedFileURL.path))
    #expect(!reclaimablePaths.contains(AppPaths.shotFramesDir(forMainBlendPath: film.mainBlendPath, shotId: shot1.id, kind: .preview, revision: 2).standardizedFileURL.path))
    #expect(!reclaimablePaths.contains(AppPaths.shotFramesDir(forMainBlendPath: film.mainBlendPath, shotId: shot1.id, kind: .preview, revision: 4).standardizedFileURL.path))
    #expect(!reclaimablePaths.contains(AppPaths.shotFramesDir(forMainBlendPath: film.mainBlendPath, shotId: shot1.id, kind: .final, revision: 2).standardizedFileURL.path))

    // Execute cleanup into an isolated mock Trash directory (verifying non-destructive move behavior).
    let mockTrash = tmp.appendingPathComponent("MockTrash", isDirectory: true)
    try fm.createDirectory(at: mockTrash, withIntermediateDirectories: true)

    let cleanupResult = manager.executeCleanup(items: report.reclaimableItems) { url in
        let dest = mockTrash.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
        try fm.moveItem(at: url, to: dest)
    }

    #expect(cleanupResult.trashedCount == 5)
    #expect(cleanupResult.failures.isEmpty)
    #expect(cleanupResult.reclaimedBytes == report.reclaimableBytes)

    // Verify all protected files & metadata survived completely untouched.
    #expect(fm.fileExists(atPath: mainBlend.path))
    #expect(fm.fileExists(atPath: deliveredMov.path))
    #expect(fm.fileExists(atPath: AppPaths.filmJSONURL(forMainBlendPath: film.mainBlendPath).path))
    #expect(fm.fileExists(atPath: AppPaths.notesJSONURL(forMainBlendPath: film.mainBlendPath).path))
    #expect(fm.fileExists(atPath: AppPaths.channelJSONURL(forMainBlendPath: film.mainBlendPath).path))
    #expect(fm.fileExists(atPath: AppPaths.snapshotURL(forMainBlendPath: film.mainBlendPath, revision: 3).path))
    #expect(fm.fileExists(atPath: AppPaths.shotFramesDir(forMainBlendPath: film.mainBlendPath, shotId: shot1.id, kind: .preview, revision: 2).path))
    #expect(fm.fileExists(atPath: AppPaths.shotFramesDir(forMainBlendPath: film.mainBlendPath, shotId: shot1.id, kind: .preview, revision: 4).path))
    #expect(fm.fileExists(atPath: AppPaths.shotFramesDir(forMainBlendPath: film.mainBlendPath, shotId: shot1.id, kind: .final, revision: 2).path))

    // Re-analyzing after cleanup should report zero reclaimable items.
    let afterReport = manager.analyze(film: film, notes: notes)
    #expect(afterReport.reclaimableItems.isEmpty)
    #expect(afterReport.reclaimableBytes == 0)
}

// MARK: - Film Relink Tests

@Test("HubService relinkFilm updates mainBlendPath, films.json, and film.json while preserving shot UUIDs and notes")
func testRelinkFilmPreservesShotsAndNotes() async throws {
    let tmp = try makeTempDir("shotreview-m8-relink")
    defer { try? FileManager.default.removeItem(at: tmp) }

    let fm = FileManager.default
    let appSupport = tmp.appendingPathComponent("AppSupport", isDirectory: true)
    let oldFolder = tmp.appendingPathComponent("OldLocation", isDirectory: true)
    let newFolder = tmp.appendingPathComponent("NewLocation", isDirectory: true)
    try fm.createDirectory(at: oldFolder, withIntermediateDirectories: true)
    try fm.createDirectory(at: newFolder, withIntermediateDirectories: true)

    let oldBlend = oldFolder.appendingPathComponent("OldProductAd.blend")
    try Data("BLENDER-stub".utf8).write(to: oldBlend)

    let detected = DetectedFilmInfo(
        blendFile: oldBlend.path,
        fps: 24,
        fpsBase: 1.001,
        resolutionWidth: 1920,
        resolutionHeight: 1080,
        strategy: "camera_markers",
        shots: [
            DetectedShot(name: "sh010", scene: "Scene", camera: "Cam1", frameStart: 1, frameEnd: 48),
            DetectedShot(name: "sh020", scene: "Scene", camera: "Cam2", frameStart: 49, frameEnd: 96),
        ]
    )

    let paths = AppPaths(appSupportDir: appSupport)
    let hub = HubService(paths: paths, detector: M8StubDetector(info: detected))
    await hub.loadStateWithoutHTTP(startRenderProcessing: false)

    let opened = try await hub.openFilm(at: oldBlend.path, focusUI: false)
    let sh010Id = try #require(opened.shots.first?.id)
    let originalShotIds = opened.shots.map(\.id)

    let createdNote = try await hub.createNote(
        filmId: opened.id,
        shotId: sh010Id,
        blendFrame: 12,
        filmFrame: 11,
        text: "Keep this note after relink"
    )

    // Seed a preview PNG in the old `.shotreview/OldProductAd/` directory to verify migration.
    let oldFrameURL = AppPaths.shotFramePNGURL(
        forMainBlendPath: oldBlend.path,
        shotId: sh010Id,
        kind: .preview,
        revision: 1,
        blendFrame: 12
    )
    try fm.createDirectory(at: oldFrameURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: oldFrameURL)

    // Simulate user moving & renaming the .blend file in Finder.
    let newBlend = newFolder.appendingPathComponent("RenamedProductAd.blend")
    try fm.moveItem(at: oldBlend, to: newBlend)

    let relinked = try await hub.relinkFilm(filmId: opened.id, newBlendPath: newBlend.path)

    #expect(relinked.id == opened.id)
    #expect(relinked.name == "RenamedProductAd")
    #expect(relinked.mainBlendPath == newBlend.standardizedFileURL.path)
    #expect(relinked.folder == newFolder.standardizedFileURL.path)
    #expect(relinked.shots.map(\.id) == originalShotIds)
    #expect(relinked.shots.allSatisfy { $0.blendFile == "RenamedProductAd.blend" })

    // Verify notes in memory and persisted on disk at new location.
    let memoryNotes = await hub.getNotes(filmId: relinked.id)
    #expect(memoryNotes.count == 1)
    #expect(memoryNotes.first?.id == createdNote.id)

    let store = FilmStore(paths: paths)
    let diskFilm = try #require(try store.loadFilm(mainBlendPath: relinked.mainBlendPath))
    #expect(diskFilm.mainBlendPath == relinked.mainBlendPath)
    #expect(diskFilm.shots.map(\.id) == originalShotIds)

    let diskNotes = store.loadNotes(mainBlendPath: relinked.mainBlendPath)
    #expect(diskNotes.count == 1)
    #expect(diskNotes.first?.text == "Keep this note after relink")

    let library = store.loadFilmLibrary()
    #expect(library.count == 1)
    #expect(library.first?.mainBlendPath == relinked.mainBlendPath)
    #expect(library.first?.name == "RenamedProductAd")

    // Verify preview frame migrated into `.shotreview/RenamedProductAd/`.
    let migratedFrameURL = AppPaths.shotFramePNGURL(
        forMainBlendPath: relinked.mainBlendPath,
        shotId: sh010Id,
        kind: .preview,
        revision: 1,
        blendFrame: 12
    )
    #expect(fm.fileExists(atPath: migratedFrameURL.path))
}
