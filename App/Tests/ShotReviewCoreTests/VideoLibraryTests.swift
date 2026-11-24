import Foundation
@testable import ShotReviewCore
import Testing

/// Detection must never run for videos: this detector fails loudly if it is called.
private struct VLNoDetector: ShotDetecting {
    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo {
        throw HubServiceError.validationError("detector called for \(blendPath)")
    }
}

private final class VLTrash: @unchecked Sendable {
    let folder: URL
    init(folder: URL) { self.folder = folder }
    func trash(_ url: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent))
    }
    var trashedNames: [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }
}

private struct VLFixture {
    let root: URL
    let trash: VLTrash
    let hub: HubService
    let movie: URL

    static func make(frames: Int = 10) async throws -> VLFixture {
        let root = VideoTestFixtures.testRoot("VideoLibraryTests")
        let movieDir = root.appendingPathComponent("Films", isDirectory: true)
        // A copy of the run's shared movie: every test encoding its own loads VideoToolbox for nothing.
        let shared = try await VideoTestFixtures.MovieCache.shared.movie(frames: frames)
        try FileManager.default.createDirectory(at: movieDir, withIntermediateDirectories: true)
        let movie = movieDir.appendingPathComponent(shared.lastPathComponent)
        try FileManager.default.copyItem(at: shared, to: movie)
        let trash = VLTrash(folder: root.appendingPathComponent("Trash", isDirectory: true))
        let hub = makeHub(root: root, trash: trash)
        await hub.loadStateWithoutHTTP(startRenderProcessing: false)
        return VLFixture(root: root, trash: trash, hub: hub, movie: movie)
    }

    static func makeHub(root: URL, trash: VLTrash) -> HubService {
        HubService(
            paths: AppPaths(appSupportDir: root.appendingPathComponent("AppSupport", isDirectory: true)),
            detector: VLNoDetector(),
            portRange: 0...0,
            trashItem: { try trash.trash($0) }
        )
    }

    func map(_ name: String = "A") -> VideoMap {
        VideoMap(segments: [
            VideoMapSegment(name: "sh010", videoStart: 1, videoEnd: 4, sources: [
                VideoMapSource(blend: movie.path, blendStart: 1),
            ]),
            VideoMapSegment(name: name, videoStart: 5, videoEnd: 10, sources: [
                VideoMapSource(blend: movie.path, blendStart: 1),
            ]),
        ])
    }

    var sidecar: URL { AppPaths.sidecarMapURL(forVideoPath: movie.path) }
}

@Suite("Video library")
struct VideoLibraryTests {
    @Test func inlineMapWritesSidecar() async throws {
        let f = try await VLFixture.make()
        let m = f.map()
        let result = try await f.hub.openVideo(at: f.movie.path, map: m)
        #expect(result.film.kind == .video)
        #expect(result.film.isVideo)
        #expect(result.film.shots.map(\.name) == ["sh010", "A"])
        #expect(result.film.shots.map(\.frameStart) == [1, 5])
        #expect(result.film.shots.last?.frameEnd == 10)
        #expect(result.film.video?.info.frameCount == 10)
        #expect(result.film.fps == 24 && result.film.fpsBase == 1.001)
        let written = try JSONDecoder().decode(VideoMap.self, from: Data(contentsOf: f.sidecar))
        #expect(written == m)
        #expect(result.film.video?.map == m)
    }

    @Test func readsSidecarWhenNoInlineMap() async throws {
        let f = try await VLFixture.make()
        let m = f.map()
        try JSONEncoder().encode(m).write(to: f.sidecar)
        let result = try await f.hub.openVideo(at: f.movie.path, map: nil)
        #expect(result.film.video?.map == m)
        #expect(result.film.shots.count == 2)
    }

    @Test func inlineMapReplacesDifferentSidecar() async throws {
        let f = try await VLFixture.make()
        let old = f.map("Old")
        try JSONEncoder().encode(old).write(to: f.sidecar)
        let new = f.map("New")
        _ = try await f.hub.openVideo(at: f.movie.path, map: new)
        #expect(f.trash.trashedNames == [f.sidecar.lastPathComponent])
        let trashed = try JSONDecoder().decode(
            VideoMap.self, from: Data(contentsOf: f.trash.folder.appendingPathComponent(f.sidecar.lastPathComponent)))
        #expect(trashed == old)
        let now = try JSONDecoder().decode(VideoMap.self, from: Data(contentsOf: f.sidecar))
        #expect(now == new)
    }

    @Test func identicalSidecarIsNotTrashed() async throws {
        let f = try await VLFixture.make()
        let m = f.map()
        try JSONEncoder().encode(m).write(to: f.sidecar)
        _ = try await f.hub.openVideo(at: f.movie.path, map: m)
        #expect(f.trash.trashedNames.isEmpty)
    }

    @Test func unreadableSidecarOpensPlain() async throws {
        let f = try await VLFixture.make()
        try Data("{".utf8).write(to: f.sidecar)
        let result = try await f.hub.openVideo(at: f.movie.path, map: nil)
        #expect(result.film.shots.map(\.name) == ["Video"])
        #expect(result.warnings.contains { $0.code == "unreadableSidecar" })
        #expect(result.film.video?.mappingVerified == false)
    }

    @Test func storedMapSurvivesMissingSidecar() async throws {
        let f = try await VLFixture.make()
        let m = f.map()
        let first = try await f.hub.openVideo(at: f.movie.path, map: m).film
        let note = try await f.hub.createNote(
            filmId: first.id, shotId: first.shots[1].id, blendFrame: 2, filmFrame: 6, text: "keep me")
        let sourcesBefore = try #require(await f.hub.getNotes(filmId: first.id).first { $0.id == note.id }).videoSources
        try FileManager.default.removeItem(at: f.sidecar)

        let again = try await f.hub.openVideo(at: f.movie.path, map: nil)
        #expect(again.film.video?.map == m)
        #expect(again.film.shots.map(\.id) == first.shots.map(\.id))
        #expect(again.film.video?.mappingVerified == true)
        let after = try #require(await f.hub.getNotes(filmId: first.id).first { $0.id == note.id })
        #expect(after.videoSources == sourcesBefore)
        #expect(sourcesBefore?.isEmpty == false)
    }

    @Test func storedMapSurvivesUnreadableSidecar() async throws {
        let f = try await VLFixture.make()
        let m = f.map()
        let first = try await f.hub.openVideo(at: f.movie.path, map: m).film
        try? FileManager.default.removeItem(at: f.sidecar)
        try Data("{".utf8).write(to: f.sidecar)

        let again = try await f.hub.openVideo(at: f.movie.path, map: nil)
        #expect(again.film.video?.map == m)
        #expect(again.film.shots.map(\.id) == first.shots.map(\.id))
        // The stored map wins, so the broken sidecar isn't even read.
        #expect(again.film.video?.mappingVerified == true)
    }

    /// Spec Call 3: a sidecar edited on disk does nothing until Claude's next `shot_open` with a map.
    @Test func storedMapBeatsEditedSidecar() async throws {
        let f = try await VLFixture.make()
        let m = f.map()
        let first = try await f.hub.openVideo(at: f.movie.path, map: m).film
        try FileManager.default.removeItem(at: f.sidecar)
        try JSONEncoder().encode(f.map("Edited")).write(to: f.sidecar)

        let dropped = try await f.hub.openVideo(at: f.movie.path, map: nil).film
        #expect(dropped.video?.map == m)
        #expect(dropped.shots.map(\.name) == ["sh010", "A"])
        #expect(dropped.shots.map(\.id) == first.shots.map(\.id))

        // Claude's inline map still replaces everything.
        let fixed = try await f.hub.openVideo(at: f.movie.path, map: f.map("Fixed")).film
        #expect(fixed.shots.map(\.name) == ["sh010", "Fixed"])
    }

    @Test func hardMapErrorRefusesInlineMap() async throws {
        let f = try await VLFixture.make()
        await #expect(throws: HubServiceError.self) {
            _ = try await f.hub.openVideo(at: f.movie.path, map: VideoMap(segments: []))
        }
        #expect(!FileManager.default.fileExists(atPath: f.sidecar.path))
        #expect(await f.hub.getFilms().isEmpty)
    }

    @Test func videoDataDirIncludesExtension() {
        let video = AppPaths.filmDataDir(forMainBlendPath: "/x/Voltik_test_v1.mp4")
        #expect(video.path.hasSuffix(".shotreview/Voltik_test_v1.mp4"))
        let blend = AppPaths.filmDataDir(forMainBlendPath: "/x/X.blend")
        #expect(blend.path.hasSuffix(".shotreview/X"))
    }

    @Test func openFilmRoutesVideos() async throws {
        let f = try await VLFixture.make()
        let film = try await f.hub.openFilm(at: f.movie.path)
        #expect(film.kind == .video)
        #expect(film.shots.map(\.name) == ["Video"])
    }

    @Test func renderCallsRefuseVideos() async throws {
        let f = try await VLFixture.make()
        let film = try await f.hub.openVideo(at: f.movie.path, map: f.map()).film
        let message = "This is a video. Ask Claude to export a new version instead of rendering it in Shot Review."
        func expectRefused(_ body: () async throws -> Void) async {
            do {
                try await body()
                Issue.record("expected a refusal")
            } catch let HubServiceError.validationError(text) {
                #expect(text == message)
            } catch {
                Issue.record("wrong error \(error)")
            }
        }
        await expectRefused { _ = try await f.hub.queuePreviews(filmId: film.id) }
        await expectRefused { _ = try await f.hub.queueFinals(filmId: film.id) }
        await expectRefused { _ = try await f.hub.assembleFinalFilm(filmId: film.id) }
        await expectRefused { _ = try await f.hub.redetectShots(filmId: film.id) }
        await expectRefused { _ = try await f.hub.markAllShotsDirtyAndPreview(filmId: film.id) }
        // Segments are tiled from the map: they can't be turned off, split or moved (film frame n = video frame n + 1).
        let shot = try #require(film.shots.last)
        await expectRefused { _ = try await f.hub.patchShot(filmId: film.id, shotId: shot.id, patch: PatchShotRequest(enabled: false)) }
        await expectRefused { _ = try await f.hub.patchShot(filmId: film.id, shotId: shot.id, patch: PatchShotRequest(splitAtFrame: 7)) }
        await expectRefused { _ = try await f.hub.patchShot(filmId: film.id, shotId: shot.id, patch: PatchShotRequest(order: 0)) }
        let unchanged = try #require(await f.hub.getFilm(id: film.id))
        #expect(unchanged.shots == film.shots)
    }

    @Test func reopenAfterFileChangedFlagsIt() async throws {
        let f = try await VLFixture.make(frames: 10)
        let first = try await f.hub.openVideo(at: f.movie.path, map: nil).film
        #expect(first.video?.changedSinceNotes == false)
        let longer = try await VideoTestFixtures.makeColorMovie(
            frames: 12, fps: 24, fpsBase: 1.001, in: f.root.appendingPathComponent("Other", isDirectory: true))
        try FileManager.default.removeItem(at: f.movie)
        try FileManager.default.copyItem(at: longer, to: f.movie)
        let second = try await f.hub.openVideo(at: f.movie.path, map: nil).film
        #expect(second.video?.changedSinceNotes == true)
        #expect(second.video?.info.frameCount == 12)
        #expect(second.id == first.id)
        #expect(second.shots.map(\.frameEnd) == [12])
    }

    @Test func missingVideoStaysInLibrary() async throws {
        let f = try await VLFixture.make()
        let film = try await f.hub.openVideo(at: f.movie.path, map: nil).film
        try FileManager.default.removeItem(at: f.movie)

        let hub2 = VLFixture.makeHub(root: f.root, trash: f.trash)
        await hub2.loadStateWithoutHTTP(startRenderProcessing: false)
        let films = await hub2.getFilms()
        let reloaded = try #require(films.first { $0.id == film.id })
        #expect(reloaded.video?.missing == true)
        await #expect(throws: HubServiceError.self) {
            _ = try await hub2.openVideo(at: f.movie.path, map: nil)
        }
    }

    @Test func oldFilmJSONDecodesAsBlend() throws {
        let film = Film(name: "Old", mainBlendPath: "/x/Old.blend", folder: "/x")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var object = try #require(JSONSerialization.jsonObject(with: encoder.encode(film)) as? [String: Any])
        object.removeValue(forKey: "kind")
        object.removeValue(forKey: "video")
        let data = try JSONSerialization.data(withJSONObject: object)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(Film.self, from: data)
        #expect(decoded.kind == .blend)
        #expect(decoded.video == nil)
        #expect(!decoded.isVideo)
    }

    @Test func reopenAfterRestartDoesNotFlagChange() async throws {
        let f = try await VLFixture.make()
        _ = try await f.hub.openVideo(at: f.movie.path, map: nil)
        let hub2 = VLFixture.makeHub(root: f.root, trash: f.trash)
        await hub2.loadStateWithoutHTTP(startRenderProcessing: false)
        let film = try await hub2.openVideo(at: f.movie.path, map: nil).film
        #expect(film.video?.changedSinceNotes == false)
    }

    @Test func remountedDriveKeepsShotIdsAndNotes() async throws {
        let f = try await VLFixture.make()
        let first = try await f.hub.openVideo(at: f.movie.path, map: f.map()).film
        let shot = try #require(first.shots.first)
        let note = try await f.hub.createNote(filmId: first.id, shotId: shot.id, blendFrame: 2, filmFrame: 1, text: "keep")

        let dir = f.movie.deletingLastPathComponent()
        let away = f.root.appendingPathComponent("Away", isDirectory: true)
        try FileManager.default.moveItem(at: dir, to: away)
        let hub2 = VLFixture.makeHub(root: f.root, trash: f.trash)
        await hub2.loadStateWithoutHTTP(startRenderProcessing: false)
        let placeholder = try #require(await hub2.getFilms().first { $0.id == first.id })
        #expect(placeholder.video?.missing == true)

        try FileManager.default.moveItem(at: away, to: dir)
        let again = try await hub2.openVideo(at: f.movie.path, map: nil).film
        #expect(again.id == first.id)
        #expect(again.shots.map(\.id) == first.shots.map(\.id))
        #expect(again.video?.changedSinceNotes == false)
        #expect(await hub2.getNotes(filmId: first.id).map(\.id) == [note.id])
    }

    // MARK: Drive unplugged at launch (C1, I3)

    /// Opens the video with a map and a note, then restarts the app with the video's folder gone,
    /// so the library keeps an empty placeholder whose notes were never loaded.
    private static func placeholderLibrary(_ f: VLFixture) async throws -> (film: Film, note: Note, hub: HubService, away: URL) {
        let film = try await f.hub.openVideo(at: f.movie.path, map: f.map()).film
        let note = try await f.hub.createNote(
            filmId: film.id, shotId: film.shots[1].id, blendFrame: 6, filmFrame: 5, text: "keep these notes")
        _ = try await f.hub.sendNotes(filmId: film.id)

        let away = f.root.appendingPathComponent("Away", isDirectory: true)
        try FileManager.default.moveItem(at: f.movie.deletingLastPathComponent(), to: away)
        let hub2 = VLFixture.makeHub(root: f.root, trash: f.trash)
        await hub2.loadStateWithoutHTTP(startRenderProcessing: false)
        let placeholder = try #require(await hub2.getFilms().first { $0.id == film.id })
        #expect(placeholder.video?.missing == true && placeholder.shots.isEmpty)
        return (film, note, hub2, away)
    }

    @Test func locateOnPlaceholderAtSamePathKeepsNotes() async throws {
        let f = try await VLFixture.make()
        let (film, note, hub2, away) = try await Self.placeholderLibrary(f)
        try FileManager.default.moveItem(at: away, to: f.movie.deletingLastPathComponent())

        let relinked = try await hub2.relinkFilm(filmId: film.id, newBlendPath: f.movie.path)
        #expect(relinked.shots.map(\.id) == film.shots.map(\.id))
        #expect(relinked.video?.map == f.map())
        #expect(await hub2.getNotes(filmId: film.id).map(\.id) == [note.id])

        let store = FilmStore(paths: AppPaths(appSupportDir: f.root.appendingPathComponent("AppSupport", isDirectory: true)))
        let saved = store.loadNotes(mainBlendPath: f.movie.path)
        #expect(saved.map(\.id) == [note.id])
        #expect(saved.first?.text == "keep these notes" && saved.first?.status == .sent)
        let savedFilm = try #require(try store.loadFilm(mainBlendPath: f.movie.path))
        #expect(savedFilm.video?.map == f.map() && savedFilm.shots.count == 2)
        #expect(store.loadChannel(mainBlendPath: f.movie.path).inbox.count == 1)
    }

    @Test func locateOnPlaceholderAtRemountedPathKeepsNotes() async throws {
        let f = try await VLFixture.make()
        let (film, note, hub2, away) = try await Self.placeholderLibrary(f)
        // The drive comes back under another name, like "/Volumes/WORK DRIVE 1".
        let remounted = f.root.appendingPathComponent("Films 1", isDirectory: true)
        try FileManager.default.moveItem(at: away, to: remounted)
        let newPath = remounted.appendingPathComponent(f.movie.lastPathComponent).path

        let relinked = try await hub2.relinkFilm(filmId: film.id, newBlendPath: newPath)
        #expect(relinked.mainBlendPath == newPath)
        #expect(relinked.video?.missing == false && relinked.shots.count == 2)

        let store = FilmStore(paths: AppPaths(appSupportDir: f.root.appendingPathComponent("AppSupport", isDirectory: true)))
        let saved = store.loadNotes(mainBlendPath: newPath)
        #expect(saved.map(\.id) == [note.id])
        #expect(saved.first?.text == "keep these notes")
        #expect(try store.loadFilm(mainBlendPath: newPath)?.video?.map == f.map())

        // A fresh launch finds it at the new place with its notes.
        let hub3 = VLFixture.makeHub(root: f.root, trash: f.trash)
        await hub3.loadStateWithoutHTTP(startRenderProcessing: false)
        #expect(await hub3.getNotes(filmId: film.id).map(\.id) == [note.id])
    }

    @Test func locateOnPlaceholderWithoutSavedDataChangesNothing() async throws {
        let f = try await VLFixture.make()
        let (film, note, hub2, away) = try await Self.placeholderLibrary(f)
        // Only the movie, without its .shotreview folder.
        let bare = f.root.appendingPathComponent("Bare", isDirectory: true)
        try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
        let barePath = bare.appendingPathComponent(f.movie.lastPathComponent)
        try FileManager.default.copyItem(at: away.appendingPathComponent(f.movie.lastPathComponent), to: barePath)

        await #expect(throws: HubServiceError.self) {
            _ = try await hub2.relinkFilm(filmId: film.id, newBlendPath: barePath.path)
        }
        let store = FilmStore(paths: AppPaths(appSupportDir: f.root.appendingPathComponent("AppSupport", isDirectory: true)))
        #expect(try store.loadFilm(mainBlendPath: barePath.path) == nil)
        #expect(store.loadNotes(mainBlendPath: barePath.path).isEmpty)
        #expect(await hub2.getFilm(id: film.id)?.mainBlendPath == f.movie.path)

        // The real data is untouched where it was.
        try FileManager.default.moveItem(at: away, to: f.movie.deletingLastPathComponent())
        #expect(store.loadNotes(mainBlendPath: f.movie.path).map(\.id) == [note.id])
    }

    @Test func placeholderReloadsWhenItsFileComesBack() async throws {
        let f = try await VLFixture.make()
        let (film, note, hub2, away) = try await Self.placeholderLibrary(f)
        // Still missing: nothing happens.
        #expect(try await hub2.reloadVideoIfBack(filmId: film.id) == nil)

        try FileManager.default.moveItem(at: away, to: f.movie.deletingLastPathComponent())
        let reloaded = try #require(try await hub2.reloadVideoIfBack(filmId: film.id))
        #expect(reloaded.id == film.id)
        #expect(reloaded.video?.missing == false)
        #expect(reloaded.video?.info.frameCount == 10)
        #expect(reloaded.video?.map == f.map())
        #expect(reloaded.shots.map(\.id) == film.shots.map(\.id))
        #expect(await hub2.getNotes(filmId: film.id).map(\.id) == [note.id])
        #expect(await hub2.getChannel(filmId: film.id).inbox.count == 1)
        // Loaded once: a second check does nothing.
        #expect(try await hub2.reloadVideoIfBack(filmId: film.id) == nil)
    }

    /// A video that was never selected comes back too: the app asks for every missing video when a
    /// drive mounts, without waiting for a click on it.
    @Test func everyMissingVideoReloadsWhenItsFileComesBack() async throws {
        let f = try await VLFixture.make()
        let (film, note, hub2, away) = try await Self.placeholderLibrary(f)
        #expect(await hub2.reloadMissingVideos().isEmpty)
        #expect(await hub2.getFilm(id: film.id)?.shots.isEmpty == true)

        try FileManager.default.moveItem(at: away, to: f.movie.deletingLastPathComponent())
        #expect(await hub2.reloadMissingVideos() == [film.id])
        let back = try #require(await hub2.getFilm(id: film.id))
        #expect(back.video?.missing == false && back.video?.info.frameCount == 10)
        #expect(back.shots.map(\.id) == film.shots.map(\.id))
        #expect(await hub2.getNotes(filmId: film.id).map(\.id) == [note.id])
        // Nothing is missing any more: asking again does nothing.
        #expect(await hub2.reloadMissingVideos().isEmpty)
    }

    // MARK: Locate… reads the video again

    @Test func relinkReadsTheVideoAgain() async throws {
        let f = try await VLFixture.make()
        let film = try await f.hub.openVideo(at: f.movie.path, map: f.map()).film
        #expect(film.video?.info.frameCount == 10 && film.fps == 24)

        // The file Duvan points at is another export: shorter and at 30000/1001.
        let movedDir = f.root.appendingPathComponent("Moved", isDirectory: true)
        let shared = try await VideoTestFixtures.MovieCache.shared.movie(frames: 6, fps: 30, fpsBase: 1.001)
        try FileManager.default.createDirectory(at: movedDir, withIntermediateDirectories: true)
        let other = movedDir.appendingPathComponent(shared.lastPathComponent)
        try FileManager.default.copyItem(at: shared, to: other)
        try FileManager.default.removeItem(at: f.movie)

        let relinked = try await f.hub.relinkFilm(filmId: film.id, newBlendPath: other.path)
        #expect(relinked.id == film.id && relinked.mainBlendPath == other.path)
        #expect(relinked.video?.info.frameCount == 6)
        #expect(relinked.fps == 30 && relinked.fpsBase == 1.001)
        #expect(relinked.video?.changedSinceNotes == true)
        // The stored map is laid over the real frames again: its second segment now ends at frame 6.
        #expect(relinked.video?.map == f.map())
        #expect(relinked.shots.map(\.id) == film.shots.map(\.id))
        #expect(relinked.shots.map(\.frameEnd) == [4, 6])
        #expect(relinked.video?.warnings.contains { $0.code == "pastEnd" } == true)
        // And it is what was saved.
        let store = FilmStore(paths: AppPaths(appSupportDir: f.root.appendingPathComponent("AppSupport", isDirectory: true)))
        #expect(try store.loadFilm(mainBlendPath: other.path)?.video?.info.frameCount == 6)
        #expect(await f.hub.getFilm(id: film.id)?.video?.info.frameCount == 6)
    }

    @Test func relinkToTheSameMovedFileChangesNothingAboutIt() async throws {
        let f = try await VLFixture.make()
        // The map's .blend stays where it is while the video moves.
        let blend = f.root.appendingPathComponent("ONER_final.blend")
        try Data().write(to: blend)
        let map = VideoMap(segments: [
            VideoMapSegment(name: "ONER", videoStart: 1, videoEnd: 10, sources: [VideoMapSource(blend: blend.path, blendStart: 1)]),
        ])
        let film = try await f.hub.openVideo(at: f.movie.path, map: map).film
        #expect(film.video?.mappingVerified == true)
        let movedDir = f.root.appendingPathComponent("Moved", isDirectory: true)
        try FileManager.default.createDirectory(at: movedDir, withIntermediateDirectories: true)
        let moved = movedDir.appendingPathComponent(f.movie.lastPathComponent)
        try FileManager.default.moveItem(at: f.movie, to: moved)

        let relinked = try await f.hub.relinkFilm(filmId: film.id, newBlendPath: moved.path)
        #expect(relinked.video?.info.frameCount == 10)
        #expect(relinked.video?.changedSinceNotes == false)
        #expect(relinked.video?.info == film.video?.info)
        #expect(relinked.video?.mappingVerified == true && relinked.video?.map == map)
        #expect(relinked.shots == film.shots)
    }

    @Test func relinkRefusesAFileThatIsNotReallyAVideo() async throws {
        let f = try await VLFixture.make()
        let film = try await f.hub.openVideo(at: f.movie.path, map: f.map()).film
        let fake = f.root.appendingPathComponent("Fake/not_a_video.mov")
        try FileManager.default.createDirectory(at: fake.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: fake)

        await #expect(throws: HubServiceError.self) {
            _ = try await f.hub.relinkFilm(filmId: film.id, newBlendPath: fake.path)
        }
        // Nothing moved, nothing renamed.
        #expect(await f.hub.getFilm(id: film.id) == film)
        #expect(FileManager.default.fileExists(atPath: AppPaths.filmDataDir(forMainBlendPath: f.movie.path).path))
        #expect(!FileManager.default.fileExists(atPath: AppPaths.filmDataDir(forMainBlendPath: fake.path).path))
    }

    // MARK: A map saved somewhere else (Minor 11)

    @Test func storedMapFromAnotherMacIsUnverifiedUntilClaudeSendsOne() async throws {
        let f = try await VLFixture.make()
        let own = try await f.hub.openVideo(at: f.movie.path, map: f.map())
        #expect(own.film.video?.mappingVerified == true)
        // The sidecar is gone, so only film.json carries the map.
        try FileManager.default.removeItem(at: f.sidecar)

        // "Another Mac": a hub with its own Application Support, which never saved this film.json.
        func otherMac() async -> HubService {
            let hub = HubService(
                paths: AppPaths(appSupportDir: f.root.appendingPathComponent("OtherMac", isDirectory: true)),
                detector: VLNoDetector(), portRange: 0...0, trashItem: { try f.trash.trash($0) }
            )
            await hub.loadStateWithoutHTTP(startRenderProcessing: false)
            return hub
        }
        let other = await otherMac()
        let foreign = try await other.openVideo(at: f.movie.path, map: nil)
        #expect(foreign.film.video?.map == f.map())
        #expect(foreign.warnings.map(\.code) == ["foreignMap"])
        #expect(foreign.film.video?.mappingVerified == false)

        // Still unverified on a later drag-in, and after a restart (it is this Mac's film.json by now).
        #expect(try await other.openVideo(at: f.movie.path, map: nil).warnings.map(\.code) == ["foreignMap"])
        let restarted = await otherMac()
        #expect(await restarted.getFilms().first?.video?.mappingVerified == false)
        #expect(try await restarted.openVideo(at: f.movie.path, map: nil).warnings.map(\.code) == ["foreignMap"])

        // Claude sends the map: now it is checked.
        let sent = try await restarted.openVideo(at: f.movie.path, map: f.map())
        #expect(sent.warnings.isEmpty && sent.film.video?.mappingVerified == true)
        #expect(try await restarted.openVideo(at: f.movie.path, map: nil).film.video?.mappingVerified == true)
    }

    @Test func shotWaitOnPlaceholderDoesNotOverwriteChannel() async throws {
        let f = try await VLFixture.make()
        let (film, _, hub2, away) = try await Self.placeholderLibrary(f)
        // The drive is back, but the video hasn't been reloaded yet.
        try FileManager.default.moveItem(at: away, to: f.movie.deletingLastPathComponent())
        let wait = await hub2.waitForEvents(filmId: film.id, seconds: 1)
        #expect(!wait.hasEvents)

        let store = FilmStore(paths: AppPaths(appSupportDir: f.root.appendingPathComponent("AppSupport", isDirectory: true)))
        #expect(store.loadChannel(mainBlendPath: f.movie.path).inbox.count == 1)
    }

    @Test func filmSettingsOnPlaceholderAreRefused() async throws {
        let f = try await VLFixture.make()
        let (film, _, hub2, away) = try await Self.placeholderLibrary(f)
        try FileManager.default.moveItem(at: away, to: f.movie.deletingLastPathComponent())
        do {
            _ = try await hub2.updateFilmSettings(filmId: film.id, renderWithUserAddons: true)
            Issue.record("expected a refusal")
        } catch let HubServiceError.validationError(text) {
            #expect(text == "Shot Review hasn't loaded this video yet. Connect its drive and try again.")
        }

        let store = FilmStore(paths: AppPaths(appSupportDir: f.root.appendingPathComponent("AppSupport", isDirectory: true)))
        let saved = try #require(try store.loadFilm(mainBlendPath: f.movie.path))
        #expect(saved.video?.map == f.map() && saved.shots.map(\.id) == film.shots.map(\.id))
    }

    // MARK: Production transport (I1)

    /// `shotreview-mcp` talks to the app's hub over HTTP: a map without `blendStart` must still open
    /// as "mapping unverified" with the warning, and stay that way after a later drag-in.
    @Test func missingBlendStartWarnsThroughHTTPHub() async throws {
        let f = try await VLFixture.make()
        let paths = AppPaths(appSupportDir: f.root.appendingPathComponent("HTTPSupport", isDirectory: true))
        let hub = HubService(
            paths: paths, detector: VLNoDetector(), portRange: 17950...17969,
            trashItem: { try f.trash.trash($0) }
        )
        _ = try await hub.start()
        defer { Task { await hub.stop() } }

        // What the MCP server does with Claude's raw map: parse, then send it on to the hub.
        let raw = """
        {"version":1,"segments":[{"name":"End card","videoStart":1,"videoEnd":10,"sources":[{"blend":"\(f.movie.path)"}]}]}
        """
        let map = try VideoMapValidator.parse(Data(raw.utf8))
        let opened = try await HubClient(paths: paths).openFilm(path: f.movie.path, map: map)
        #expect(opened.warnings.map(\.code) == ["missingBlendStart"])
        #expect(opened.film.video?.mappingVerified == false)

        // The sidecar keeps the gap, so a drag-in of the video later warns too.
        let sidecar = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: f.sidecar)) as? [String: Any])
        let source = ((sidecar["segments"] as? [[String: Any]])?.first?["sources"] as? [[String: Any]])?.first
        #expect(source?["blendStart"] == nil)
        let dropped = try await hub.openVideo(at: f.movie.path, map: nil)
        #expect(dropped.warnings.map(\.code) == ["missingBlendStart"])
    }
}
