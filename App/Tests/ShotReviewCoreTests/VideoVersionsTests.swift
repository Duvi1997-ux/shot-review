import CoreGraphics
import Foundation
import ImageIO
@testable import ShotReviewCore
import Testing

private struct VVNoDetector: ShotDetecting {
    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo {
        throw HubServiceError.validationError("detector called for \(blendPath)")
    }
}

/// v1 lives in `Films/test_v1/`, v2 in `Films/test_v2/`. Frame n of either movie has red n * 20.
private struct VVFixture {
    let root: URL
    let hub: HubService
    let v1: URL
    let v2: URL
    let oner: URL
    let other: URL

    static let previousPath = "../test_v1/Voltik_test_v1.mov"

    static func make(v1Frames: Int = 10, v2Frames: Int = 10) async throws -> VVFixture {
        let root = VideoTestFixtures.testRoot("VideoVersionsTests")
        let films = root.appendingPathComponent("Films", isDirectory: true)
        let dir1 = films.appendingPathComponent("test_v1", isDirectory: true)
        let dir2 = films.appendingPathComponent("test_v2", isDirectory: true)
        for dir in [dir1, dir2] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let v1 = dir1.appendingPathComponent("Voltik_test_v1.mov")
        let v2 = dir2.appendingPathComponent("Voltik_test_v2.mov")
        try FileManager.default.copyItem(at: try await VideoTestFixtures.MovieCache.shared.movie(frames: v1Frames), to: v1)
        try FileManager.default.copyItem(at: try await VideoTestFixtures.MovieCache.shared.movie(frames: v2Frames), to: v2)
        let oner = films.appendingPathComponent("ONER_final.blend")
        let other = films.appendingPathComponent("OTHER.blend")
        try Data().write(to: oner)
        try Data().write(to: other)
        let hub = HubService(
            paths: AppPaths(appSupportDir: root.appendingPathComponent("AppSupport", isDirectory: true)),
            detector: VVNoDetector(),
            portRange: 0...0,
            trashItem: { try FileManager.default.removeItem(at: $0) }
        )
        await hub.loadStateWithoutHTTP(startRenderProcessing: false)
        return VVFixture(root: root, hub: hub, v1: v1, v2: v2, oner: oner, other: other)
    }

    /// ONER is the whole video; blend frame = video frame.
    func map1(previous: String? = nil) -> VideoMap {
        VideoMap(previous: previous, segments: [
            VideoMapSegment(name: "ONER", videoStart: 1, videoEnd: 10, sources: [VideoMapSource(blend: oner.path, blendStart: 1)]),
        ])
    }

    /// In v2 ONER moved two frames later: blend frame 3 is video frame 5.
    func map2(previous: String? = VVFixture.previousPath) -> VideoMap {
        VideoMap(previous: previous, segments: [
            VideoMapSegment(name: "A", videoStart: 1, videoEnd: 4, sources: [VideoMapSource(blend: other.path, blendStart: 1)]),
            VideoMapSegment(name: "ONER", videoStart: 5, videoEnd: 10, sources: [VideoMapSource(blend: oner.path, blendStart: 3)]),
        ])
    }

    /// A v2 map that no longer has ONER at all.
    func mapWithoutOner() -> VideoMap {
        VideoMap(previous: VVFixture.previousPath, segments: [
            VideoMapSegment(name: "A", videoStart: 1, videoEnd: 6, sources: [VideoMapSource(blend: other.path, blendStart: 1)]),
        ])
    }

    /// v3 in `Films/test_v3/`, following v2. ONER moved again: blend frame 3 is video frame 7.
    func openV3() async throws -> Film {
        let dir3 = root.appendingPathComponent("Films/test_v3", isDirectory: true)
        try FileManager.default.createDirectory(at: dir3, withIntermediateDirectories: true)
        let v3 = dir3.appendingPathComponent("Voltik_test_v3.mov")
        try FileManager.default.copyItem(at: try await VideoTestFixtures.MovieCache.shared.movie(frames: 10), to: v3)
        let map3 = VideoMap(previous: "../test_v2/Voltik_test_v2.mov", segments: [
            VideoMapSegment(name: "A", videoStart: 1, videoEnd: 6, sources: [VideoMapSource(blend: other.path, blendStart: 1)]),
            VideoMapSegment(name: "ONER", videoStart: 7, videoEnd: 10, sources: [VideoMapSource(blend: oner.path, blendStart: 3)]),
        ])
        return try await hub.openVideo(at: v3.path, map: map3).film
    }

    func openV1(map: VideoMap? = nil) async throws -> Film {
        try await hub.openVideo(at: v1.path, map: map ?? map1()).film
    }

    func openV2(map: VideoMap? = nil) async throws -> OpenVideoResult {
        try await hub.openVideo(at: v2.path, map: map ?? map2())
    }

    /// A note on v1's ONER at `frame`, in `status`.
    @discardableResult
    func note(_ film: Film, frame: Int = 3, status: NoteStatus, text: String = "fix") async throws -> Note {
        let shot = film.shots.first { $0.name == "ONER" }!
        let note = try await hub.createNote(filmId: film.id, shotId: shot.id, blendFrame: frame, filmFrame: frame, text: text)
        guard status != .draft else { return note }
        let reply = (status == .fixed || status == .approved) ? "done" : nil
        return try await hub.updateNote(noteId: note.id, request: UpdateNoteRequest(status: status, reply: reply))
    }
}

private func loadImage(_ path: String) throws -> CGImage {
    let source = try #require(CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil))
    return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
}

private func frameShown(_ image: CGImage) -> Int {
    VideoTestFixtures.frameNumber(fromRed: VideoTestFixtures.centreRed(of: image))
}

@Suite("Video versions")
struct VideoVersionsTests {
    /// The "from vN" badge: the last `_v<N>` of the stem, even with a `_half` or `_phone` suffix after it.
    @Test func labelFindsVersionBeforeSuffix() {
        func film(_ stem: String) -> Film {
            Film(name: stem, mainBlendPath: "/f/\(stem).mp4", folder: "/f", kind: .video)
        }
        #expect(VideoVersions.label(of: film("Voltik_test_v2")) == "v2")
        #expect(VideoVersions.label(of: film("Voltik_ori_notes_prefinal_v005_half")) == "v005")
        #expect(VideoVersions.label(of: film("Voltik_ori_notes_prefinal_v005_phone")) == "v005")
        #expect(VideoVersions.label(of: film("Voltik_v1_cut_v3")) == "v3")
        #expect(VideoVersions.label(of: film("Voltik_final")) == "Voltik_final")
    }

    @Test func testPreviousLinksVersions() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let result = try await f.openV2()
        #expect(result.film.video?.previousFilmId == v1.id)
        #expect(!result.warnings.contains { $0.code == "previousIgnored" })
        #expect(await f.hub.getFilm(id: result.film.id)?.video?.previousFilmId == v1.id)
    }

    @Test func testPreviousToUnknownVideoIsIgnored() async throws {
        let f = try await VVFixture.make()
        // v1 exists on disk but was never opened: it has no Shot Review data, so it is not linked.
        let result = try await f.openV2()
        #expect(result.film.video?.previousFilmId == nil)
        #expect(result.warnings.contains { $0.code == "previousIgnored" })
        // Only the link is ignored; the frame mapping itself is fine, so notes aren't marked unverified.
        #expect(result.film.video?.mappingVerified == true)
    }

    @Test func testCarriedNotesUseMatchingFrame() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let note = try await f.note(v1, frame: 3, status: .fixed)
        let v2 = try await f.openV2().film
        let carried = await f.hub.carriedNotes(for: v2.id)
        #expect(carried.map(\.note.id) == [note.id])
        #expect(carried.first?.displayVideoFrame == 5)
        #expect(carried.first?.ownerFilmId == v1.id)
        #expect(carried.first?.fromLabel == "v1")
        #expect(await f.hub.carriedNotes(for: v1.id).isEmpty)
    }

    @Test func testCarriedNotesFallBackToSameVideoFrame() async throws {
        let f = try await VVFixture.make(v2Frames: 6)
        let v1 = try await f.openV1()
        let early = try await f.note(v1, frame: 3, status: .fixed)
        let late = try await f.note(v1, frame: 9, status: .fixed)
        let v2 = try await f.openV2(map: f.mapWithoutOner()).film
        let carried = await f.hub.carriedNotes(for: v2.id)
        let byId = Dictionary(uniqueKeysWithValues: carried.map { ($0.note.id, $0.displayVideoFrame) })
        #expect(byId[early.id] == 3)
        #expect(byId[late.id] == 6, "frame 9 is past the 6-frame v2 and stays inside it")
    }

    @Test func testApprovedNotesAreNotCarried() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        var kept: Set<UUID> = []
        for status in [NoteStatus.fixed, .sent, .working, .question, .reopened] {
            kept.insert(try await f.note(v1, status: status).id)
        }
        for status in [NoteStatus.approved, .wontfix, .noted, .draft] {
            try await f.note(v1, status: status)
        }
        let v2 = try await f.openV2().film
        let carried = await f.hub.carriedNotes(for: v2.id)
        #expect(Set(carried.map(\.note.id)) == kept)
        #expect(carried.count == 5)
    }

    @Test func testReopenOnNewerVersionRecordsFrame() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let note = try await f.note(v1, frame: 3, status: .fixed)
        let v2 = try await f.openV2().film
        let reopened = try await f.hub.reopenCarriedNote(noteId: note.id, onFilmId: v2.id, reply: "still too dark")
        #expect(reopened.id == note.id)
        #expect(reopened.status == .reopened)
        #expect(reopened.shownOnFilmId == v2.id)
        #expect(reopened.shownOnVideoFrame == 5)
        // Still the owner's note, and nothing was copied to v2.
        let stored = try #require(await f.hub.getNotes(filmId: v1.id).first { $0.id == note.id })
        #expect(stored.status == .reopened && stored.shownOnVideoFrame == 5)
        #expect(stored.replies.last?.text == "still too dark")
        #expect(await f.hub.getNotes(filmId: v2.id).isEmpty)
        // A note that is not carried here cannot be reopened.
        await #expect(throws: HubServiceError.self) {
            _ = try await f.hub.reopenCarriedNote(noteId: UUID(), onFilmId: v2.id)
        }
    }

    @Test func reopenOnOwnVersionClearsShownOn() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let note = try await f.note(v1, frame: 3, status: .fixed)
        let v2 = try await f.openV2().film
        let onV2 = try await f.hub.reopenCarriedNote(noteId: note.id, onFilmId: v2.id)
        #expect(onV2.shownOnFilmId == v2.id)
        _ = try await f.hub.updateNote(
            noteId: note.id, request: UpdateNoteRequest(status: .fixed, reply: "done again"))

        let onV1 = try await f.hub.updateNote(noteId: note.id, request: UpdateNoteRequest(status: .reopened))
        #expect(onV1.shownOnFilmId == nil)
        #expect(onV1.shownOnVideoFrame == nil)
        #expect(await f.hub.getNotes(filmId: v1.id).first { $0.id == note.id }?.shownOnFilmId == nil)

        let response = try await f.hub.sendNotes(filmId: v1.id)
        #expect(response.sentNotes.map(\.id) == [note.id])
        let images = try #require(response.imagePaths[note.id.uuidString])
        #expect(frameShown(try loadImage(images.cleanPath)) == 3, "v1's own frame 3, not v2's frame 5")
    }

    @Test func testSendOnNewerVersionIncludesCarried() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let note = try await f.note(v1, frame: 3, status: .fixed)
        let v2 = try await f.openV2().film
        try await f.hub.reopenCarriedNote(noteId: note.id, onFilmId: v2.id)

        let response = try await f.hub.sendNotes(filmId: v2.id)
        #expect(response.sentNotes.map(\.id) == [note.id])
        let images = try #require(response.imagePaths[note.id.uuidString])
        #expect(frameShown(try loadImage(images.cleanPath)) == 5, "v2's frame 5, not v1's frame 3")
        #expect(await f.hub.getNotes(filmId: v1.id).first { $0.id == note.id }?.status == .sent)

        // Claude's shot_wait on v2 receives it, described by v2.
        let wait = await f.hub.waitForEvents(filmId: v2.id, seconds: 1)
        #expect(wait.notes.map(\.id) == [note.id])
        let context = try #require(wait.videoContext?[note.id.uuidString])
        #expect(context.videoPath == f.v2.path)
        #expect(context.videoFrame == 5)
        #expect(context.sources.first?.blendFrame == 3)
        #expect(wait.noteImagePaths[note.id.uuidString]?.cleanPath == images.cleanPath)
        #expect(await f.hub.getNotes(filmId: v1.id).first { $0.id == note.id }?.status == .working)

        // Nothing is sent twice.
        #expect(try await f.hub.sendNotes(filmId: v2.id).sentNotes.isEmpty)
    }

    @Test func testPreviousPointingToSelfIsIgnored() async throws {
        let f = try await VVFixture.make()
        let result = try await f.openV2(map: f.map2(previous: "Voltik_test_v2.mov"))
        #expect(result.film.video?.previousFilmId == nil)
        #expect(result.warnings.contains { $0.code == "previousIgnored" })

        // A loop: v2 follows v1, so v1 may not follow v2 back.
        let v1 = try await f.openV1()
        let v2 = try await f.openV2().film
        #expect(v2.video?.previousFilmId == v1.id)
        let back = try await f.openV1(map: f.map1(previous: "../test_v2/Voltik_test_v2.mov"))
        #expect(back.video?.previousFilmId == nil)
        #expect(await f.hub.getFilm(id: v1.id)?.video?.warnings.contains { $0.code == "previousIgnored" } == true)
        #expect(await f.hub.carriedNotes(for: v1.id).isEmpty)
    }

    @Test func testGroupsAndDisplayName() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let v2 = try await f.openV2().film
        let lone = f.root.appendingPathComponent("Films/Lone.mov")
        try FileManager.default.copyItem(at: f.v1, to: lone)
        let loneFilm = try await f.hub.openVideo(at: lone.path, map: nil).film

        let films = await f.hub.getFilms()
        // Passed newest first: the group still lists oldest first.
        let groups = VideoVersions.groups([loneFilm, v2, v1] .compactMap { film in films.first { $0.id == film.id } })
        #expect(groups.count == 2)
        #expect(groups[0].map(\.name) == ["Lone"])
        #expect(groups[1].map(\.id) == [v1.id, v2.id])
        #expect(VideoVersions.displayName(groups[1]) == "Voltik_test · v1, v2")
        #expect(VideoVersions.displayName(groups[0]) == "Lone")
    }

    @Test func testFixComparisonBeforeOnly() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let note = try await f.note(v1, frame: 3, status: .fixed)
        let comparison = try await VideoFixComparison.images(note: note, owner: v1, shownOn: nil)
        #expect(frameShown(comparison.before) == 3)
        #expect(comparison.after == nil)
    }

    @Test func testFixComparisonBeforeAndAfter() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let note = try await f.note(v1, frame: 3, status: .fixed)
        let v2 = try await f.openV2().film
        let comparison = try await VideoFixComparison.images(note: note, owner: v1, shownOn: v2)
        #expect(frameShown(comparison.before) == 3)
        #expect(frameShown(try #require(comparison.after)) == 5)

        try FileManager.default.removeItem(at: f.v2)
        await #expect(throws: NoteImageCompositorError.self) {
            _ = try await VideoFixComparison.images(note: note, owner: v1, shownOn: v2)
        }
    }

    @Test func testFallbackFrameCarriesHonestMapNotice() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let note = try await f.note(v1, frame: 3, status: .fixed)
        let v2 = try await f.openV2(map: f.mapWithoutOner()).film
        let carried = try #require(await f.hub.carriedNotes(for: v2.id).first)
        #expect(!carried.matched)
        try await f.hub.reopenCarriedNote(noteId: note.id, onFilmId: v2.id)
        _ = try await f.hub.sendNotes(filmId: v2.id)
        let wait = await f.hub.waitForEvents(filmId: v2.id, seconds: 1)
        let context = try #require(wait.videoContext?[note.id.uuidString])
        #expect(context.mapNotice == "ONER_final.blend isn't in v2; v2 f 3 comes from OTHER.blend f 3")
        #expect(context.sources.first?.blend == f.oner.path)
        #expect(context.videoPath == f.v2.path && context.videoFrame == 3)
    }

    @Test func testFallbackFrameOnUnmappedFrameNotice() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let note = try await f.note(v1, frame: 3, status: .fixed)
        let short = VideoMap(previous: VVFixture.previousPath, segments: [
            VideoMapSegment(name: "A", videoStart: 1, videoEnd: 2, sources: [VideoMapSource(blend: f.other.path, blendStart: 1)]),
        ])
        let v2 = try await f.openV2(map: short).film
        let reopened = try await f.hub.reopenCarriedNote(noteId: note.id, onFilmId: v2.id)
        #expect(reopened.mapNotice == "ONER_final.blend isn't in v2; v2 f 3 isn't mapped")
    }

    @Test func testMatchedCarriedNoteHasNoMapNotice() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let note = try await f.note(v1, frame: 3, status: .fixed)
        let v2 = try await f.openV2().film
        #expect(await f.hub.carriedNotes(for: v2.id).first?.matched == true)
        #expect(try await f.hub.reopenCarriedNote(noteId: note.id, onFilmId: v2.id).mapNotice == nil)
    }

    @Test func testRequeueRevertsCarriedNote() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let note = try await f.note(v1, frame: 3, status: .fixed)
        let v2 = try await f.openV2().film
        try await f.hub.reopenCarriedNote(noteId: note.id, onFilmId: v2.id)
        _ = try await f.hub.sendNotes(filmId: v2.id)
        let wait = await f.hub.waitForEvents(filmId: v2.id, seconds: 1)
        #expect(await f.hub.getNotes(filmId: v1.id).first { $0.id == note.id }?.status == .working)
        #expect(await f.hub.requeueDelivery(id: try #require(wait.deliveryId)))
        #expect(await f.hub.getNotes(filmId: v1.id).first { $0.id == note.id }?.status == .sent)
        let again = await f.hub.waitForEvents(filmId: v2.id, seconds: 1)
        #expect(again.notes.map(\.id) == [note.id])
    }

    @Test func testCarriedNoteIsDeliveredOnlyThroughItsShownOnFilm() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let carriedNote = try await f.note(v1, frame: 3, status: .fixed)
        let other = try await f.note(v1, frame: 4, status: .fixed)
        let v2 = try await f.openV2().film
        try await f.hub.reopenCarriedNote(noteId: carriedNote.id, onFilmId: v2.id)
        _ = try await f.hub.sendNotes(filmId: v2.id)
        // v1 gets an approval event; its drain must not sweep up the note sent from v2.
        _ = try await f.hub.updateNote(noteId: other.id, request: UpdateNoteRequest(status: .approved))
        let v1Wait = await f.hub.waitForEvents(filmId: v1.id, seconds: 1)
        #expect(v1Wait.notes.map(\.id) == [other.id])
        #expect(await f.hub.getNotes(filmId: v1.id).first { $0.id == carriedNote.id }?.status == .sent)
        let v2Wait = await f.hub.waitForEvents(filmId: v2.id, seconds: 1)
        #expect(v2Wait.notes.map(\.id) == [carriedNote.id])
        let v2Again = await f.hub.waitForEvents(filmId: v2.id, seconds: 1)
        #expect(!v2Again.hasEvents && v2Again.notes.isEmpty)
    }

    @Test func testCarriedNoteReopenedOnNewerVersionSendsOnlyFromThere() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let carried = try await f.note(v1, frame: 3, status: .fixed)
        let ownDraft = try await f.note(v1, frame: 4, status: .draft, text: "v1's own")
        let v2 = try await f.openV2().film
        try await f.hub.reopenCarriedNote(noteId: carried.id, onFilmId: v2.id)

        // v1's Send leaves the note reopened on v2 alone; v1's own draft still goes.
        let fromV1 = try await f.hub.sendNotes(filmId: v1.id)
        #expect(fromV1.sentNotes.map(\.id) == [ownDraft.id])
        #expect(fromV1.imagePaths[carried.id.uuidString] == nil)
        #expect(await f.hub.getNotes(filmId: v1.id).first { $0.id == carried.id }?.status == .reopened)

        // v2's Send delivers it, once.
        #expect(try await f.hub.sendNotes(filmId: v2.id).sentNotes.map(\.id) == [carried.id])
        #expect(try await f.hub.sendNotes(filmId: v2.id).sentNotes.isEmpty)
        #expect(try await f.hub.sendNotes(filmId: v1.id).sentNotes.isEmpty)
    }

    @Test func testNoteShownOnARemovedVersionSendsFromItsOwn() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let carried = try await f.note(v1, frame: 3, status: .fixed)
        let v2 = try await f.openV2().film
        try await f.hub.reopenCarriedNote(noteId: carried.id, onFilmId: v2.id)
        try await f.hub.removeFilm(filmId: v2.id)

        // With v2 gone nothing else can send it: v1 does, instead of holding it forever.
        #expect(try await f.hub.sendNotes(filmId: v1.id).sentNotes.map(\.id) == [carried.id])
    }

    @Test func testOnlyClosedOrStuckNotesCanBeReopenedOnNewerVersion() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        // Stuck notes (sent, working, question) Claude isn't holding reopen like closed ones do.
        var stuck: [UUID] = []
        for status in [NoteStatus.sent, .working, .question] {
            stuck.append(try await f.note(v1, status: status).id)
        }
        // A note already reopened can't be reopened again.
        let reopened = try await f.note(v1, status: .reopened)
        let v2 = try await f.openV2().film
        for id in stuck {
            let note = try await f.hub.reopenCarriedNote(noteId: id, onFilmId: v2.id)
            #expect(note.status == .reopened)
            #expect(note.shownOnFilmId == v2.id)
        }
        await #expect(throws: HubServiceError.self) {
            _ = try await f.hub.reopenCarriedNote(noteId: reopened.id, onFilmId: v2.id)
        }
        #expect(await f.hub.getNotes(filmId: v1.id).first { $0.id == reopened.id }?.shownOnFilmId == nil)
    }

    // MARK: Chains of three versions (I2)

    @Test func noteReopenedOnV2IsCarriedToV3() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let note = try await f.note(v1, frame: 3, status: .fixed)
        let v2 = try await f.openV2().film
        try await f.hub.reopenCarriedNote(noteId: note.id, onFilmId: v2.id, reply: "still too dark")
        #expect(try await f.hub.sendNotes(filmId: v2.id).sentNotes.map(\.id) == [note.id])
        _ = await f.hub.waitForEvents(filmId: v2.id, seconds: 1)
        _ = try await f.hub.updateNote(noteId: note.id, request: UpdateNoteRequest(status: .fixed, reply: "brighter now"))

        let v3 = try await f.openV3()
        #expect(v3.video?.previousFilmId == v2.id)
        let films = await f.hub.getFilms()
        let stored = try #require(await f.hub.getNotes(filmId: v1.id).first { $0.id == note.id })
        #expect(VideoVersions.isSentFromNewerVersion(stored, ownerId: v1.id, films: films))

        // Shown on the newest version only, at v3's matching frame.
        let carried = try #require(await f.hub.carriedNotes(for: v3.id).first { $0.note.id == note.id })
        #expect(carried.ownerFilmId == v1.id && carried.fromLabel == "v1")
        #expect(carried.displayVideoFrame == 7 && carried.matched)
        #expect(await f.hub.carriedNotes(for: v2.id).isEmpty)

        // Check Fixes on v3: Before is v1's frame, After is v3's frame (the one with the fix).
        let v3Film = try #require(await f.hub.getFilm(id: v3.id))
        let comparison = try await VideoFixComparison.images(note: carried.note, owner: v1, shownOn: v3Film)
        #expect(frameShown(comparison.before) == 3)
        #expect(frameShown(try #require(comparison.after)) == 7)

        // Reopened again on v3, it sends from v3 only, with v3's frame.
        let reopened = try await f.hub.reopenCarriedNote(noteId: note.id, onFilmId: v3.id)
        #expect(reopened.shownOnFilmId == v3.id && reopened.shownOnVideoFrame == 7)
        #expect(try await f.hub.sendNotes(filmId: v1.id).sentNotes.isEmpty)
        #expect(try await f.hub.sendNotes(filmId: v2.id).sentNotes.isEmpty)
        let fromV3 = try await f.hub.sendNotes(filmId: v3.id)
        #expect(fromV3.sentNotes.map(\.id) == [note.id])
        let images = try #require(fromV3.imagePaths[note.id.uuidString])
        #expect(frameShown(try loadImage(images.cleanPath)) == 7)
        let wait = await f.hub.waitForEvents(filmId: v3.id, seconds: 1)
        #expect(wait.notes.map(\.id) == [note.id])
        #expect(wait.videoContext?[note.id.uuidString]?.videoPath.hasSuffix("Voltik_test_v3.mov") == true)
        #expect(wait.videoContext?[note.id.uuidString]?.videoFrame == 7)
    }

    @Test func fixedV1NoteSkipsUncheckedV2AndShowsOnV3() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let note = try await f.note(v1, frame: 3, status: .fixed)
        let v2 = try await f.openV2().film
        let v3 = try await f.openV3()
        #expect(await f.hub.carriedNotes(for: v2.id).isEmpty)
        let carried = try #require(await f.hub.carriedNotes(for: v3.id).first)
        #expect(carried.note.id == note.id && carried.displayVideoFrame == 7)
        // Approving it on v3 approves the same note in v1.
        _ = try await f.hub.updateNote(filmId: carried.ownerFilmId, noteId: note.id, request: UpdateNoteRequest(status: .approved))
        #expect(await f.hub.carriedNotes(for: v3.id).isEmpty)
    }

    /// A note reopened on v2 but not sent yet when v3 arrives moves to v3, and v3's Send delivers it
    /// with v3's frame (it is never stuck between versions).
    @Test func unsentReopenOnV2SendsFromV3() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let note = try await f.note(v1, frame: 3, status: .fixed)
        let v2 = try await f.openV2().film
        try await f.hub.reopenCarriedNote(noteId: note.id, onFilmId: v2.id)
        let v3 = try await f.openV3()

        #expect(try await f.hub.sendNotes(filmId: v2.id).sentNotes.isEmpty)
        #expect(try await f.hub.sendNotes(filmId: v1.id).sentNotes.isEmpty)
        let fromV3 = try await f.hub.sendNotes(filmId: v3.id)
        #expect(fromV3.sentNotes.map(\.id) == [note.id])
        #expect(frameShown(try loadImage(try #require(fromV3.imagePaths[note.id.uuidString]).cleanPath)) == 7)
        let stored = try #require(await f.hub.getNotes(filmId: v1.id).first { $0.id == note.id })
        #expect(stored.status == .sent && stored.shownOnFilmId == v3.id && stored.shownOnVideoFrame == 7)

        let wait = await f.hub.waitForEvents(filmId: v3.id, seconds: 1)
        #expect(wait.notes.map(\.id) == [note.id])
        #expect(await f.hub.getNotes(filmId: v1.id).first { $0.id == note.id }?.status == .working)
    }

    // MARK: One rule for send and delivery (minor 2), unplugged newer version (I3)

    @Test func noteSentFromARemovedVersionIsDeliveredByItsOwn() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let carried = try await f.note(v1, frame: 3, status: .fixed)
        let other = try await f.note(v1, frame: 4, status: .fixed)
        let v2 = try await f.openV2().film
        try await f.hub.reopenCarriedNote(noteId: carried.id, onFilmId: v2.id)
        _ = try await f.hub.sendNotes(filmId: v2.id)
        try await f.hub.removeFilm(filmId: v2.id)

        // v2's channel is gone with it: v1's next delivery picks the sent note up instead of leaving it "Sent".
        _ = try await f.hub.updateNote(noteId: other.id, request: UpdateNoteRequest(status: .approved))
        let wait = await f.hub.waitForEvents(filmId: v1.id, seconds: 1)
        #expect(Set(wait.notes.map(\.id)) == [carried.id, other.id])
        #expect(await f.hub.getNotes(filmId: v1.id).first { $0.id == carried.id }?.status == .working)
    }

    @Test func v1SendsWhileV2IsAnUnpluggedPlaceholder() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let note = try await f.note(v1, frame: 3, status: .fixed)
        let v2 = try await f.openV2().film
        try await f.hub.reopenCarriedNote(noteId: note.id, onFilmId: v2.id)

        // Restart with v2's drive unplugged: v2 is an unlinked placeholder.
        let v2Dir = f.v2.deletingLastPathComponent()
        let away = f.root.appendingPathComponent("Away", isDirectory: true)
        try FileManager.default.moveItem(at: v2Dir, to: away)
        let hub2 = HubService(
            paths: AppPaths(appSupportDir: f.root.appendingPathComponent("AppSupport", isDirectory: true)),
            detector: VVNoDetector(), portRange: 0...0,
            trashItem: { try FileManager.default.removeItem(at: $0) }
        )
        await hub2.loadStateWithoutHTTP(startRenderProcessing: false)
        #expect(await hub2.getFilm(id: v2.id)?.video?.missing == true)

        // v1's Send no longer fails with "Connect the drive": it sends from v1, with v1's frame.
        let response = try await hub2.sendNotes(filmId: v1.id)
        #expect(response.sentNotes.map(\.id) == [note.id])
        #expect(frameShown(try loadImage(try #require(response.imagePaths[note.id.uuidString]).cleanPath)) == 3)
        let stored = try #require(await hub2.getNotes(filmId: v1.id).first { $0.id == note.id })
        #expect(stored.shownOnFilmId == nil)
        let wait = await hub2.waitForEvents(filmId: v1.id, seconds: 1)
        #expect(wait.notes.map(\.id) == [note.id])
        #expect(wait.videoContext?[note.id.uuidString]?.videoFrame == 3)

        // The drive comes back: v2 reloads with its link to v1.
        try FileManager.default.moveItem(at: away, to: v2Dir)
        let back = try #require(try await hub2.reloadVideoIfBack(filmId: v2.id))
        #expect(back.video?.previousFilmId == v1.id && back.shots.count == 2)
    }

    /// S1: v1 and v2 come from another Mac. An unconfirmed v1 note that was sent from v2 must not
    /// reach Claude through v2's channel until Duvan confirms it.
    @Test func unconfirmedImportedNoteIsNotDeliveredThroughNewerVersion() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        let note = try await f.note(v1, frame: 3, status: .fixed)
        let v2 = try await f.openV2().film
        try await f.hub.reopenCarriedNote(noteId: note.id, onFilmId: v2.id)
        _ = try await f.hub.sendNotes(filmId: v2.id)
        #expect(await f.hub.getNotes(filmId: v1.id).first { $0.id == note.id }?.status == .sent)

        // This Mac opens both versions (same ids, its own library and trust): their notes are imported.
        let hub2 = HubService(
            paths: AppPaths(appSupportDir: f.root.appendingPathComponent("OtherMac", isDirectory: true)),
            detector: VVNoDetector(), portRange: 0...0,
            trashItem: { try FileManager.default.removeItem(at: $0) }
        )
        await hub2.loadStateWithoutHTTP(startRenderProcessing: false)
        _ = try await hub2.openVideo(at: f.v1.path, map: nil)
        let otherV2 = try await hub2.openVideo(at: f.v2.path, map: nil).film
        #expect(otherV2.id == v2.id && otherV2.video?.previousFilmId == v1.id)
        let imported = try #require(await hub2.getNotes(filmId: v1.id).first { $0.id == note.id })
        #expect(imported.isUnconfirmedImport && imported.status == .sent && imported.shownOnFilmId == v2.id)

        // Duvan sends a note of his own on v2: the drain must leave the imported one alone.
        let shot = try #require(otherV2.shots.first)
        let own = try await hub2.createNote(filmId: v2.id, shotId: shot.id, blendFrame: 2, filmFrame: 1, text: "mine")
        _ = try await hub2.sendNotes(filmId: v2.id)
        let wait = await hub2.waitForEvents(filmId: v2.id, seconds: 1)
        #expect(wait.notes.map(\.id) == [own.id])
        #expect(await hub2.getNotes(filmId: v1.id).first { $0.id == note.id }?.status == .sent)
    }

    // MARK: Real reasons (minor 6)

    @Test func frameOutOfRangeSaysSoInsteadOfConnectTheDrive() async throws {
        let f = try await VVFixture.make()
        let v1 = try await f.openV1()
        var note = try await f.note(v1, frame: 3, status: .fixed)
        note.blendFrame = 40
        do {
            _ = try await VideoFixComparison.images(note: note, owner: v1, shownOn: nil)
            Issue.record("expected an error")
        } catch let NoteImageCompositorError.videoFrameUnreadable(_, reason) {
            #expect(reason.contains("frame 40 is past its end"))
        } catch {
            Issue.record("wrong error \(error)")
        }
    }
}
