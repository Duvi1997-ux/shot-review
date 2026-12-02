import Foundation
@testable import ShotReviewCore
import Testing

@Suite("Note archive")
struct NoteArchiveTests {
    @Test func archiveRules() {
        let fixed = Note(shotId: UUID(), blendFrame: 1, filmFrame: 0, text: "a", status: .fixed)
        #expect(fixed.canBeArchived(heldByClaude: true))
        var working = fixed; working.status = .working
        #expect(!working.canBeArchived(heldByClaude: true))
        #expect(working.canBeArchived(heldByClaude: false))
        #expect(working.canBeReopened(heldByClaude: false))
        #expect(!working.canBeReopened(heldByClaude: true))
        var draft = fixed; draft.status = .draft
        #expect(!draft.canBeArchived(heldByClaude: false))
        var reopened = fixed; reopened.status = .reopened
        #expect(!reopened.canBeArchived(heldByClaude: false))
        var imported = fixed; imported.imported = true
        #expect(!imported.canBeArchived(heldByClaude: false))
    }

    @Test func archiveFileRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sr-archive-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let blend = root.appendingPathComponent("Film.blend").path
        let store = FilmStore(paths: AppPaths(appSupportDir: root))
        #expect(store.loadArchivedNotes(mainBlendPath: blend).isEmpty)
        var note = Note(shotId: UUID(), blendFrame: 3, filmFrame: 2, text: "old", status: .fixed)
        // The store writes ISO-8601 dates (whole seconds), so use whole-second dates to compare equal.
        note.createdAt = Date(timeIntervalSince1970: 500)
        note.archivedAt = Date(timeIntervalSince1970: 1_000)
        try store.saveArchivedNotes([note], mainBlendPath: blend)
        #expect(AppPaths.notesArchiveJSONURL(forMainBlendPath: blend).lastPathComponent == "notes-archive.json")
        #expect(store.loadArchivedNotes(mainBlendPath: blend) == [note])
        // Live notes.json never gains the key.
        try store.saveNotes([Note(shotId: UUID(), blendFrame: 1, filmFrame: 0, text: "live")], mainBlendPath: blend)
        let raw = try String(contentsOf: AppPaths.notesJSONURL(forMainBlendPath: blend), encoding: .utf8)
        #expect(!raw.contains("archivedAt"))
    }

    // MARK: - Hub archive

    @Test func archiveAllDoneOnFreshFilm() async throws {
        let f = try await ArchiveFixture.make()
        defer { f.cleanup() }
        let a = try await f.note("a", status: .fixed)
        let b = try await f.note("b", status: .fixed)
        let c = try await f.note("c", status: .noted)
        let draft = try await f.note("draft")

        let archived = try await f.hub.archiveDoneNotes(filmId: f.film.id)
        #expect(Set(archived.map(\.id)) == [a.id, b.id, c.id])
        #expect(try await f.hub.listNotes(filmId: f.film.id).map(\.id) == [draft.id])
        let stored = await f.hub.archivedNotes(for: f.film.id)
        #expect(stored.count == 3)
        #expect(stored.allSatisfy { $0.archivedAt != nil })
        let counts = try await f.hub.getFilmDetail(id: f.film.id).noteCounts
        #expect(counts["fixed"] == 0)
        #expect(counts["noted"] == 0)
        #expect(counts["draft"] == 1)
        #expect(FileManager.default.fileExists(atPath: AppPaths.notesArchiveJSONURL(forMainBlendPath: f.film.mainBlendPath).path))
    }

    @Test func archiveRefusesDraftAndHeldNotes() async throws {
        let f = try await ArchiveFixture.make()
        defer { f.cleanup() }
        let draft = try await f.note("draft")
        do {
            try await f.hub.archiveNotes(filmId: f.film.id, noteIds: [draft.id])
            Issue.record("Expected archiving a draft to fail")
        } catch {
            #expect(error.localizedDescription == "Only finished notes, or notes Claude isn't working on, can be archived.")
        }
        _ = try await f.hub.sendNotes(filmId: f.film.id)
        _ = await f.hub.waitForEvents(filmId: f.film.id, seconds: 1)
        let held = try #require(await f.hub.getNotes(filmId: f.film.id).first)
        #expect(held.status == .working)
        #expect(await f.hub.heldNoteIds(for: f.film.id).contains(held.id))
        await #expect(throws: HubServiceError.self) {
            try await f.hub.archiveNotes(filmId: f.film.id, noteIds: [held.id])
        }
        _ = try await f.hub.updateNote(noteId: held.id, request: UpdateNoteRequest(status: .fixed, reply: "done"))
        let archived = try await f.hub.archiveNotes(filmId: f.film.id, noteIds: [held.id])
        #expect(archived.map(\.id) == [held.id])
    }

    @Test func stuckNoteArchivesAndRestoresAsReopened() async throws {
        let f = try await ArchiveFixture.make()
        defer { f.cleanup() }
        let note = try await f.note("stuck")
        _ = try await f.hub.sendNotes(filmId: f.film.id)
        _ = await f.hub.waitForEvents(filmId: f.film.id, seconds: 1)
        // A new hub on the same data: the note is still `.working` but no delivery is held.
        let hub2 = f.makeHub()
        await hub2.loadStateWithoutHTTP(startRenderProcessing: false)
        let film = try await hub2.openFilm(at: f.blend.path, focusUI: false)
        #expect(try await hub2.listNotes(filmId: film.id).first?.status == .working)
        #expect(await hub2.heldNoteIds(for: film.id).isEmpty)

        let archived = try await hub2.archiveNotes(filmId: film.id, noteIds: [note.id])
        #expect(archived.count == 1)
        let restored = try await hub2.unarchiveNotes(filmId: film.id, noteIds: [note.id])
        let back = try #require(restored.first)
        #expect(back.status == .reopened)
        #expect(back.archivedAt == nil)
        #expect(await hub2.archivedNotes(for: film.id).isEmpty)
        #expect(try await hub2.listNotes(filmId: film.id).first?.status == .reopened)
    }

    @Test func archiveSkipsMissingIds() async throws {
        let f = try await ArchiveFixture.make()
        defer { f.cleanup() }
        let fixed = try await f.note("a", status: .fixed)
        let archived = try await f.hub.archiveNotes(filmId: f.film.id, noteIds: [UUID(), fixed.id])
        #expect(archived.count == 1)
        let restored = try await f.hub.unarchiveNotes(filmId: f.film.id, noteIds: [UUID()])
        #expect(restored.isEmpty)
    }

    @Test func archivedNotesLeaveCarryAndSend() async throws {
        // (a) A fixed note on v1 is carried to v2 until archived.
        let root = VideoTestFixtures.testRoot("NoteArchiveTests")
        defer { try? FileManager.default.removeItem(at: root) }
        let films = root.appendingPathComponent("Films", isDirectory: true)
        let dir1 = films.appendingPathComponent("test_v1", isDirectory: true)
        let dir2 = films.appendingPathComponent("test_v2", isDirectory: true)
        for dir in [dir1, dir2] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let v1 = dir1.appendingPathComponent("Voltik_test_v1.mov")
        let v2 = dir2.appendingPathComponent("Voltik_test_v2.mov")
        try FileManager.default.copyItem(at: try await VideoTestFixtures.MovieCache.shared.movie(frames: 10), to: v1)
        try FileManager.default.copyItem(at: try await VideoTestFixtures.MovieCache.shared.movie(frames: 10), to: v2)
        let oner = films.appendingPathComponent("ONER_final.blend")
        try Data().write(to: oner)
        let hub = HubService(
            paths: AppPaths(appSupportDir: root.appendingPathComponent("AppSupport", isDirectory: true)),
            detector: ArchiveNoDetector(),
            portRange: 0...0,
            trashItem: { try FileManager.default.removeItem(at: $0) }
        )
        await hub.loadStateWithoutHTTP(startRenderProcessing: false)
        let map1 = VideoMap(previous: nil, segments: [
            VideoMapSegment(name: "ONER", videoStart: 1, videoEnd: 10, sources: [VideoMapSource(blend: oner.path, blendStart: 1)]),
        ])
        let map2 = VideoMap(previous: "../test_v1/Voltik_test_v1.mov", segments: [
            VideoMapSegment(name: "ONER", videoStart: 1, videoEnd: 10, sources: [VideoMapSource(blend: oner.path, blendStart: 1)]),
        ])
        let film1 = try await hub.openVideo(at: v1.path, map: map1).film
        let film2 = try await hub.openVideo(at: v2.path, map: map2).film
        let shot = try #require(film1.shots.first { $0.name == "ONER" })
        let note = try await hub.createNote(filmId: film1.id, shotId: shot.id, blendFrame: 3, filmFrame: 3, text: "fix")
        _ = try await hub.updateNote(noteId: note.id, request: UpdateNoteRequest(status: .sent))
        _ = try await hub.updateNote(noteId: note.id, request: UpdateNoteRequest(status: .fixed, reply: "done"))
        #expect(await hub.carriedNotes(for: film2.id).map(\.note.id) == [note.id])
        try await hub.archiveNotes(filmId: film1.id, noteIds: [note.id])
        #expect(await hub.carriedNotes(for: film2.id).isEmpty)

        // (b) A sent, undelivered note can be archived and then nothing is delivered.
        let f = try await ArchiveFixture.make()
        defer { f.cleanup() }
        let sentNote = try await f.note("sent")
        _ = try await f.hub.sendNotes(filmId: f.film.id)
        #expect(try await f.hub.listNotes(filmId: f.film.id).first?.status == .sent)
        let archived = try await f.hub.archiveNotes(filmId: f.film.id, noteIds: [sentNote.id])
        #expect(archived.count == 1)
        let resend = try await f.hub.sendNotes(filmId: f.film.id)
        #expect(resend.sentNotes.isEmpty)
        let delivered = await f.hub.waitForEvents(filmId: f.film.id, seconds: 1)
        #expect(delivered.notes.isEmpty)
    }

    @Test func updateArchivedNoteFails() async throws {
        let f = try await ArchiveFixture.make()
        defer { f.cleanup() }
        let fixed = try await f.note("a", status: .fixed)
        try await f.hub.archiveNotes(filmId: f.film.id, noteIds: [fixed.id])
        do {
            _ = try await f.hub.updateNote(filmId: nil, noteId: fixed.id, request: UpdateNoteRequest(status: .fixed, reply: "x"))
            Issue.record("Expected updating an archived note to fail")
        } catch {
            #expect(error.localizedDescription.contains("archived"))
        }
    }

    @Test func deleteArchivedNoteTrashesPictures() async throws {
        let recorder = TrashRecorder()
        let f = try await ArchiveFixture.make(trash: { recorder.add($0) })
        defer { f.cleanup() }
        let fixed = try await f.note("a", status: .fixed)
        let annotated = AppPaths.noteCompositedPNGURL(forMainBlendPath: f.film.mainBlendPath, noteId: fixed.id)
        let clean = AppPaths.noteCleanPNGURL(forMainBlendPath: f.film.mainBlendPath, noteId: fixed.id)
        try FileManager.default.createDirectory(at: annotated.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("png".utf8).write(to: annotated)
        try Data("png".utf8).write(to: clean)
        try await f.hub.archiveNotes(filmId: f.film.id, noteIds: [fixed.id])
        try await f.hub.deleteArchivedNote(filmId: f.film.id, noteId: fixed.id)
        #expect(Set(recorder.urls.map(\.path)) == [annotated.path, clean.path])
        #expect(await f.hub.archivedNotes(for: f.film.id).isEmpty)
        #expect(FilmStore(paths: f.paths).loadArchivedNotes(mainBlendPath: f.film.mainBlendPath).isEmpty)
    }

    @Test func foreignArchiveStaysImported() async throws {
        let f = try await ArchiveFixture.make(openFilm: false)
        defer { f.cleanup() }
        var foreign = Note(shotId: UUID(), blendFrame: 1, filmFrame: 0, text: "from elsewhere", status: .fixed)
        foreign.archivedAt = Date(timeIntervalSince1970: 1_000)
        try FilmStore(paths: f.paths).saveArchivedNotes([foreign], mainBlendPath: f.blend.path)
        let film = try await f.hub.openFilm(at: f.blend.path, focusUI: false)

        #expect(await f.hub.archivedNotes(for: film.id).first?.imported == true)
        let restored = try await f.hub.unarchiveNotes(filmId: film.id, noteIds: [foreign.id])
        #expect(restored.first?.imported == true)
        // Claude's view leaves out notes that are still unconfirmed imports.
        #expect(try await f.hub.listNotes(filmId: film.id).isEmpty)
    }

    @Test func unreadableArchiveIsKeptAside() async throws {
        let f = try await ArchiveFixture.make(openFilm: false)
        defer { f.cleanup() }
        let url = AppPaths.notesArchiveJSONURL(forMainBlendPath: f.blend.path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json at all".utf8).write(to: url)
        let film = try await f.hub.openFilm(at: f.blend.path, focusUI: false)

        #expect(await f.hub.archivedNotes(for: film.id).isEmpty)
        let aside = url.deletingLastPathComponent().appendingPathComponent("notes-archive.unreadable.json")
        #expect(try String(contentsOf: aside, encoding: .utf8) == "not json at all")
        #expect(!FileManager.default.fileExists(atPath: url.path))
        // A later archive writes a new file and leaves the kept copy alone.
        let shot = try #require(film.shots.first)
        let note = try await f.hub.createNote(filmId: film.id, shotId: shot.id, blendFrame: 2, filmFrame: 1, text: "x")
        _ = try await f.hub.sendNotes(filmId: film.id)
        _ = await f.hub.waitForEvents(filmId: film.id, seconds: 1)
        _ = try await f.hub.updateNote(noteId: note.id, request: UpdateNoteRequest(status: .fixed, reply: "done"))
        try await f.hub.archiveNotes(filmId: film.id, noteIds: [note.id])
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(try String(contentsOf: aside, encoding: .utf8) == "not json at all")

        // A second unreadable file keeps both copies.
        try Data("second bad file".utf8).write(to: url)
        let hub2 = f.makeHub()
        await hub2.loadStateWithoutHTTP(startRenderProcessing: false)
        _ = try await hub2.openFilm(at: f.blend.path, focusUI: false)
        let names = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
            .filter { $0.hasPrefix("notes-archive.unreadable") }
        #expect(names.count == 2)
        #expect(try String(contentsOf: aside, encoding: .utf8) == "not json at all")
        let contents = try names.map { try String(contentsOf: url.deletingLastPathComponent().appendingPathComponent($0), encoding: .utf8) }
        #expect(Set(contents) == ["not json at all", "second bad file"])
    }

    @Test func noteInBothFilesLivesOnlyInArchive() async throws {
        let f = try await ArchiveFixture.make()
        defer { f.cleanup() }
        let fixed = try await f.note("a", status: .fixed)
        let keep = try await f.note("keep")
        // An interrupted archive: the note is in notes.json and in the archive.
        var copy = fixed
        copy.archivedAt = Date(timeIntervalSince1970: 1_000)
        try FilmStore(paths: f.paths).saveArchivedNotes([copy], mainBlendPath: f.blend.path)
        let hub2 = f.makeHub()
        await hub2.loadStateWithoutHTTP(startRenderProcessing: false)
        let film = try await hub2.openFilm(at: f.blend.path, focusUI: false)
        #expect(await hub2.archivedNotes(for: film.id).map(\.id) == [fixed.id])
        #expect(try await hub2.listNotes(filmId: film.id).map(\.id) == [keep.id])
    }

    @Test func archivedSentNoteIsNotDeliveredAfterRestore() async throws {
        let f = try await ArchiveFixture.make()
        defer { f.cleanup() }
        let note = try await f.note("sent")
        _ = try await f.hub.sendNotes(filmId: f.film.id)
        try await f.hub.archiveNotes(filmId: f.film.id, noteIds: [note.id])
        let restored = try await f.hub.unarchiveNotes(filmId: f.film.id, noteIds: [note.id])
        #expect(restored.first?.status == .reopened)
        let delivered = await f.hub.waitForEvents(filmId: f.film.id, seconds: 1)
        #expect(delivered.notes.isEmpty)
        #expect(try await f.hub.listNotes(filmId: f.film.id).first?.status == .reopened)
    }

    @Test func staleInboxEventNeverDeliversRestoredOrReopenedNote() async throws {
        let f = try await ArchiveFixture.make()
        defer { f.cleanup() }
        // (a) A delivered note is fixed and archived; the delivery is put back, so its event names the
        // archived note again. Restoring it must not let Claude receive it.
        let note = try await f.note("a")
        _ = try await f.hub.sendNotes(filmId: f.film.id)
        let first = await f.hub.waitForEvents(filmId: f.film.id, seconds: 1)
        let deliveryId = try #require(first.deliveryId)
        _ = try await f.hub.updateNote(noteId: note.id, request: UpdateNoteRequest(status: .fixed, reply: "done"))
        try await f.hub.archiveNotes(filmId: f.film.id, noteIds: [note.id])
        #expect(await f.hub.requeueDelivery(id: deliveryId))
        #expect(await f.hub.getChannel(filmId: f.film.id).inbox.contains { $0.noteIds.contains(note.id) })
        _ = try await f.hub.unarchiveNotes(filmId: f.film.id, noteIds: [note.id])
        #expect(await !f.hub.getChannel(filmId: f.film.id).inbox.contains { $0.noteIds.contains(note.id) })
        let afterRestore = await f.hub.waitForEvents(filmId: f.film.id, seconds: 1)
        #expect(afterRestore.notes.isEmpty)

        // (b) A note named by an event waiting in the inbox that Duvan has reopened is not delivered.
        let other = try await f.note("b")
        _ = try await f.hub.sendNotes(filmId: f.film.id)
        let second = await f.hub.waitForEvents(filmId: f.film.id, seconds: 1)
        #expect(await f.hub.requeueDelivery(id: try #require(second.deliveryId)))
        _ = try await f.hub.updateNote(noteId: other.id, request: UpdateNoteRequest(status: .reopened))
        #expect(await f.hub.getChannel(filmId: f.film.id).inbox.contains { $0.noteIds.contains(other.id) })
        let third = await f.hub.waitForEvents(filmId: f.film.id, seconds: 1)
        #expect(!third.notes.contains { $0.id == other.id })
    }

    @Test func approvalEventStillDeliversApprovedNote() async throws {
        let f = try await ArchiveFixture.make()
        defer { f.cleanup() }
        let note = try await f.note("a", status: .fixed)
        _ = try await f.hub.updateNote(noteId: note.id, request: UpdateNoteRequest(status: .approved))
        let delivered = await f.hub.waitForEvents(filmId: f.film.id, seconds: 1)
        #expect(delivered.events.contains { $0.kind == .noteApproved })
        #expect(delivered.notes.map(\.id) == [note.id])
    }

    @Test func stuckCarriedNoteReopensOnNewerVersion() async throws {
        let v = try await VersionsFixture.make()
        defer { v.cleanup() }
        // Sent but never delivered (Claude isn't holding it): stuck, carried to v2 with a Reopen button.
        let stuck = try await v.hub.createNote(filmId: v.film1.id, shotId: v.shot.id, blendFrame: 3, filmFrame: 3, text: "stuck")
        _ = try await v.hub.updateNote(noteId: stuck.id, request: UpdateNoteRequest(status: .sent))
        #expect(await v.hub.carriedNotes(for: v.film2.id).map(\.note.id) == [stuck.id])
        let reopened = try await v.hub.reopenCarriedNote(noteId: stuck.id, onFilmId: v.film2.id)
        #expect(reopened.status == .reopened)
        #expect(reopened.shownOnFilmId == v.film2.id)

        // One Claude is holding still refuses.
        let held = try await v.hub.createNote(filmId: v.film1.id, shotId: v.shot.id, blendFrame: 4, filmFrame: 4, text: "held")
        _ = try await v.hub.sendNotes(filmId: v.film1.id)
        _ = await v.hub.waitForEvents(filmId: v.film1.id, seconds: 1)
        #expect(await v.hub.heldNoteIds(for: v.film1.id).contains(held.id))
        await #expect(throws: HubServiceError.self) {
            try await v.hub.reopenCarriedNote(noteId: held.id, onFilmId: v.film2.id)
        }
    }

    @Test func removeFilmDropsArchive() async throws {
        let f = try await ArchiveFixture.make()
        defer { f.cleanup() }
        let fixed = try await f.note("a", status: .fixed)
        try await f.hub.archiveNotes(filmId: f.film.id, noteIds: [fixed.id])
        #expect(await f.hub.archivedNotes(for: f.film.id).count == 1)
        try await f.hub.removeFilm(filmId: f.film.id)
        #expect(await f.hub.archivedNotes(for: f.film.id).isEmpty)
    }

    @Test func restRoutesRoundTrip() async throws {
        let f = try await ArchiveFixture.make()
        defer { f.cleanup() }
        let a = try await f.note("a", status: .fixed)
        _ = try await f.hub.start()
        let client = HubClient(paths: f.hub.paths)

        let archived = try await client.archiveNotes(filmId: f.film.id, noteIds: [a.id])
        #expect(archived.map(\.id) == [a.id])
        #expect(try await client.archivedNotes(filmId: f.film.id).map(\.id) == [a.id])
        #expect(try await client.getFilm(id: f.film.id).noteCounts["archived"] == 1)
        await #expect(throws: HubClientError.self) {
            try await client.updateNote(noteId: a.id, request: UpdateNoteRequest(status: .fixed, reply: "x"))
        }

        let restored = try await client.unarchiveNotes(filmId: f.film.id, noteIds: [a.id])
        #expect(restored.map(\.id) == [a.id])
        #expect(try await client.archivedNotes(filmId: f.film.id).isEmpty)
        #expect(try await client.getFilm(id: f.film.id).noteCounts["archived"] == 0)

        let again = try await client.archiveDoneNotes(filmId: f.film.id)
        #expect(again.map(\.id) == [a.id])
        try await client.deleteArchivedNote(filmId: f.film.id, noteId: a.id)
        #expect(try await client.archivedNotes(filmId: f.film.id).isEmpty)
        await f.hub.stop()
    }
}

// MARK: - Fixtures

private struct ArchiveStubDetector: ShotDetecting {
    let info: DetectedFilmInfo
    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo { info }
}

private struct ArchiveNoDetector: ShotDetecting {
    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo {
        throw HubServiceError.validationError("detector called for \(blendPath)")
    }
}

private final class TrashRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL] = []
    func add(_ url: URL) { lock.lock(); stored.append(url); lock.unlock() }
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return stored }
}

/// Two versions of a video (v2's `previous` is v1) sharing one .blend source.
private struct VersionsFixture {
    let root: URL
    let hub: HubService
    let film1: Film
    let film2: Film
    let shot: Shot

    static func make() async throws -> VersionsFixture {
        let root = VideoTestFixtures.testRoot("NoteArchiveVersions")
        let films = root.appendingPathComponent("Films", isDirectory: true)
        let dir1 = films.appendingPathComponent("test_v1", isDirectory: true)
        let dir2 = films.appendingPathComponent("test_v2", isDirectory: true)
        for dir in [dir1, dir2] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let v1 = dir1.appendingPathComponent("Voltik_test_v1.mov")
        let v2 = dir2.appendingPathComponent("Voltik_test_v2.mov")
        try FileManager.default.copyItem(at: try await VideoTestFixtures.MovieCache.shared.movie(frames: 10), to: v1)
        try FileManager.default.copyItem(at: try await VideoTestFixtures.MovieCache.shared.movie(frames: 10), to: v2)
        let oner = films.appendingPathComponent("ONER_final.blend")
        try Data().write(to: oner)
        let hub = HubService(
            paths: AppPaths(appSupportDir: root.appendingPathComponent("AppSupport", isDirectory: true)),
            detector: ArchiveNoDetector(),
            portRange: 0...0,
            trashItem: { try FileManager.default.removeItem(at: $0) }
        )
        await hub.loadStateWithoutHTTP(startRenderProcessing: false)
        let segment = { VideoMapSegment(name: "ONER", videoStart: 1, videoEnd: 10, sources: [VideoMapSource(blend: oner.path, blendStart: 1)]) }
        let film1 = try await hub.openVideo(at: v1.path, map: VideoMap(previous: nil, segments: [segment()])).film
        let film2 = try await hub.openVideo(at: v2.path, map: VideoMap(previous: "../test_v1/Voltik_test_v1.mov", segments: [segment()])).film
        let shot = try #require(film1.shots.first { $0.name == "ONER" })
        return VersionsFixture(root: root, hub: hub, film1: film1, film2: film2, shot: shot)
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

private struct ArchiveFixture {
    let root: URL
    let paths: AppPaths
    let blend: URL
    let hub: HubService
    private let opened: Film?
    private let info: DetectedFilmInfo
    private let trash: @Sendable (URL) throws -> Void

    /// The film opened by `make(openFilm: true)`.
    var film: Film { opened! }

    static func make(
        openFilm: Bool = true,
        trash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    ) async throws -> ArchiveFixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shotreview-archive-\(UUID().uuidString)", isDirectory: true)
        let filmDir = root.appendingPathComponent("FilmProject", isDirectory: true)
        try FileManager.default.createDirectory(at: filmDir, withIntermediateDirectories: true)
        let blend = filmDir.appendingPathComponent("ArchiveFilm.blend")
        try Data("BLENDER-TEST".utf8).write(to: blend)
        let info = DetectedFilmInfo(
            blendFile: blend.path, fps: 24, fpsBase: 1.001, resolutionWidth: 1920, resolutionHeight: 1080,
            strategy: "camera_markers", blenderVersion: "5.2.2",
            shots: [DetectedShot(name: "sh010", scene: "Scene", camera: "Cam1", frameStart: 1, frameEnd: 24)]
        )
        let paths = AppPaths(appSupportDir: root.appendingPathComponent("AppSupport", isDirectory: true))
        let hub = Self.hub(paths: paths, info: info, trash: trash)
        await hub.loadStateWithoutHTTP(startRenderProcessing: false)
        let opened = openFilm ? try await hub.openFilm(at: blend.path, focusUI: false) : nil
        return ArchiveFixture(root: root, paths: paths, blend: blend, hub: hub, opened: opened, info: info, trash: trash)
    }

    private static func hub(paths: AppPaths, info: DetectedFilmInfo, trash: @escaping @Sendable (URL) throws -> Void) -> HubService {
        HubService(paths: paths, detector: ArchiveStubDetector(info: info), portRange: 0...0, trashItem: trash)
    }

    /// A second hub on the same data folder, like the app after a restart.
    func makeHub() -> HubService { Self.hub(paths: paths, info: info, trash: trash) }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    /// A note on the first shot. `.draft` leaves it as a draft; `.fixed` and `.noted` send it and answer as Claude.
    @discardableResult
    func note(_ text: String, status: NoteStatus = .draft) async throws -> Note {
        let shot = try #require(film.shots.first)
        let created = try await hub.createNote(filmId: film.id, shotId: shot.id, blendFrame: 2, filmFrame: 1, text: text)
        guard status != .draft else { return created }
        _ = try await hub.sendNotes(filmId: film.id)
        _ = await hub.waitForEvents(filmId: film.id, seconds: 1)
        let reply = status == .fixed ? "done" : "ok"
        return try await hub.updateNote(noteId: created.id, request: UpdateNoteRequest(status: status, reply: reply))
    }
}
