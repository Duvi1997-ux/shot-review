import CoreGraphics
import Foundation
import ImageIO
@testable import ShotReviewCore
import Testing

private struct VNNoDetector: ShotDetecting {
    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo {
        throw HubServiceError.validationError("detector called for \(blendPath)")
    }
}

/// A 430-frame colour movie is built once and copied into each test's own folder.
/// The build is shared as a task: tests run in parallel and the actor is re-entered while the first
/// build is still encoding, so caching only the finished URL would let every test build its own copy.
private actor VNMovieCache {
    static let shared = VNMovieCache()
    private var build: Task<URL, any Error>?
    func movie() async throws -> URL {
        if let build { return try await build.value }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoNotesTests-shared-\(UUID().uuidString)", isDirectory: true)
        let task = Task { try await VideoTestFixtures.makeColorMovie(frames: 430, fps: 24, fpsBase: 1.001, in: dir) }
        build = task
        return try await task.value
    }
}

private struct VNFixture {
    let root: URL
    let hub: HubService
    let movie: URL
    let oner: URL
    let s4l: URL
    let s4r: URL

    static func make() async throws -> VNFixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoNotesTests-\(UUID().uuidString)", isDirectory: true)
        let films = root.appendingPathComponent("Films", isDirectory: true)
        try FileManager.default.createDirectory(at: films, withIntermediateDirectories: true)
        let movie = films.appendingPathComponent("Voltik_test_v1.mov")
        try FileManager.default.copyItem(at: try await VNMovieCache.shared.movie(), to: movie)
        // The map's blend files exist, so the mapping counts as verified.
        let blends = ["ONER_final.blend", "S4L.blend", "S4R.blend"].map { films.appendingPathComponent($0) }
        for blend in blends { try Data().write(to: blend) }
        let hub = HubService(
            paths: AppPaths(appSupportDir: root.appendingPathComponent("AppSupport", isDirectory: true)),
            detector: VNNoDetector(),
            portRange: 0...0,
            trashItem: { try FileManager.default.removeItem(at: $0) }
        )
        await hub.loadStateWithoutHTTP(startRenderProcessing: false)
        return VNFixture(root: root, hub: hub, movie: movie, oner: blends[0], s4l: blends[1], s4r: blends[2])
    }

    /// S4 (frames 1-200) is split left/right; frames 201-399 are a gap; ONER is frames 400-430.
    func map(onerBlendStart: Int = 400) -> VideoMap {
        VideoMap(segments: [
            VideoMapSegment(name: "S4", videoStart: 1, videoEnd: 200, sources: [
                VideoMapSource(label: "S4L", blend: s4l.path, blendStart: 1, region: [0, 0, 0.5, 1]),
                VideoMapSource(label: "S4R", blend: s4r.path, blendStart: 1, region: [0.5, 0, 0.5, 1]),
            ]),
            VideoMapSegment(name: "ONER", videoStart: 400, videoEnd: 430, sources: [
                VideoMapSource(blend: oner.path, blendStart: onerBlendStart),
            ]),
        ])
    }

    func open(map: VideoMap? = nil) async throws -> Film {
        try await hub.openVideo(at: movie.path, map: map ?? self.map()).film
    }

    func shot(_ film: Film, _ name: String) -> Shot { film.shots.first { $0.name == name }! }

    func note(_ film: Film, shot name: String, frame: Int, drawing: [DrawingShape] = [], text: String = "fix this") async throws -> Note {
        try await hub.createNote(
            filmId: film.id, shotId: shot(film, name).id, blendFrame: frame, filmFrame: frame,
            text: text, drawing: drawing
        )
    }
}

private func pin(x: Double, y: Double) -> DrawingShape {
    DrawingShape(kind: .pin, points: [NormalizedPoint(x: x, y: y)])
}

private func loadImage(_ path: String) throws -> CGImage {
    let source = try #require(CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil))
    return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
}

@Suite("Video notes")
struct VideoNotesTests {
    @Test func testTimecodeAt24000Over1001() {
        #expect(VideoTimecode.string(videoFrame: 1, fps: 24) == "00:00:00:00")
        #expect(VideoTimecode.string(videoFrame: 412, fps: 24) == "00:00:17:03")
        #expect(VideoTimecode.string(videoFrame: 836, fps: 24) == "00:00:34:19")
    }

    @Test func testTimecodeAt30000Over1001() {
        #expect(VideoTimecode.string(videoFrame: 1801, fps: 30) == "00:01:00:00")
        #expect(VideoTimecode.string(videoFrame: 108_001, fps: 30) == "01:00:00:00")
    }

    @Test func testOldNotesJSONDecodes() throws {
        let json = """
        {"id":"\(UUID().uuidString)","shotId":"\(UUID().uuidString)","blendFrame":3,"filmFrame":3,"text":"x",
         "drawing":[],"status":"draft","madeOnRev":1,"replies":[],"createdAt":0}
        """
        let decoder = JSONDecoder()
        let note = try decoder.decode(Note.self, from: Data(json.utf8))
        #expect(note.videoSources == nil && note.mapNotice == nil)
        #expect(note.shownOnFilmId == nil && note.shownOnVideoFrame == nil)
    }

    @Test func testCreateNoteStoresSources() async throws {
        let f = try await VNFixture.make()
        let film = try await f.open()
        let note = try await f.note(film, shot: "ONER", frame: 412)
        #expect(note.videoSources == [
            VideoNoteSource(segment: "ONER", label: nil, blend: f.oner.path, scene: nil, camera: nil, blendFrame: 412),
        ])
    }

    @Test func testRedrawingDraftRecomputesSources() async throws {
        let f = try await VNFixture.make()
        let film = try await f.open()
        let note = try await f.note(film, shot: "S4", frame: 150, drawing: [pin(x: 0.2, y: 0.5)])
        #expect(note.videoSources?.map(\.label) == ["S4L"])
        let updated = try await f.hub.updateNote(
            noteId: note.id, request: UpdateNoteRequest(drawing: [pin(x: 0.8, y: 0.5)])
        )
        #expect(updated.videoSources?.map(\.label) == ["S4R"])
        #expect(updated.videoSources?.first?.blend == f.s4r.path)
    }

    @Test func testNoteOnGapHasNoSources() async throws {
        let f = try await VNFixture.make()
        let film = try await f.open()
        let note = try await f.note(film, shot: "Unmapped", frame: 300)
        #expect(note.videoSources == [])
        let context = try #require(VideoNoteContext.contexts(film: film, notes: [note])?[note.id.uuidString])
        #expect(context.unmapped)
        #expect(context.sources.isEmpty)
        #expect(context.segment == "Unmapped")
    }

    @Test func testPlainVideoNoteIsUnmapped() async throws {
        let f = try await VNFixture.make()
        let film = try await f.hub.openVideo(at: f.movie.path, map: nil).film
        let note = try await f.hub.createNote(
            filmId: film.id, shotId: film.shots[0].id, blendFrame: 5, filmFrame: 5, text: "plain"
        )
        #expect(note.videoSources == [])
        #expect(VideoNoteContext.contexts(film: film, notes: [note])?[note.id.uuidString]?.unmapped == true)
    }

    @Test func testMapChangeRemapsDraftsOnly() async throws {
        let f = try await VNFixture.make()
        let film = try await f.open()
        let sent = try await f.note(film, shot: "ONER", frame: 412, text: "sent one")
        _ = try await f.hub.sendNotes(filmId: film.id)
        let draft = try await f.note(film, shot: "ONER", frame: 412, text: "draft one")

        _ = try await f.open(map: f.map(onerBlendStart: 410))

        let notes = await f.hub.getNotes(filmId: film.id)
        let newDraft = try #require(notes.first { $0.id == draft.id })
        #expect(newDraft.videoSources?.first?.blendFrame == 422)
        #expect(newDraft.mapNotice == nil)

        let newSent = try #require(notes.first { $0.id == sent.id })
        #expect(newSent.videoSources?.first?.blendFrame == 412)
        #expect(newSent.mapNotice == "Map changed — source is now ONER_final.blend f 422")
    }

    @Test func testMapChangeToUnmappedFrameSaysSo() async throws {
        let f = try await VNFixture.make()
        let film = try await f.open()
        let sent = try await f.note(film, shot: "ONER", frame: 412)
        _ = try await f.hub.sendNotes(filmId: film.id)
        let shrunk = VideoMap(segments: [
            VideoMapSegment(name: "ONER", videoStart: 400, videoEnd: 405, sources: [
                VideoMapSource(blend: f.oner.path, blendStart: 400),
            ]),
        ])
        _ = try await f.open(map: shrunk)
        let note = try #require(await f.hub.getNotes(filmId: film.id).first { $0.id == sent.id })
        #expect(note.mapNotice == "Map changed — this frame is no longer mapped")
    }

    @Test func testWaitPayloadCarriesVideoContext() async throws {
        let f = try await VNFixture.make()
        // A map with no gap, so nothing is left unverified.
        let film = try await f.open(map: VideoMap(segments: [
            VideoMapSegment(name: "ONER", videoStart: 1, videoEnd: 430, sources: [
                VideoMapSource(blend: f.oner.path, blendStart: 1),
            ]),
        ]))
        let note = try await f.note(film, shot: "ONER", frame: 412)
        _ = try await f.hub.sendNotes(filmId: film.id)
        let response = await f.hub.waitForEvents(filmId: film.id, seconds: 1)
        let context = try #require(response.videoContext?[note.id.uuidString])
        #expect(context.videoPath == f.movie.path)
        #expect(context.videoFrame == 412)
        #expect(context.timecode == "00:00:17:03")
        #expect(context.segment == "ONER")
        #expect(context.sources.first?.blendFrame == 412)
        #expect(context.mappingVerified)
        #expect(!context.unmapped)
        #expect(!context.videoChanged)
    }

    @Test func testVideoNoteImageIsVideoFrame() async throws {
        let f = try await VNFixture.make()
        let film = try await f.open()
        // Frame 7 is red 140. The pin sits in a corner so the centre pixel is the bare video frame.
        let note = try await f.note(film, shot: "S4", frame: 7, drawing: [pin(x: 0.05, y: 0.05)])
        let response = try await f.hub.sendNotes(filmId: film.id)
        let images = try #require(response.imagePaths[note.id.uuidString])
        let clean = VideoTestFixtures.centreRed(of: try loadImage(images.cleanPath))
        let annotated = VideoTestFixtures.centreRed(of: try loadImage(images.annotatedPath))
        #expect(VideoTestFixtures.frameNumber(fromRed: clean) == 7, "clean read red \(clean)")
        #expect(VideoTestFixtures.frameNumber(fromRed: annotated) == 7, "annotated read red \(annotated)")
    }

    @Test func testNoteShownOnNewerFilmUsesThatVideoFrame() async throws {
        let f = try await VNFixture.make()
        let film = try await f.open()
        let newer = f.root.appendingPathComponent("Films/Voltik_test_v2.mov")
        try FileManager.default.copyItem(at: f.movie, to: newer)
        let newerFilm = try await f.hub.openVideo(at: newer.path, map: nil).film

        var note = try await f.note(film, shot: "S4", frame: 7)
        note.shownOnFilmId = newerFilm.id
        note.shownOnVideoFrame = 3 // red 60
        let images = try await NoteImageCompositor.composite(
            note: note, film: film, shot: film.shots.first, videoFilm: newerFilm
        )
        let clean = VideoTestFixtures.centreRed(of: try loadImage(images.cleanPath))
        #expect(VideoTestFixtures.frameNumber(fromRed: clean) == 3, "clean read red \(clean)")

        // The context describes the film the note is shown on, with the note's own sources.
        let context = try #require(
            VideoNoteContext.contexts(film: film, notes: [note], shownOn: { $0 == newerFilm.id ? newerFilm : nil })?[note.id.uuidString]
        )
        #expect(context.videoPath == newer.path)
        #expect(context.videoFrame == 3)
        #expect(context.timecode == "00:00:00:02")
        #expect(context.sources == note.videoSources)
    }

    @Test func testMissingVideoFailsSendAndKeepsNoteUnsent() async throws {
        let f = try await VNFixture.make()
        let film = try await f.open()
        let note = try await f.note(film, shot: "S4", frame: 7)
        try FileManager.default.removeItem(at: f.movie)
        await #expect(throws: NoteImageCompositorError.self) {
            _ = try await f.hub.sendNotes(filmId: film.id)
        }
        let stored = try #require(await f.hub.getNotes(filmId: film.id).first { $0.id == note.id })
        #expect(stored.status == .draft)
    }

    @Test func testCopyAsMessageForVideo() async throws {
        let f = try await VNFixture.make()
        let film = try await f.open()
        let mapped = try await f.note(film, shot: "ONER", frame: 412, text: "too dark")
        let gap = try await f.note(film, shot: "Unmapped", frame: 300, text: "what is this")
        let text = NoteMessageFormatter.formatCopyAsMessage(film: film, notes: [mapped, gap])
        let lines = text.components(separatedBy: "\n")
        #expect(lines[0] == "Open \(f.movie.path) in Shot Review and address these notes:")
        #expect(text.contains("- Unmapped · video f 300 (unmapped): \"what is this\""))
        #expect(text.contains("- ONER · video f 412 (ONER_final.blend f 412): \"too dark\""))
    }
}
