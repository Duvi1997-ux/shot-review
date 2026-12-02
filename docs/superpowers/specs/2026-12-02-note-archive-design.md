# Archiving old notes — design

Date: 2026-12-02 · Status: approved by Duvan 2026-12-02

## Why

After a few review rounds a film's Notes panel is full of notes that are finished. Duvan (2026-12-02): "There's no
way to clean up old notes … the program feels cluttered every time we do reviews."

What the code does today, measured on his real library (26 Voltik videos, 69 notes: 52 fixed, 10 working, 3 noted,
1 sent, 1 question, 2 drafts):

- Only **draft** notes can be deleted (`HubService.deleteNote` refuses anything else; the trash button only shows on
  drafts). 67 of the 69 notes can never leave the app.
- The **Fixed** tab is every note that isn't open (fixed, approved, noted, won't-fix), forever. The timeline draws a pin
  for every note whatever its status, and the frame overlay draws every note on that frame.
- On a video, notes from **every older version** (fixed, sent, working, question, reopened) are carried onto the newest
  version (`HubService.carriedNotes`). Only approving a note, one at a time in Check Fixes, takes it out of the carry.
- Notes stuck on **working** (Claude's session ended after it picked them up) can't be reopened, deleted or hidden.
- **Clean Up** in Settings touches only snapshots and renders, never notes (by design).

Duvan picked **Archive** (approach 2 below).

## Goals

1. Any finished note can be put away from the Notes panel in one click, and all of a film's finished notes in two.
2. Archived notes disappear from the Notes panel, the timeline pins, the frame overlay, Check Fixes, the sidebar count,
   the version carry, and everything Claude reads. The film feels empty again.
3. Nothing is lost: archived notes, their replies and their pictures stay with the film and can be looked at or
   restored. ⌘Z undoes an archive.
4. Notes stuck in `sent` or `working` after Claude went away can be archived or reopened.
5. Approving a clean new version is quick: **Approve All** in Check Fixes.

## Non-goals

- Deleting notes other than drafts stays out (archive instead). Archived notes can be deleted from the Archived view
  only, so they never go without being seen first.
- No automatic archiving by age or by version. Duvan decides what is finished.
- No change to the `notes.json` format for live notes, so older builds and the trust check keep working.
- Clean Up (snapshots and renders) is unchanged.

## Anti-goals

- Claude must never see, update or receive an archived note (`shot_notes`, `shot_wait`, `shot_note_update`,
  `shot_film` counts).
- A note Claude is working on right now must not be archivable from under it.
- An archived note must never come back as a "sent" note that Claude then gets delivered again.

## Approaches considered

1. **Delete any finished note.** Simplest. Loses what Claude fixed and the Before/After pictures.
2. **Archive** (picked). Finished notes move to a second file beside `notes.json`. They leave every view, stay on disk,
   can be restored. More moving parts (a second store, an Archived view) but no loss.
3. **Auto-tidy by version.** Hide approved notes automatically when a newer version opens. Least day-to-day work, but
   no per-note control and nothing for stuck notes or `.blend` films.

## Design

### Which notes can be archived

A note is **done** when its status is `fixed`, `approved`, `noted` or `wontfix`.

A note is **stuck** when its status is `sent`, `working` or `question` and Claude is not holding it: it is not part
of a delivery Claude picked up (`shot_wait`) in the last 10 minutes. The hub checks this at call time from its
delivery records, so there is no race with a `shot_wait` that is just picking the note up, and a new Claude session
waiting on another film doesn't make dead notes look alive (`claudeState` is not used for this). The app shows the
archive and Reopen buttons from the same rule, asking the hub which note ids are held (`HubService.heldNoteIds(for:)`),
refreshed with the notes; nothing is stored on the note.

Archivable = done or stuck, and not an unconfirmed import (those keep their confirm/delete flow).
Drafts and `reopened` notes are never archived: they are deleted (draft) or sent (reopened).

Stuck notes also become **reopenable** (`Reopen` button, same reply field as on a fixed note), so a note Claude never
finished can be sent again instead of archived.

**Restoring** a done note gives it back its old status. Restoring a stuck note makes it `reopened` (unsent, in the Open
tab) so nothing reaches Claude until Duvan presses Send: an archived `sent` note must never be delivered by itself.

### Storage

- New file `<film data dir>/notes-archive.json`, same `[Note]` encoding as `notes.json`, written atomically by
  `FilmStore` (`loadArchivedNotes` / `saveArchivedNotes`). Missing file = empty archive.
- `Note` gains `archivedAt: Date?` (optional, so `notes.json` is unchanged for live notes). It is set when a note is
  archived and cleared when restored.
- The hub keeps `archivedNotesByFilm` in memory next to `notesByFilm`, loaded with the film. `notesByFilm` never
  contains an archived note, so every existing filter, count, carry and MCP path excludes archives without changes.
- Note pictures (`notes/<id>.png`, `<id>-clean.png`) stay where they are, so the Archived view can show thumbnails and
  a restore has its pictures. Deleting an archived note moves its pictures to the Trash.
- Trust (S1): `notes-archive.json` is recorded in `trust.json` the same way `notes.json` is. An archive file that
  this Mac didn't write (a `.shotreview` folder from elsewhere, or edited by hand) loads with `imported = true`, and a
  restore of such a note puts it back as an unconfirmed import that goes through the usual confirmation, so a planted
  archive can't launder a note into Claude's view.
- A film that is removed from the library keeps its `.shotreview` folder as today; the archive file goes with it.

### Hub API (loopback, bearer token, same style as the note routes)

| Method | Path | Does |
|---|---|---|
| `POST` | `/api/films/{id}/notes/archive` | Body `{ "noteIds": [...] }` or `{ "allDone": true }`. Archives the given notes (or every done note of the film). Validates each; refuses the whole call if any id is not archivable. Returns the archived notes. |
| `POST` | `/api/films/{id}/notes/unarchive` | Body `{ "noteIds": [...] }`. Moves them back to `notes.json` with their old status and `archivedAt` cleared. Returns the restored notes. |
| `GET` | `/api/films/{id}/notes/archived` | The film's archived notes. |
| `DELETE` | `/api/films/{id}/notes/archived/{noteId}` | Deletes one archived note and trashes its pictures. |

Each call broadcasts `.notesChanged(filmId:)` (and the app refreshes the archive list on the same event).
`HubClient` gets matching methods; `HubTransport` does not (Claude never archives).

**Carried notes.** A note shown on a newer version lives in its owner's `notes.json`. Archiving from the newer version
targets the owner film, the same way `approveNote` does. Once archived it leaves `carriedNotes`. Restoring puts it back
in the owner's `notes.json`; whether it shows on the newest version again follows the normal carry rules.

**Archive All Done** covers what the panel shows: the version's own done notes plus the carried done notes shown on
it. The count in the menu and the confirmation is that number. The app groups the ids by owner film and makes one
`archive` call per owner; one ⌘Z restores all of them. Done notes on older versions that no longer show anywhere are
not swept (open that version to archive them). The `allDone` body form archives one film's own done notes only.

**Missing ids.** `unarchive` and `archive` skip ids that are no longer where they're expected (deleted meanwhile, or
changed status) and return what they did; the app's undo doesn't check staleness beyond that.

**Versions.** `VideoVersions.carriedStatuses` is unchanged; archived notes are not in `notesByFilm` so they never carry.

### MCP and skill

- `shot_notes`, `shot_wait`, `shot_film` note counts and `shot_note_update` keep reading `notesByFilm`, so they never
  see archived notes. `shot_note_update` on an archived note id answers "This note is archived; Duvan put it away."
- `shot_film` adds `archivedNoteCount` to its counts so Claude can say "12 notes archived" if asked.
- `Skill/shot-review/SKILL.md` gets two lines: archived notes are Duvan's finished history and are never acted on.

### App

**Notes panel.**
- Header gets an overflow menu (ellipsis in a round glass button, like the chevron beside Send) with:
  **Archive All Done Notes…** (count in the title, disabled at 0; confirms once with the count),
  **Show Archived (N)** / **Show Notes**.
- Each archivable card shows an **archive** button (`archivebox` symbol) where drafts show the trash button; stuck
  cards show it together with Reopen. Tooltip: "Put this note away. Archived notes stay with the film."
- The **Fixed** tab's empty state becomes "Nothing to check. Archived notes are under ⋯ → Show Archived." when the
  archive is not empty.
- **Archived view** replaces the list (same panel, no new window): a header "Archived (N)" with a Back button, the
  notes grouped by shot like the live list, each card with its status badge, "Archived <relative date>", **Restore**
  and **Delete…** (confirms; pictures go to the Trash). Selecting a card still jumps the playhead to its frame, but
  archived notes are not drawn on the frame or the timeline.
- Timeline pins, frame overlay, sidebar open-count and `pendingSendCount` read `displayNotes`, which never includes
  archived notes, so they need no change beyond excluding nothing new.

**Undo.** The window's undo manager, as for deleting a draft. Archiving (one or all) registers ⌘Z "Archive Note" / "Archive Notes" that calls unarchive with the same ids;
redo archives them again. Restore registers the mirror. Delete of an archived note is not undoable (it confirms).

**Menus.** Notes menu: **Archive Done Notes…** (⌥⌘⌫) and **Show Archived Notes** (toggles the view). Both disabled with no
film open.

**Check Fixes.** The bottom bar gets **Approve All** beside the per-note Approve: approves every fixed note in the
current Check Fixes list (one hub call per note, as today, carried notes on their owner film) after a one-line
confirmation with the count. Calls run one after another; on the first failure it stops and the banner says how many
were approved (no roll-back). Approved notes drop out of the carry as they already do, and are done, so Archive All
Done sweeps them next.

**Settings → Clean Up.** Unchanged. (Pictures of deleted archived notes are trashed at delete time.)

### Text sketch of the panel

```
Notes                              69  ⋯
[ Open (3) | Fixed (52) | All ]
───────────────────────────────────────
S2 desk · 14
 ▣ S2 desk · f 212 · 00:00:08:20   ⌸      ← archivebox button where trash sits on drafts
   Fixed   Claude: moved the lamp 20 cm…
 ...
───────────────────────────────────────
[ Check Fixes 52 ]        [ Send to Claude ] ⌄

⋯ menu:  Archive All Done Notes… (52)
         Show Archived (0)
```

Archived view:

```
‹ Notes            Archived (52)
───────────────────────────────────────
S2 desk · 14
 ▣ S2 desk · f 212 · 00:00:08:20
   Fixed · archived today        [Restore] [Delete…]
```

### Tests

- Hub: archive done notes (single, all), refuse a draft / reopened note and a note in a delivery picked up in the last
  10 minutes, archive stuck notes after that, restore a stuck note as `reopened`, an untrusted archive loads as
  imported, unarchive restores status and clears `archivedAt`, archived notes absent from `listNotes`,
  `carriedNotes`, `sendNotes` and `shot_film` counts, `shot_note_update` on an archived id fails, delete trashes
  pictures, restored note is not flagged as imported, archive file round-trips.
- App: `NoteFilterTab` and the panel's counts ignore archived notes; archivable/reopenable rules per status × Claude
  state; undo/redo pairs.
- `python3 Tools/test_e2e.py` still green; `./Tools/build_app.sh --release` builds.

## Left to the builder

- Exact SF Symbols, spacing and the confirmation wording (follow `app-brand` and the existing Clean Up sheet).
- Whether the Archived view is a `@State` flag in `NotesPanelView` or lives in `AppViewModel` (it must survive a
  film switch sensibly: switching films shows that film's live notes).
- How `archivedAt` is shown ("today", "yesterday", "Nov 28").
- Where the `archivedNoteCount` sits in the `shot_film` JSON.
