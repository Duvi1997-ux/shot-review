import Foundation
@testable import ShotReviewCore
import Testing

// M6 (finish review): "Remove from Library" takes a film out of the hub and films.json and leaves
// every file on disk, so opening the .blend again brings the film back with its notes.

private struct RemoveFilmStubDetector: ShotDetecting {
    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo {
        DetectedFilmInfo(
            blendFile: blendPath,
            fps: 24,
            fpsBase: 1,
            resolutionWidth: 1920,
            resolutionHeight: 1080,
            strategy: "camera_markers",
            shots: [
                DetectedShot(name: "sh010", scene: "Scene", camera: "Cam_sh010", frameStart: 1, frameEnd: 12),
            ]
        )
    }
}

private func removeFilmTempDir(_ label: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("shotreview-remove-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func removeFilmBlend(in root: URL, name: String) throws -> URL {
    let dir = root.appendingPathComponent("Films", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let blend = dir.appendingPathComponent("\(name).blend")
    try Data("BLEND".utf8).write(to: blend)
    return blend
}

private func removeFilmHub(root: URL) async -> HubService {
    let hub = HubService(
        paths: AppPaths(appSupportDir: root.appendingPathComponent("AppSupport", isDirectory: true)),
        detector: RemoveFilmStubDetector(),
        renderScriptURLOverride: root.appendingPathComponent("render_shot.py"),
        portRange: 0...0
    )
    await hub.loadStateWithoutHTTP(startRenderProcessing: false)
    return hub
}

@Suite("Mac conventions: Remove from Library (M6)")
struct MacA11yFixesTests {

    @Test("M6: removing a film drops it from the hub and films.json, keeps its files, and reopening brings its notes back")
    func removeFilmKeepsFilesAndCanBeReopened() async throws {
        let root = try removeFilmTempDir("keep")
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = await removeFilmHub(root: root)
        let store = FilmStore(paths: hub.paths)

        let keepBlend = try removeFilmBlend(in: root, name: "Keep")
        let goneBlend = try removeFilmBlend(in: root, name: "Gone")
        let keep = try await hub.openFilm(at: keepBlend.path, focusUI: false)
        let gone = try await hub.openFilm(at: goneBlend.path, focusUI: false)
        let shot = try #require(gone.shots.first)
        let note = try await hub.createNote(
            filmId: gone.id, shotId: shot.id, blendFrame: 3, filmFrame: 2, text: "Warmer key light"
        )
        #expect(Set(store.loadFilmLibrary().map(\.id)) == [keep.id, gone.id])

        let events = await hub.events()
        try await hub.removeFilm(filmId: gone.id)

        // Gone from the hub and the library index; the other film is untouched.
        #expect(await hub.getFilms().map(\.id) == [keep.id])
        #expect(store.loadFilmLibrary().map(\.id) == [keep.id])
        #expect(await hub.getNotes(filmId: gone.id).isEmpty)

        // Nothing on disk was deleted.
        #expect(FileManager.default.fileExists(atPath: goneBlend.path))
        #expect(try store.loadFilm(mainBlendPath: gone.mainBlendPath)?.id == gone.id)
        #expect(store.loadNotes(mainBlendPath: gone.mainBlendPath).map(\.id) == [note.id])

        // The app hears about it through .filmsChanged with the remaining films.
        var sawFilmsChanged = false
        for await event in events {
            if case .filmsChanged(let films) = event {
                #expect(films.map(\.id) == [keep.id])
                sawFilmsChanged = true
                break
            }
        }
        #expect(sawFilmsChanged)

        // Opening the .blend again restores the same film with its note.
        let reopened = try await hub.openFilm(at: goneBlend.path, focusUI: false)
        #expect(reopened.id == gone.id)
        #expect(await hub.getNotes(filmId: gone.id).map(\.id) == [note.id])
        #expect(Set(store.loadFilmLibrary().map(\.id)) == [keep.id, gone.id])

        // An unknown film is an error, not a silent no-op.
        await #expect(throws: HubServiceError.self) {
            try await hub.removeFilm(filmId: UUID())
        }
    }

    @Test("M6: a film with a queued render can't be removed until the render is cancelled")
    func removeFilmRefusesWhileRendering() async throws {
        let root = try removeFilmTempDir("busy")
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = await removeFilmHub(root: root)

        let film = try await hub.openFilm(at: removeFilmBlend(in: root, name: "Busy").path, focusUI: false)
        let queued = try await hub.queuePreviews(filmId: film.id)
        #expect(!queued.isEmpty)

        await #expect(throws: HubServiceError.self) {
            try await hub.removeFilm(filmId: film.id)
        }
        #expect(await hub.getFilms().map(\.id) == [film.id])

        for job in queued {
            _ = try await hub.cancelJob(id: job.id)
        }
        try await hub.removeFilm(filmId: film.id)
        #expect(await hub.getFilms().isEmpty)
    }

    @Test("M6: a shot_wait for the removed film ends at once and says why")
    func removeFilmEndsWaitForThatFilm() async throws {
        let root = try removeFilmTempDir("wait")
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = await removeFilmHub(root: root)
        let film = try await hub.openFilm(at: removeFilmBlend(in: root, name: "Waited").path, focusUI: false)

        let wait = Task { await hub.waitForEvents(filmId: film.id, seconds: 60) }
        try await Task.sleep(for: .milliseconds(150))
        try await hub.removeFilm(filmId: film.id)

        let response = await wait.value
        #expect(!response.hasEvents)
        #expect(response.endReason == "filmRemoved")
        #expect(response.message?.contains("removed") == true)
    }

    @Test("M6: DELETE /api/films/<id> through HubClient removes the film; unknown ids get an error")
    func removeFilmOverHTTP() async throws {
        let root = try removeFilmTempDir("http")
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = await removeFilmHub(root: root)
        _ = try await hub.start()

        let client = HubClient(paths: hub.paths)
        let film = try await client.openFilm(path: removeFilmBlend(in: root, name: "Remote").path)
        #expect(try await client.listFilms().map(\.id) == [film.id])

        try await client.removeFilm(id: film.id)
        #expect(try await client.listFilms().isEmpty)

        await #expect(throws: HubClientError.self) {
            try await client.removeFilm(id: film.id)
        }
        await hub.stop()
    }
}
