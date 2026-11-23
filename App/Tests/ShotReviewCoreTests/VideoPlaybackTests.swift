import AVFoundation
import CoreMedia
import Foundation
@testable import ShotReviewCore
import Testing

private struct VPNoDetector: ShotDetecting {
    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo {
        throw HubServiceError.validationError("detector called for \(blendPath)")
    }
}

/// The 10-frame 24000/1001 movie is built once and copied into each test's own folder; parallel tests
/// share the one build instead of each encoding their own.
private actor VPMovieCache {
    static let shared = VPMovieCache()
    private var build: Task<URL, any Error>?
    func movie() async throws -> URL {
        if let build { return try await build.value }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoPlaybackTests-shared-\(UUID().uuidString)", isDirectory: true)
        let task = Task { try await VideoTestFixtures.makeColorMovie(frames: 10, fps: 24, fpsBase: 1.001, in: dir) }
        build = task
        return try await task.value
    }
}

private struct VPFixture {
    let root: URL
    let hub: HubService
    let movie: URL

    static func make() async throws -> VPFixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoPlaybackTests-\(UUID().uuidString)", isDirectory: true)
        let films = root.appendingPathComponent("Films", isDirectory: true)
        try FileManager.default.createDirectory(at: films, withIntermediateDirectories: true)
        let movie = films.appendingPathComponent("Voltik_test_v1.mov")
        try FileManager.default.copyItem(at: try await VPMovieCache.shared.movie(), to: movie)
        let hub = HubService(
            paths: AppPaths(appSupportDir: root.appendingPathComponent("AppSupport", isDirectory: true)),
            detector: VPNoDetector(),
            portRange: 0...0,
            trashItem: { try FileManager.default.removeItem(at: $0) }
        )
        await hub.loadStateWithoutHTTP(startRenderProcessing: false)
        return VPFixture(root: root, hub: hub, movie: movie)
    }
}

private let oner = "/Volumes/WORK DRIVE/Voltik/ONER_final.blend"

private func readoutMap() -> VideoMap {
    VideoMap(segments: [
        VideoMapSegment(name: "ONER", videoStart: 1, videoEnd: 500, sources: [
            VideoMapSource(blend: oner, scene: "Scene", camera: "CAM_A", blendStart: 1),
        ]),
        VideoMapSegment(name: "S4 split", videoStart: 501, videoEnd: 520, sources: [
            VideoMapSource(label: "S4L", blend: oner, scene: "Scene", camera: "CAM_L", blendStart: 600, region: [0, 0, 0.5, 1]),
            VideoMapSource(label: "S4R", blend: oner, scene: "Scene", camera: "CAM_R", blendStart: 600, region: [0.5, 0, 0.5, 1]),
        ]),
    ])
}

@Suite("Video playback")
struct VideoPlaybackTests {
    @Test func videoCompositionMapsFramesToTime() async throws {
        let f = try await VPFixture.make()
        let film = try await f.hub.openVideo(at: f.movie.path, map: nil).film

        let (composition, timeline) = try await VideoEncoder.buildComposition(for: film, mode: .preview)

        #expect(timeline.totalFrames == 10)
        #expect(timeline.time(forFilmFrame: 6) == CMTime(value: 6006, timescale: 24000))
        #expect(timeline.hasAnyRenderedMovie == true)
        // Film frame 6 (0-based) is video frame 7 (1-based), in the one "Video" shot.
        #expect(timeline.location(forFilmFrame: 6)?.blendFrame == 7)
        let track = try #require(try await composition.loadTracks(withMediaType: .video).first)
        let range = try await track.load(.timeRange)
        #expect(range.start == .zero)
        #expect(range.duration == CMTime(value: 10_010, timescale: 24000))
    }

    @Test func videoCompositionFollowsTheMapSegments() async throws {
        let f = try await VPFixture.make()
        let map = VideoMap(segments: [
            VideoMapSegment(name: "sh010", videoStart: 3, videoEnd: 6, sources: [
                VideoMapSource(blend: f.movie.path, blendStart: 101),
            ]),
        ])
        let film = try await f.hub.openVideo(at: f.movie.path, map: map).film

        let (_, timeline) = try await VideoEncoder.buildComposition(for: film, mode: .final)

        #expect(timeline.entries.map(\.shotName) == ["Unmapped", "sh010", "Unmapped"])
        #expect(timeline.entries.map(\.filmFrameStart) == [0, 2, 6])
        #expect(timeline.totalFrames == 10)
        #expect(timeline.entries.allSatisfy { $0.movieURL?.path == film.mainBlendPath })
        // The readout's frame is the video frame: film frame 4 is video frame 5.
        #expect(timeline.location(forFilmFrame: 4)?.blendFrame == 5)
    }

    @Test func missingVideoHasNothingToPlay() async throws {
        let f = try await VPFixture.make()
        var film = try await f.hub.openVideo(at: f.movie.path, map: nil).film
        film.mainBlendPath = f.root.appendingPathComponent("gone/Voltik_test_v1.mov").path

        let timeline = ShotTimelineMap(shots: film.shots, frameRate: film.frameRate) {
            VideoEncoder.resolveShotMovie(for: film, shot: $0, mode: .preview)
        }

        #expect(timeline.totalFrames == 10)
        #expect(timeline.hasAnyRenderedMovie == false)
    }

    @Test func readoutOnMappedFrame() {
        #expect(VideoFrameReadout.text(map: readoutMap(), videoFrame: 412, fps: 24)
            == "f 412 · 00:00:17:03 · ONER_final.blend f 412")
    }

    @Test func readoutOnSplitFrameListsBothSources() {
        #expect(VideoFrameReadout.text(map: readoutMap(), videoFrame: 501, fps: 24)
            == "f 501 · 00:00:20:20 · ONER_final.blend f 600 (S4L / S4R)")
    }

    @Test func readoutOnSplitFromTwoFilesNamesEach() {
        var map = readoutMap()
        map.segments[1].sources[1].blend = "/Volumes/WORK DRIVE/Voltik/S4_right.blend"
        map.segments[1].sources[1].blendStart = 10
        #expect(VideoFrameReadout.text(map: map, videoFrame: 502, fps: 24)
            == "f 502 · 00:00:20:21 · ONER_final.blend f 601 (S4L) / S4_right.blend f 11 (S4R)")
    }

    @Test func readoutPartsKeepFrameAndLabelsApartFromTheFileName() {
        #expect(VideoFrameReadout.sourceParts(map: readoutMap(), videoFrame: 505)
            == [.init(file: "ONER_final.blend", detail: "f 604 (S4L / S4R)")])
        var map = readoutMap()
        map.segments[1].sources[1].blend = "/Volumes/WORK DRIVE/Voltik/S4_right.blend"
        map.segments[1].sources[1].blendStart = 10
        #expect(VideoFrameReadout.sourceParts(map: map, videoFrame: 502) == [
            .init(file: "ONER_final.blend", detail: "f 601 (S4L)"),
            .init(file: "S4_right.blend", detail: "f 11 (S4R)"),
        ])
        #expect(VideoFrameReadout.sourceParts(map: readoutMap(), videoFrame: 412)
            == [.init(file: "ONER_final.blend", detail: "f 412")])
        #expect(VideoFrameReadout.sourceParts(map: readoutMap(), videoFrame: 560).isEmpty)
    }

    @Test func readoutOnUnmappedFrame() {
        #expect(VideoFrameReadout.text(map: readoutMap(), videoFrame: 560, fps: 24)
            == "f 560 · 00:00:23:07 · not mapped")
        #expect(VideoFrameReadout.text(map: nil, videoFrame: 560, fps: 24)
            == "f 560 · 00:00:23:07 · not mapped")
    }

    @Test func relinkPointsAVideoAtItsMovedFile() async throws {
        let f = try await VPFixture.make()
        let film = try await f.hub.openVideo(at: f.movie.path, map: nil).film
        let note = try await f.hub.createNote(
            filmId: film.id, shotId: film.shots[0].id, blendFrame: 4, filmFrame: 3,
            rangeEnd: nil, text: "too dark", drawing: [], madeOnRev: 1
        )

        let movedDir = f.root.appendingPathComponent("Moved", isDirectory: true)
        try FileManager.default.createDirectory(at: movedDir, withIntermediateDirectories: true)
        let moved = movedDir.appendingPathComponent("Voltik_test_v1.mov")
        try FileManager.default.moveItem(at: f.movie, to: moved)

        let relinked = try await f.hub.relinkFilm(filmId: film.id, newBlendPath: moved.path)

        #expect(relinked.id == film.id)
        #expect(relinked.isVideo)
        #expect(relinked.mainBlendPath == moved.standardizedFileURL.path)
        #expect(relinked.folder == movedDir.standardizedFileURL.path)
        #expect(relinked.video?.missing == false)
        #expect(relinked.shots.map(\.id) == film.shots.map(\.id))
        let notes = await f.hub.getNotes(filmId: film.id)
        #expect(notes.map(\.id) == [note.id])
        // The video's data folder moved next to the new file.
        let newData = AppPaths.filmDataDir(forMainBlendPath: moved.path)
        #expect(FileManager.default.fileExists(atPath: newData.appendingPathComponent("film.json").path))
        #expect(!FileManager.default.fileExists(atPath: AppPaths.filmDataDir(forMainBlendPath: f.movie.path).path))
        // Opening the moved file finds the same film.
        let reopened = try await f.hub.openFilm(at: moved.path, focusUI: false)
        #expect(reopened.id == film.id)
    }

    @Test func relinkRefusesTheWrongKindOfFile() async throws {
        let f = try await VPFixture.make()
        let film = try await f.hub.openVideo(at: f.movie.path, map: nil).film
        let blend = f.root.appendingPathComponent("Films/Other.blend")
        try Data().write(to: blend)

        await #expect(throws: HubServiceError.self) {
            _ = try await f.hub.relinkFilm(filmId: film.id, newBlendPath: blend.path)
        }
        let unchanged = await f.hub.getFilms().first { $0.id == film.id }
        #expect(unchanged?.mainBlendPath == f.movie.path)
    }
}
