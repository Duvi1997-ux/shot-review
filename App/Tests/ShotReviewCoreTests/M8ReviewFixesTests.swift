import Foundation
import ShotReviewCore
import Testing

// Regression tests for the M8 code-review fixes: cleanup protecting unfinished renders,
// safe film relink, and the claude CLI path of MCP registration.

private struct FixesStubDetector: ShotDetecting {
    let info: DetectedFilmInfo
    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo { info }
}

private func makeFixesTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func stubDetected(_ blendPath: String) -> DetectedFilmInfo {
    DetectedFilmInfo(
        blendFile: blendPath,
        fps: 24,
        fpsBase: 1,
        resolutionWidth: 1920,
        resolutionHeight: 1080,
        strategy: "camera_markers",
        shots: [
            DetectedShot(name: "sh010", scene: "Scene", camera: "Cam1", frameStart: 1, frameEnd: 48),
        ]
    )
}

// MARK: - Cleanup

@Test("CleanupManager protects revisions and snapshots of unfinished render jobs")
func testCleanupProtectsUnfinishedJobs() throws {
    let tmp = try makeFixesTempDir("shotreview-fix-cleanup")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let fm = FileManager.default

    let mainBlend = tmp.appendingPathComponent("Film.blend")
    try Data("BLENDER-stub".utf8).write(to: mainBlend)

    let shot = Shot(
        id: UUID(),
        name: "sh010",
        order: 0,
        blendFile: "Film.blend",
        scene: "Scene",
        camera: "Cam1",
        frameStart: 1,
        frameEnd: 24,
        enabled: true,
        previewRev: 4,
        finalRev: 2,
        dirtyPreview: true,
        dirtyFinal: true
    )
    let film = Film(name: "Film", mainBlendPath: mainBlend.path, folder: tmp.path, revision: 6, shots: [shot])

    for rev in 1...6 {
        let dir = AppPaths.shotFramesDir(forMainBlendPath: mainBlend.path, shotId: shot.id, kind: .preview, revision: rev)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 64).write(to: dir.appendingPathComponent("f1.png"))
    }
    for rev in 1...3 {
        let dir = AppPaths.shotFramesDir(forMainBlendPath: mainBlend.path, shotId: shot.id, kind: .final, revision: rev)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 64).write(to: dir.appendingPathComponent("f1.png"))
    }
    let snapshotsDir = AppPaths.snapshotsDir(forMainBlendPath: mainBlend.path)
    try fm.createDirectory(at: snapshotsDir, withIntermediateDirectories: true)
    for rev in 1...5 {
        try Data(repeating: 2, count: 64).write(to: AppPaths.snapshotURL(forMainBlendPath: mainBlend.path, revision: rev))
    }

    let jobs = [
        // Running preview into rev 6, reading the old snapshot 1.blend.
        RenderJob(
            filmId: film.id, shotId: shot.id, shotName: "sh010", kind: .preview, revision: 6,
            status: .running, totalFrames: 24,
            snapshotPath: AppPaths.snapshotURL(forMainBlendPath: mainBlend.path, revision: 1).path
        ),
        // Cancelled preview of an older revision than the current one: superseded, not protected.
        RenderJob(filmId: film.id, shotId: shot.id, shotName: "sh010", kind: .preview, revision: 2, status: .cancelled, totalFrames: 24),
        // Paused final waiting to resume rev 3 (current finalRev is 2).
        RenderJob(filmId: film.id, shotId: shot.id, shotName: "sh010", kind: .final, revision: 3, status: .paused, totalFrames: 24),
    ]

    let report = CleanupManager().analyze(film: film, notes: [], jobs: jobs)
    let names = Set(report.reclaimableItems.map(\.description))

    #expect(names.contains("Old preview: sh010 rev 1"))
    #expect(names.contains("Old preview: sh010 rev 2"))
    #expect(names.contains("Old preview: sh010 rev 3"))
    #expect(names.contains("Old preview: sh010 rev 5"))
    #expect(!names.contains("Old preview: sh010 rev 4"), "current preview must be protected")
    #expect(!names.contains("Old preview: sh010 rev 6"), "running render folder must be protected")

    #expect(names.contains("Old final: sh010 rev 1"))
    #expect(!names.contains("Old final: sh010 rev 2"))
    #expect(!names.contains("Old final: sh010 rev 3"), "paused final keeps its frames for resume")

    #expect(names.contains("Old snapshot 2.blend"))
    #expect(!names.contains("Old snapshot 1.blend"), "snapshot used by a running job must be protected")
}

// MARK: - Relink

@Test("relinkFilm keeps extra .blend shots pointing at files that stayed in the old folder")
func testRelinkRebasesExtraBlendPaths() async throws {
    let tmp = try makeFixesTempDir("shotreview-fix-relink-extras")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let fm = FileManager.default

    let oldFolder = tmp.appendingPathComponent("Old", isDirectory: true)
    let newFolder = tmp.appendingPathComponent("New", isDirectory: true)
    try fm.createDirectory(at: oldFolder.appendingPathComponent("sets"), withIntermediateDirectories: true)
    try fm.createDirectory(at: newFolder, withIntermediateDirectories: true)

    let oldBlend = oldFolder.appendingPathComponent("Film.blend")
    let kitchen = oldFolder.appendingPathComponent("sets/Kitchen.blend")
    try Data("BLENDER-stub".utf8).write(to: oldBlend)
    try Data("BLENDER-stub".utf8).write(to: kitchen)

    let hub = HubService(
        paths: AppPaths(appSupportDir: tmp.appendingPathComponent("AppSupport", isDirectory: true)),
        detector: FixesStubDetector(info: stubDetected(oldBlend.path))
    )
    await hub.loadStateWithoutHTTP(startRenderProcessing: false)
    let opened = try await hub.openFilm(at: oldBlend.path, focusUI: false)
    let withExtra = try await hub.addExtraBlend(filmId: opened.id, rawPath: kitchen.path)
    #expect(withExtra.extraBlendFiles == ["sets/Kitchen.blend"])

    // Only the main file moves; the extra stays in the old folder.
    let newBlend = newFolder.appendingPathComponent("Film.blend")
    try fm.moveItem(at: oldBlend, to: newBlend)

    let relinked = try await hub.relinkFilm(filmId: opened.id, newBlendPath: newBlend.path)
    let kitchenPath = kitchen.standardizedFileURL.path

    #expect(relinked.extraBlendFiles == [kitchenPath])
    #expect(relinked.shots.contains { $0.blendFile == kitchenPath })
    #expect(relinked.shots.contains { $0.blendFile == "Film.blend" })
    for shot in relinked.shots {
        #expect(fm.fileExists(atPath: FilmStore.absoluteBlendPath(shot.blendFile, inFolder: relinked.folder)))
    }
}

@Test("relinkFilm refuses a .blend that another open film already uses")
func testRelinkRejectsPathOwnedByAnotherFilm() async throws {
    let tmp = try makeFixesTempDir("shotreview-fix-relink-dup")
    defer { try? FileManager.default.removeItem(at: tmp) }

    let blendX = tmp.appendingPathComponent("X.blend")
    let blendY = tmp.appendingPathComponent("Y.blend")
    try Data("BLENDER-stub".utf8).write(to: blendX)
    try Data("BLENDER-stub".utf8).write(to: blendY)

    let paths = AppPaths(appSupportDir: tmp.appendingPathComponent("AppSupport", isDirectory: true))
    let hub = HubService(paths: paths, detector: FixesStubDetector(info: stubDetected(blendX.path)))
    await hub.loadStateWithoutHTTP(startRenderProcessing: false)
    let filmX = try await hub.openFilm(at: blendX.path, focusUI: false)
    let filmY = try await hub.openFilm(at: blendY.path, focusUI: false)
    let shotY = try #require(filmY.shots.first)
    _ = try await hub.createNote(filmId: filmY.id, shotId: shotY.id, blendFrame: 5, filmFrame: 5, text: "Y's note")

    await #expect(throws: HubServiceError.self) {
        try await hub.relinkFilm(filmId: filmX.id, newBlendPath: blendY.path)
    }

    let store = FilmStore(paths: paths)
    #expect(store.loadNotes(mainBlendPath: blendY.path).map(\.text) == ["Y's note"])
    #expect(try store.loadFilm(mainBlendPath: blendY.path)?.id == filmY.id)
    #expect(Set(store.loadFilmLibrary().map(\.id)) == [filmX.id, filmY.id])
}

@Test("relinkFilm changes nothing when the target data folder already exists")
func testRelinkRefusesToMergeIntoExistingDataFolder() async throws {
    let tmp = try makeFixesTempDir("shotreview-fix-relink-exists")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let fm = FileManager.default

    let oldBlend = tmp.appendingPathComponent("Old.blend")
    try Data("BLENDER-stub".utf8).write(to: oldBlend)

    let paths = AppPaths(appSupportDir: tmp.appendingPathComponent("AppSupport", isDirectory: true))
    let hub = HubService(paths: paths, detector: FixesStubDetector(info: stubDetected(oldBlend.path)))
    await hub.loadStateWithoutHTTP(startRenderProcessing: false)
    let opened = try await hub.openFilm(at: oldBlend.path, focusUI: false)

    let newBlend = tmp.appendingPathComponent("New.blend")
    try fm.moveItem(at: oldBlend, to: newBlend)
    let strayDataDir = AppPaths.filmDataDir(forMainBlendPath: newBlend.path)
    try fm.createDirectory(at: strayDataDir, withIntermediateDirectories: true)
    try Data("unrelated".utf8).write(to: strayDataDir.appendingPathComponent("keep.txt"))

    await #expect(throws: HubServiceError.self) {
        try await hub.relinkFilm(filmId: opened.id, newBlendPath: newBlend.path)
    }

    let films = await hub.getFilms()
    #expect(films.first { $0.id == opened.id }?.mainBlendPath == opened.mainBlendPath)
    #expect(fm.fileExists(atPath: AppPaths.filmJSONURL(forMainBlendPath: opened.mainBlendPath).path))
    #expect(fm.fileExists(atPath: strayDataDir.appendingPathComponent("keep.txt").path))
}

// MARK: - MCP registration through the claude CLI

@Test("installMCPServer removes an outdated entry via the CLI and never rewrites ~/.claude.json itself")
func testInstallMCPServerUsesCLIOnly() async throws {
    let tmp = try makeFixesTempDir("shotreview-fix-mcp-cli")
    defer { try? FileManager.default.removeItem(at: tmp) }

    let claudeJSON = tmp.appendingPathComponent(".claude.json")
    let original = Data("""
    {"mcpServers":{"shot-review":{"type":"stdio","command":"/old/shotreview-mcp","args":[]}},"numStartups":3}
    """.utf8)
    try original.write(to: claudeJSON)

    // Fake `claude`: logs its arguments; `mcp add` floods stderr (well past a pipe buffer) and fails.
    let log = tmp.appendingPathComponent("calls.log")
    let fakeCLI = tmp.appendingPathComponent("claude")
    try """
    #!/bin/sh
    echo "$1 $2" >> "\(log.path)"
    if [ "$2" = "add" ]; then
      head -c 300000 /dev/zero | tr '\\0' 'x' >&2
      exit 1
    fi
    exit 0
    """.write(to: fakeCLI, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeCLI.path)

    let env = SetupEnvironment(
        claudeJSONURL: claudeJSON,
        skillDestinationDir: tmp.appendingPathComponent("skills/shot-review", isDirectory: true),
        blenderUserSupportDir: tmp.appendingPathComponent("Blender", isDirectory: true),
        mcpExecutablePath: "/Applications/Shot Review.app/Contents/MacOS/shotreview-mcp",
        bundledSkillURL: nil,
        bundledAddonZipURL: nil,
        blenderPath: "/nonexistent/Blender",
        claudeCLISearchPaths: [fakeCLI.path],
        blenderVersionOverride: "5.2",
        verifyDelaySeconds: 0,
        skipBlenderCLIInstall: true
    )
    let setup = ClaudeSetup(env: env)
    #expect(setup.checkMCPServer().state == .needsUpdate)

    let result = await setup.installMCPServer()

    #expect(result.status.state == .warning)
    #expect(result.fallbackJSON != nil)
    #expect(try Data(contentsOf: claudeJSON) == original, "~/.claude.json must be left to Claude Code")
    let calls = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
    #expect(calls == ["mcp remove", "mcp add"])
}
