# Note Archive Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Finished and stuck notes can be archived out of every view (and restored), with Archive All Done, Approve All and an Archived view, without Claude ever seeing an archived note.

**Architecture:** The hub (`HubService` actor) keeps a second per-film store, `archivedNotesByFilm`, loaded from `notes-archive.json` beside `notes.json`; `notesByFilm` never holds an archived note, so every existing filter, carry, count and MCP path excludes archives for free. The app talks to the hub actor directly (as it does for every other note action) and adds the archive button, the ⋯ menu, the Archived view and ⌘Z. Check Fixes gains Approve All.

**Tech Stack:** Swift 6, SwiftUI (macOS), swift-testing (`@Test`, `#expect`), the project's `AtomicStore`, `LocalTrust`, `BrandChrome`/`Brand` design tokens.

**Spec:** `docs/superpowers/specs/2026-12-02-note-archive-design.md`

## Global Constraints

- No commits during the build: Duvan commits himself after his yes (his rule). Never push.
- `notes.json` format unchanged for live notes (`archivedAt` is optional and only ever set on archived notes).
- Archived notes never appear in `listNotes`, `shot_wait` deliveries, `carriedNotes`, `sendNotes` or `noteCounts` statuses.
- Held-by-Claude window: a note in a delivery picked up within the last **10 minutes** can't be archived or reopened.
- Restoring a stuck note (`sent`, `working`, `question`) gives it status `reopened`; done notes keep their status.
- Deleting an archived note moves `notes/<id>.png` and `notes/<id>-clean.png` to the Trash through the hub's injected `trashItem`.
- Brand: capsule/circle glass buttons, radii from `app-brand`, SF Symbols only. Follow existing `NotesPanelView` patterns.
- Tests run with `cd App && swift test` (all green today: 233 core + 5 layout). Build: `./Tools/build_app.sh --release`.

## Review Focus

1. A film with no `notes-archive.json` yet (every existing film): archive list is empty, nothing crashes, Archive All works. (Task 2 test `archiveAllDoneOnFreshFilm`.)
2. Archive All pressed while one of the done notes was just approved by a hub event: hub skips missing ids, app shows no error. (Task 2 test `archiveSkipsMissingIds`.)
3. `shot_note_update` for an id that was archived mid-session: clear error, nothing changes. (Task 3 test `updateArchivedNoteFails`.)
4. `.shotreview` folder copied from another Mac with an archive: archived notes load `imported`, restore keeps them unconfirmed. (Task 2 test `foreignArchiveStaysImported`.)
5. ⌘Z after Archive All across two owner films (carried notes) restores both owners. (Task 6, manual check in Task 8 list.)

---

### Task 1: Model and storage

**Files:**
- Modify: `App/Sources/ShotReviewCore/Models/NoteModels.swift` (add `archivedAt`, archive rules)
- Modify: `App/Sources/ShotReviewCore/Storage/AppPaths.swift:84-86` (archive file URL)
- Modify: `App/Sources/ShotReviewCore/Storage/FilmStore.swift:74-85` (load/save archive)
- Test: `App/Tests/ShotReviewCoreTests/NoteArchiveTests.swift` (new)

**Interfaces:**
- Produces:
  - `Note.archivedAt: Date?` (init param `archivedAt: Date? = nil`, last in the init list).
  - `extension NoteStatus { public var isDone: Bool }` → true for `.fixed, .approved, .noted, .wontfix`.
  - `extension NoteStatus { public var isStuckCandidate: Bool }` → true for `.sent, .working, .question`.
  - `extension Note { public func canBeArchived(heldByClaude: Bool) -> Bool }` → `!isUnconfirmedImport && (status.isDone || (status.isStuckCandidate && !heldByClaude))`.
  - `extension Note { public func canBeReopened(heldByClaude: Bool) -> Bool }` → `canBeReopened || (status.isStuckCandidate && !heldByClaude && !isUnconfirmedImport)`.
  - `AppPaths.notesArchiveJSONURL(forMainBlendPath:) -> URL` → `<film data dir>/notes-archive.json`.
  - `FilmStore.loadArchivedNotes(mainBlendPath:) -> [Note]` (missing file → `[]`), `FilmStore.saveArchivedNotes(_:mainBlendPath:) throws`.

- [ ] **Step 1: Write the failing tests** in `NoteArchiveTests.swift` (new file, `@Suite("Note archive")`):

```swift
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
    note.archivedAt = Date(timeIntervalSince1970: 1_000)
    try store.saveArchivedNotes([note], mainBlendPath: blend)
    #expect(AppPaths.notesArchiveJSONURL(forMainBlendPath: blend).lastPathComponent == "notes-archive.json")
    #expect(store.loadArchivedNotes(mainBlendPath: blend) == [note])
    // Live notes.json never gains the key.
    try store.saveNotes([Note(shotId: UUID(), blendFrame: 1, filmFrame: 0, text: "live")], mainBlendPath: blend)
    let raw = try String(contentsOf: AppPaths.notesJSONURL(forMainBlendPath: blend), encoding: .utf8)
    #expect(!raw.contains("archivedAt"))
}
```

- [ ] **Step 2: Run to verify they fail**: `cd App && swift test --filter NoteArchiveTests` → compile errors on the new names.
- [ ] **Step 3: Implement** the interfaces above. `archivedAt` is a plain optional stored property (JSONEncoder omits nil optionals already, as `madeByVoice` shows).
- [ ] **Step 4: Run** `swift test --filter NoteArchiveTests` → PASS. Then `swift test` → everything still green (Note's memberwise init gained a defaulted trailing param, so callers compile).

---

### Task 2: Hub archive store and operations

**Files:**
- Modify: `App/Sources/ShotReviewCore/Hub/HubService.swift` (state near line 372, `loadNotesAndChannel` ~3594, `removeFilm` ~2754, `persistNotes` ~3540, new public methods near `deleteNote` ~929)
- Modify: `App/Sources/ShotReviewCore/Hub/HubService.swift` `HubServiceError` (add `.noteArchived(UUID)` with message "This note is archived; Duvan put it away.")
- Test: `App/Tests/ShotReviewCoreTests/NoteArchiveTests.swift`

**Interfaces:**
- Consumes: Task 1.
- Produces (all on `HubService`, actor-isolated, called by the app directly like `deleteNote`):
  - `var archivedNotesByFilm: [UUID: [Note]]` (internal, like `notesByFilm`).
  - `public func archivedNotes(for filmId: UUID) -> [Note]`.
  - `public func heldNoteIds(for filmId: UUID) -> Set<UUID>` — note ids in `recentDeliveries` with `deliveredAt` within `HubService.heldByClaudeWindow` (`static let heldByClaudeWindow: TimeInterval = 10 * 60`): a delivery's `workingNoteIds`, every `events.flatMap(\.noteIds)`, and `carriedWorking` ids whose owner is `filmId` (so the owner film reports its carried note as held).
  - `public func archiveNotes(filmId: UUID, noteIds: [UUID]) throws -> [Note]` — for each id found in `notesByFilm[filmId]`: must satisfy `canBeArchived(heldByClaude: heldNoteIds(for: filmId).contains(id))`, else throw `.validationError("Only finished notes, or notes Claude isn't working on, can be archived.")`; ids not found are skipped. Sets `archivedAt = Date()`, moves to `archivedNotesByFilm`, `persistNotes` + `persistArchivedNotes`, broadcasts `.notesChanged(filmId:)`. Returns the archived notes.
  - `public func archiveDoneNotes(filmId: UUID) throws -> [Note]` — `archiveNotes` with every own note whose `status.isDone && !isUnconfirmedImport`.
  - `public func unarchiveNotes(filmId: UUID, noteIds: [UUID]) throws -> [Note]` — found ids move back; `archivedAt = nil`; if `status.isStuckCandidate` → `status = .reopened`, `shownOnFilmId = nil`, `shownOnVideoFrame = nil`; an `imported == true` note stays imported. Persist both files, broadcast. Returns restored notes.
  - `public func deleteArchivedNote(filmId: UUID, noteId: UUID) throws` — removes from archive, persists, trashes both PNGs if they exist (`trashItem`, failures logged not thrown), broadcasts.
  - `func persistArchivedNotes(_ notes: [Note], film: Film) throws` — `store.saveArchivedNotes` + `trust.record` for each (same as `persistNotes`).
  - `loadNotesAndChannel` also loads `store.loadArchivedNotes`, flags `imported` by `trust.trusts`, stores in `archivedNotesByFilm`.
  - `removeFilm` drops `archivedNotesByFilm[filmId]`.
  - `locateNote` failure path: before throwing `.noteNotFound`, if the id is in any film's archive throw `.noteArchived(id)`.

- [ ] **Step 1: Write the failing tests** (reuse the `makeTempFilmFixture` pattern from `M3NotesTests.swift`; copy the private helper and stub detector into `NoteArchiveTests.swift`):

```swift
@Test func archiveAllDoneOnFreshFilm() async throws   // open film, 1 draft, 2 notes pushed to .fixed via updateNote(status .working then .fixed with reply), 1 .noted;
    // archiveDoneNotes → returns 3, listNotes has only the draft, archivedNotes(for:) == 3 with archivedAt != nil,
    // noteCounts (via getFilmDetail) has no fixed; FileManager says notes-archive.json exists.
@Test func archiveRefusesDraftAndHeldNotes() async throws
    // archiveNotes([draftId]) throws validationError; send a note, call waitForEvents to deliver it (status .working),
    // archiveNotes([id]) throws; mark it fixed → archive succeeds.
@Test func stuckNoteArchivesAndRestoresAsReopened() async throws
    // send, deliver (working), then set the delivery's clock back: use `hub.expireHeldWindowForTesting()`?  No: instead
    // construct with a note already `.working` by writing notes.json before openFilm (loaded, no delivery) → heldNoteIds empty
    // → archive succeeds; unarchive → status == .reopened, archivedAt == nil.
@Test func archiveSkipsMissingIds() async throws
    // archiveNotes([UUID(), fixedId]) → returns 1; unarchiveNotes([UUID()]) → returns 0, no throw.
@Test func archivedNotesLeaveCarryAndSend() async throws
    // Video fixture (see VideoVersionsTests for v1/v2 setup): fixed note on v1 carried to v2; archiveNotes on v1 →
    // carriedNotes(for: v2) empty. Also: sendNotes on a film whose only reopened note was archived sends 0 (archive
    // refuses reopened, so assert instead that a sent-but-undelivered note can be archived and sendNotes/wait deliver nothing).
@Test func updateArchivedNoteFails() async throws
    // archive a fixed note; hub.updateNote(filmId:nil, noteId:, request: .init(status: .fixed, reply: "x")) throws; message contains "archived".
@Test func deleteArchivedNoteTrashesPictures() async throws
    // HubService(trashItem:) records URLs; write notes/<id>.png and -clean.png; deleteArchivedNote → both recorded, archive empty.
@Test func foreignArchiveStaysImported() async throws
    // write notes-archive.json by hand with a fixed note, open film → archivedNotes(for:).first?.imported == true;
    // unarchiveNotes → restored note imported == true and listNotes(filmId) (Claude's view) excludes it.
@Test func removeFilmDropsArchive() async throws
```

Write each with concrete `#expect`s; the comments are the assertions to make.

- [ ] **Step 2: Run** `swift test --filter NoteArchiveTests` → FAIL (missing methods).
- [ ] **Step 3: Implement** per the Interfaces block. Helper for the imported flag: factor the two-line loop in `loadNotesAndChannel` into `private func flagImports(_ notes: [Note]) -> [Note]` and use it for both files.
- [ ] **Step 4: Run** `swift test --filter NoteArchiveTests` → PASS; `swift test` → all green.

---

### Task 3: Hub REST routes, HubClient and MCP

**Files:**
- Modify: `App/Sources/ShotReviewCore/Hub/HubService.swift` routes (after the `DELETE .../notes/{id}` route ~3975)
- Modify: `App/Sources/ShotReviewCore/Hub/HubNoteDTOs.swift` (requests)
- Modify: `App/Sources/ShotReviewCore/Hub/HubClient.swift` (after `deleteNote` ~183)
- Modify: `App/Sources/ShotReviewCore/Hub/HubService.swift:3663` `noteCounts` (add `"archived"`)
- Modify: `Skill/shot-review/SKILL.md` (two lines under "Fix notes from Duvan")
- Test: `App/Tests/ShotReviewCoreTests/NoteArchiveTests.swift`

**Interfaces:**
- Produces:
  - `public struct ArchiveNotesRequest: Codable, Equatable, Sendable { public var noteIds: [UUID]?; public var allDone: Bool? }`
  - `public struct UnarchiveNotesRequest: Codable, Equatable, Sendable { public var noteIds: [UUID] }`
  - Routes: `POST /api/films/{id}/notes/archive` (body `ArchiveNotesRequest`; `allDone == true` → `archiveDoneNotes`, else `archiveNotes`), `POST /api/films/{id}/notes/unarchive`, `GET /api/films/{id}/notes/archived`, `DELETE /api/films/{id}/notes/archived/{noteId}` → 204.
  - `HubClient.archiveNotes(filmId:noteIds:) -> [Note]`, `archiveDoneNotes(filmId:) -> [Note]`, `unarchiveNotes(filmId:noteIds:) -> [Note]`, `archivedNotes(filmId:) -> [Note]`, `deleteArchivedNote(filmId:noteId:)`.
  - `noteCounts` gains key `"archived"` = `archivedNotesByFilm[filmId]?.count ?? 0` (this is what `shot_film` returns; no dispatcher change).
  - Route order: the `archive`/`unarchive`/`archived` routes must be matched **before** the generic `PATCH/DELETE .../notes/{noteId}` routes? No: those are `segments.count == 5` with `segments[4]` a UUID; `archived/{noteId}` is `count == 6`, and `archive`/`unarchive`/`archived` are `count == 5` POST/GET, which the existing `PATCH`/`DELETE` checks don't match. Place them next to `confirm-imported`.

- [ ] **Step 1: Write the failing test** `restRoutesRoundTrip`: through `HubClient`, archive one fixed note by id, `archivedNotes` returns it, `getFilmDetail(id:)` `noteCounts["archived"] == 1`, `unarchiveNotes` restores it, `archiveDoneNotes` archives it again, `deleteArchivedNote` → `archivedNotes` empty, and `HubClient.updateNote(noteId:)` on it after archiving fails.
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4:** `swift test` → PASS.
- [ ] **Step 5: Skill text.** In `Skill/shot-review/SKILL.md` after item 7 of "Fix notes from Duvan" add: "Archived notes are Duvan's finished history. They never appear in `shot_notes` or `shot_wait`; `shot_film` only counts them (`archived`). Never try to update one: `shot_note_update` answers that the note is archived."

---

### Task 4: View model: archive state, actions and undo

**Files:**
- Modify: `App/Sources/ShotReview/App/AppViewModel.swift` (state near line 24, `refreshNotesAndChannels` 327, `.notesChanged` 424, actions near `deleteNote` 777)
- Modify: `App/Sources/ShotReview/App/AppFailure.swift` (new cases + banners)

**Interfaces:**
- Consumes: Task 2 hub methods.
- Produces (on `AppViewModel`, `@MainActor`):
  - `var archivedNotesByFilm: [UUID: [Note]] = [:]`, `var heldNoteIdsByFilm: [UUID: Set<UUID>] = [:]`, `var showingArchivedNotes = false` (set false whenever `selection` changes to another film: in the same places `selection =` is assigned, or a `didSet`-style check in the film detail `onChange`).
  - Refresh: `refreshNotesAndChannels` and `.notesChanged` also load `hub.archivedNotes(for:)` and `hub.heldNoteIds(for:)`; `.channelChanged(filmId)` refreshes `heldNoteIdsByFilm[filmId]` (a delivery just happened).
  - `func archivedNotes(for filmId: UUID) -> [Note]`.
  - `func isHeldByClaude(_ note: Note, filmId: UUID) -> Bool` — owner film for a carried note (`carriedNotesById(for:)[note.id]?.ownerFilmId ?? filmId`).
  - `func canArchiveNote(_ note: Note, filmId: UUID) -> Bool` → `note.canBeArchived(heldByClaude:)`; `func canReopenNote(_ note: Note, filmId: UUID) -> Bool` → `note.canBeReopened(heldByClaude:)`.
  - `func doneNotesShown(for filmId: UUID) -> [(ownerFilmId: UUID, noteId: UUID)]` — own done notes plus carried done notes shown here (`displayNotes` filtered by `status.isDone && !isUnconfirmedImport`, owner from `carriedNotesById`).
  - `func archiveNote(filmId: UUID, noteId: UUID)` — owner resolution like `approveNote`; `perform(.archiveNote)`; on success `registerUndoArchive([(owner, [id])], actionName: "Archive Note")`; clears `selectedNoteId` if it was this note.
  - `func archiveAllDone(filmId: UUID)` — groups `doneNotesShown` by owner, one `hub.archiveNotes` per owner, one undo "Archive Notes" covering all groups.
  - `func restoreArchivedNotes(filmId: UUID, noteIds: [UUID])` — `hub.unarchiveNotes`; undo re-archives ("Restore Note(s)").
  - `func deleteArchivedNote(filmId: UUID, noteId: UUID)` — `perform(.deleteArchivedNote)`; no undo.
  - `func approveNotes(filmId: UUID, noteIds: [UUID])` — sequential `hub.updateNote(... .approved)` on each owner; stops at first error, sets `errorBanner` to `AppFailure.approveNote.banner(error)` with a message prefix "Approved N of M."; used by Approve All (Task 7).
  - `private func registerUndoArchive(_ groups: [(ownerFilmId: UUID, noteIds: [UUID])], actionName: String)` — mirror of `registerUndoDeleteNote`: undo calls `hub.unarchiveNotes` per group and registers redo that archives the same ids again (`setActionName` both ways).
  - `AppFailure` cases: `.archiveNote` ("Couldn't archive the note"), `.archiveNotes`, `.restoreArchivedNote`, `.deleteArchivedNote` — wording in the style of the existing cases.
  - `pendingSendCount`, `openNoteCount`, `fixedNotes` need no change (they read `notesByFilm`/`displayNotes`, which exclude archives).

- [ ] **Step 1:** Implement the interfaces (there is no app test target for the view model's hub calls; `ShotReviewAppTests` measures layout only). Keep each action as small as `approveNote`.
- [ ] **Step 2:** `cd App && swift build` → compiles with no warnings in the touched files.

---

### Task 5: Notes panel: archive button, ⋯ menu, Archived view

**Files:**
- Modify: `App/Sources/ShotReview/Views/NotesPanelView.swift` (header 130-150, card actions 708 & 834, `NoteCardView` inputs 505-525, empty states 290-300)
- Modify: `App/Sources/ShotReview/App/ShotReviewApp.swift:447-490` (wiring)

**Interfaces:**
- Consumes: Task 4.
- Produces (new `NotesPanelView` inputs, all with defaults so other call sites compile):
  - `var archivedNotes: [Note] = []`, `var isShowingArchived: Bool = false`
  - `var canArchiveNote: (Note) -> Bool = { _ in false }`, `var canReopenNote: (Note) -> Bool = { $0.canBeReopened }`
  - `var archiveAllCount: Int = 0`
  - `var onArchiveNote: (Note) -> Void = { _ in }`, `var onArchiveAllDone: () -> Void = {}`, `var onToggleArchived: () -> Void = {}`, `var onRestoreNote: (Note) -> Void = { _ in }`, `var onDeleteArchivedNote: (Note) -> Void = { _ in }`
  - `NoteCardView` gains `canArchive: Bool`, `canReopen: Bool` (replaces its use of `note.canBeReopened`), `onArchive: () -> Void`, and an `archivedMode: Bool` with `onRestore`/`onDeleteArchived` (in archived mode the top-right buttons are hidden and a row with **Restore** and **Delete…** replaces the Reopen/Approve row; `Delete…` uses `.confirmationDialog("Delete this archived note?", …)` with "Delete Note" (destructive) and the message "Its pictures go to the Trash. This can't be undone.").
  - Header: beside the count badge, a `Menu` styled like the footer chevron (`Image(systemName: "ellipsis")`, 30×30 circle glass, `.menuIndicator(.hidden)`, help "Archive and show archived notes") with items:
    - `Button("Archive All Done Notes… (\(archiveAllCount))")` disabled at 0 → sets `@State confirmingArchiveAll = true`; `.confirmationDialog` titled "Archive \(archiveAllCount) finished notes?" message "They leave the Notes panel and the timeline and stay with the film. Undo with ⌘Z." button "Archive Notes" → `onArchiveAllDone()`.
    - `Button(isShowingArchived ? "Show Notes" : "Show Archived (\(archivedNotes.count))")` → `onToggleArchived()`.
  - Archived mode: the segmented picker is replaced by an `HStack` with a Back button (`chevron.left`, "Notes") and `Text("Archived (\(archivedNotes.count))")`; the list groups `archivedNotes` with the same `groupedNotes` code (factor `groupedNotes` into `func grouped(_ notes: [Note]) -> [ShotNoteGroup]`); the footer bar is hidden; empty state icon `archivebox`, text "No archived notes. Finished notes you archive from the Notes list show up here."
  - Archive button on a card: `Image(systemName: "archivebox")`, 20×20, `Brand.Colors.text2`, help "Archive this note. It stays with the film under ⋯ → Show Archived (undo with ⌘Z)", accessibility label "Archive note"; shown when `canArchive && !archivedMode`. The metadata line's trailing padding counts it like the delete button.
  - Card metadata in archived mode appends " · archived \(archivedAt, relative)" using `Date.RelativeFormatStyle(presentation: .named)` ("today", "yesterday", "3 days ago").
  - Fixed tab empty state when `!archivedNotes.isEmpty`: "Nothing to check. Archived notes are under ⋯ → Show Archived."
  - `ShotReviewApp.swift` passes: `archivedNotes: viewModel.archivedNotes(for: film.id)`, `isShowingArchived: viewModel.showingArchivedNotes`, `canArchiveNote: { viewModel.canArchiveNote($0, filmId: film.id) }`, `canReopenNote: { viewModel.canReopenNote($0, filmId: film.id) }`, `archiveAllCount: viewModel.doneNotesShown(for: film.id).count`, and the five callbacks to the Task 4 actions (`onToggleArchived` flips `viewModel.showingArchivedNotes`).

- [ ] **Step 1: Write the failing layout test** in `App/Tests/ShotReviewAppTests/LayoutWidthTests.swift` style: `notesPanelHeaderFitsAt320` hosts `NotesPanelView` with 60 notes, `archiveAllCount: 52`, `archivedNotes: 12` in a 320 pt wide `NSHostingController` and asserts `fittingSize.width <= 320` (the ⋯ button must not widen the panel). Run → FAIL (no such inputs).
- [ ] **Step 2: Implement** per Interfaces. **Step 3:** `swift test --filter LayoutWidthTests` → PASS; `swift build` clean.

---

### Task 6: Menus and keyboard

**Files:**
- Modify: `App/Sources/ShotReview/App/ShotReviewCommands.swift` (Notes menu, after "Check Fixes" ~196)
- Modify: `README.md` shortcuts table and a "Archiving old notes" paragraph after "Voice notes while playing"

**Interfaces:**
- Consumes: Task 4 (`archiveAllDone`, `doneNotesShown`, `showingArchivedNotes`).
- Produces: Notes menu items **Archive Done Notes…** (`.keyboardShortcut(.delete, modifiers: [.command, .option])`, disabled when no film or `doneNotesShown.isEmpty`; it sets `viewModel.confirmArchiveAllRequested = true`, a new `Bool` the panel observes to open the same confirmation dialog, so the menu and the ⋯ item confirm the same way) and **Show Archived Notes** / **Show Notes** toggle (disabled with no film).

- [ ] **Step 1:** Add the two items and the `confirmArchiveAllRequested` flag (panel: `.onChange(of:)` → `confirmingArchiveAll = true`, then reset the flag).
- [ ] **Step 2:** README: shortcut row `⌥⌘⌫ | Archive all finished notes` and the paragraph: what archive does, where the file lives, Show Archived, Restore/Delete, ⌘Z.
- [ ] **Step 3:** `swift build` clean.

---

### Task 7: Check Fixes: Approve All

**Files:**
- Modify: `App/Sources/ShotReview/Views/CheckFixesView.swift` (inputs 34-44, decision footer ~694)
- Modify: `App/Sources/ShotReview/App/ShotReviewApp.swift:666-680` (wiring)

**Interfaces:**
- Consumes: Task 4 `approveNotes(filmId:noteIds:)`.
- Produces: `CheckFixesView.onApproveAll: ([Note]) -> Void = { _ in }`; in the footer row, left of Reopen: `Button { confirmingApproveAll = true } label: { Label("Approve All", systemImage: "checkmark.circle") }` with `BrandGlassCapsuleButtonStyle`, shown when `fixedNotes.count > 1`, `.confirmationDialog("Approve all \(fixedNotes.count) fixed notes?", …)` button "Approve All" → `onApproveAll(fixedNotes)` then `onDismiss()`. Wiring: `onApproveAll: { notes in viewModel.approveNotes(filmId: film.id, noteIds: notes.map(\.id)) }`.

- [ ] **Step 1:** Implement. **Step 2:** `swift build` clean; `swift test` green.

---

### Task 8: Build, install-ready check and live run

**Files:** none new.

- [ ] **Step 1:** `cd App && swift test` → all green (count old + new).
- [ ] **Step 2:** `./Tools/build_app.sh --release` → `build/Shot Review.app`.
- [ ] **Step 3:** `python3 Tools/test_e2e.py` → green.
- [ ] **Step 4: Live check on a copy**, not Duvan's real data: copy `/Volumes/WORK DRIVE/Sabrent/03 3D/Voltik 252 AD/04 Renders/previews/ori_notes_prefinal_2026-12-01/` (the four `_half.mp4` files and their `.shotreview` folders) into the scratchpad, copy `~/Library/Application Support/Shot Review/` beside it with `films.json` reduced to those four films at their new paths, and launch `build/Shot Review.app/Contents/MacOS/Shot Review` with `SHOTREVIEW_DATA_DIR=<that copy>` (what `AppPaths` reads). Open v007 and verify with screenshots: the carried fixed notes show the archive button; Archive All Done… confirms with the right count; the panel, timeline pins and sidebar badge empty; ⌘Z brings them back on both owners; Show Archived lists them grouped; Restore works; `shot_notes` through `shotreview-mcp call shot_notes` (same env var) returns none of them.
- [ ] **Step 5:** Report to Duvan with the test counts and what the live check showed. Do not commit; ask him.
