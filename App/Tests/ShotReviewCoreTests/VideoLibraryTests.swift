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
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoLibraryTests-\(UUID().uuidString)", isDirectory: true)
        let movieDir = root.appendingPathComponent("Films", isDirectory: true)
        let movie = try await VideoTestFixtures.makeColorMovie(frames: frames, fps: 24, fpsBase: 1.001, in: movieDir)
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
        #expect(again.warnings.contains { $0.code == "unreadableSidecar" })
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
}
