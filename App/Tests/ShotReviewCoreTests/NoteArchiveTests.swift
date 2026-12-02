import Foundation
import ShotReviewCore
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
}
