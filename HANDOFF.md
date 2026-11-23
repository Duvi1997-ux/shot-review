# Session hand-off (2026-11-22, finish checklist → fix everything)

**Goal:** Duvan said Shot Review is done. The finish checklist ran (report-only) and he approved fixing **every** finding in `FINISH-REVIEW.md` ("Everything").

**Done so far:**
- Live run 2 with bridge 1.1.0 confirmed all 9 earlier fixes in his real Blender (details in the previous hand-off section below).
- The finish checklist ran: `/simplify`, `/code-review high`, `verification-before-completion`, `swiftui-pro`, `macos-app-design`, `/security-review`, `ux-check`, `ui-polish`, `asset-check`, `ux-writing` (+ `app-brand`). All findings, ranked, are in `FINISH-REVIEW.md` (B1–B18 bugs, S1–S5 security, P1–P5 speed, M1–M7 Mac conventions, A1–A3 accessibility, U1–U6 brand, wording, code cleanup).
- Verified before any fixes: `python3 Tools/test_e2e.py` all green (48 Swift tests, MCP and bridge harnesses, codesign, plutil); `/Applications/Shot Review.app` byte-identical to `build/`.
- Disproved: "Space/n can't be typed in the note field". Duvan typed notes with both. Don't "fix" this by removing the shortcuts; only check M7 (keys reaching the player behind sheets) and digits/arrows in text fields.

**Progress (fix-everything session):** all FINISH-REVIEW.md sections fixed by sequential passes; per-pass reports (changes, tests, new findings) are in `/Users/duvan/Library/Application Support/Claude 2/side-session-notes/local_28febf99-2e0c-4394-8f78-f9df1db2f91a/` (bridge-fixes, core-fixes, app-bugs-speed, mac-a11y, brand-wording, cleanup .md). Release build + `test_e2e.py` green (79 Swift tests), app installed to /Applications, add-on 1.2.0 installed. Pre-fix restore point: scratchpad `pre-fix-snapshot.tgz` of session e6fdd1ac. Live check done 2026-11-22 15:40: bridgeVersion 1.2.0, read-only exec clean, note → shot_ask → edit → save (dirty:false) → preview → fixedInRev 6. TestFilm had lost the approved sh030 fix (most likely a click in Edit → Undo History before Duvan's save at 15:23); it was restored from the same calculation and matches snapshot 4. AccentStrip is now hidden (Duvan's note). Remaining: commit when Duvan asks (branch first), ~/.claude sync, chmod 600 ~/.claude.json only if Duvan says yes, the new findings in the pass reports. The "5 samples per shot" note below is outdated (now every 12 frames, max 12/shot, 60 total).

**Left to do (next step first):**
- [ ] Section 1 bugs B1–B12, each with a test (Swift tests in `App/Tests/ShotReviewCoreTests/`, bridge tests in `Tools/test_bridge.py`). Bridge fixes go in `BlenderAddon/shot_review_bridge/__init__.py`; bump the bridge to 1.2.0 (`blender_manifest.toml` + version constant).
- [ ] Section 2 security S1–S5 (S1: don't trust a foreign `.shotreview`, force paths, flag notes not made on this Mac).
- [ ] Section 3 smaller bugs B13–B18.
- [ ] Section 4 speed P1–P5.
- [ ] Section 5 Mac conventions M1–M7 (single `Window(id:)`, real `Settings` scene, toolbar + window title, ⌘Z for drawing, `SidebarCommands`, Remove from Library).
- [ ] Section 6 accessibility A1–A3.
- [ ] Section 7 brand U1–U6: load the `app-brand` skill first; copy the 1.1.0 `BrandTheme.swift` template; 16 pt continuous rows; capsule glass buttons; red destructive. Per Duvan's rules, also use `/design-tokens` for token drift and `/icons8` only if icons change. Screenshot against system UI before calling it done.
- [ ] Section 8 wording (use the replacement texts in FINISH-REVIEW.md / `ux-writing`).
- [ ] Section 9 code cleanup (no behavior change; keep tests green after each step).
- [ ] Rebuild (`Tools/build_app.sh --release`), run `python3 Tools/test_e2e.py`, install to `/Applications` (quit the running app first), install the 1.2.0 add-on, ask Duvan to save + restart Blender, then a short live check (`shot_status` shows `bridgeVersion: "1.2.0"`, one note round trip).
- [ ] Report back to Duvan: what changed per section, anything skipped and why.
- [ ] Offer the `~/.claude` sync once at the end (`bash ~/.claude/setup/sync.sh`): the shot-review skill in `~/.claude/skills` changed.

**Gotchas / don't forget:**
- Nothing is committed (big uncommitted diff on `main`). Commit only when Duvan asks, and branch first (his rule).
- `~/.claude.json` is currently 0644 (backups are 0600). Fix the code (S2), but ask Duvan before running `chmod 600` on his file.
- Old `shotreview-mcp` processes in already-open Claude chats keep the old code; live checks need a fresh MCP process.
- Never open/revert/quit Duvan's Blender or render inside it. TestFilm still has a test edit: BrushedCylinder rotated +10° on Z.
- Test-film quirks (not app bugs): each camera's HUD backdrop is visible in other shots, so sh030 camera edits also flag sh010/sh020.
- Report first, then fix applies to new findings: anything new you discover, list it for Duvan instead of silently fixing it.

**Verify:** `python3 Tools/test_e2e.py` (Swift tests + MCP + bridge harness + codesign). Live: `shot_status`, `blender_exec`, `blender_look`, one note sent from Shot Review.

---

# Previous hand-off (2026-11-22, after the live-run fixes)

**Goal:** Shot Review (Mac app + Blender bridge + MCP for Claude) — fix the 9 problems from the first live run, then try the loop again.

**Done (this session):**
- All 9 problems fixed; details in "Fixed the same day" further down. Files: `BlenderAddon/shot_review_bridge/__init__.py` (bridge 1.1.0: change tracking, affected shots, clean look, deferred save), `App/Sources/ShotReviewCore/Hub/HubService.swift` (shot marking, fixedInRev, wait supersede/cancel), `MCP/MCPServer.swift` (concurrent stdio + cancellation), `MCP/MCPToolDispatcher.swift`, `Models/NoteModels.swift` (`noted`), `Rendering/FixComparison.swift`, `Setup/ClaudeSetup.swift` (add-on version check), `Skill/shot-review/SKILL.md`, new tests `App/Tests/ShotReviewCoreTests/LiveRunFixesTests.swift`.
- Release build installed to `/Applications/Shot Review.app` and relaunched; Blender add-on 1.1.0 installed to Blender 5.2 user extensions; skill copied to `~/.claude/skills/shot-review/SKILL.md`.

**Live run 2 (2026-11-22, bridge 1.1.0): all fixes confirmed in Duvan's real Blender + Shot Review.**
- Clean `blender_look` (no overlays/gizmos/camera outlines); read-only exec: no changes, `undoStep: false`, playhead restored, file stays clean; BrushedCylinder edit marked sh010/sh020/sh030 ("is in shot"); `blender_scene` reads layered keys (fcurvesCount 3); keyframe edit lists `Action "Cam_sh030Action"` + `Camera "Cam_sh030"`; `blender_save` returns `dirty: false`; `fixedInRev` empty until preview, then 4 (madeOnRev 2); `noted` works and dirties nothing; approval event delivered; chat mid-wait: old wait ended `superseded`, new wait got the note; undo history (`wm.print_undo_steps()`) holds only the 4 labelled edits.
- Real note fixed: sh030 camera now starts where sh020 ends (matched velocity) and orbits on; Duvan approved it.
- Leftover test edit in TestFilm: BrushedCylinder rotated +10° on Z (undo step "Claude: Rotate BrushedCylinder 10° (bridge test)").

**Left to do:**
- [ ] Nothing is committed. Commit only when Duvan asks (on `main`: branch first per his rules).
- [ ] Offer the `~/.claude` sync (`bash ~/.claude/setup/sync.sh`) — the shot-review skill in `~/.claude/skills` changed.
- [ ] Optional: the test-film problems at the end of this file (HUD objects visible in other shots, so camera edits also flag other shots; invisible HUD numbers in workbench; sh010→sh020 jump cut).

**Gotchas:**
- Old `shotreview-mcp` processes from already-open Claude chats keep the old code; use a new chat.
- Changed objects are matched to shots by camera view at up to 5 sampled frames per shot; reflections/shadows aren't seen, so `shots_touched` still exists for those.
- `Tools/make_test_film.py` and the "First live run" notes below were uncommitted changes from the earlier session.

**Verify:** `python3 Tools/test_e2e.py` (48 Swift tests, bridge mock suite, MCP binary checks). Real-Blender checks were done by hand with scratch scripts (background Blender on a copy of TestFilm, plus an isolated GUI Blender via the `--live-blender` approach in `Tools/test_bridge.py`).

---

# Shot Review — Morning Handoff

Built end-to-end across **M0–M8** (`fcc952e` → Release build) on 2026-11-21/22.

---

## 1. What's built & verified

All 8 milestones from `SPEC.md` are implemented, tested, and packaged into a signed Release app bundle at `build/Shot Review.app`:

- **M0 — Project, brand, icon**: Swift 6 package (`App/Package.swift`, macOS 26.0, zero third-party dependencies), `app-brand` orange theme (`BrandTheme.swift` verbatim + `BrandHue.swift` + `BrandChrome.swift` with continuous 16/10/6 corners, capsule glass buttons via `.glassEffect(..., in: Capsule())`, and Reduce Motion support), custom film-frame + orange note-pin `Branding/AppIcon.icns`, and `Tools/build_app.sh`.
- **M1 — Hub + films + shot detection**: Localhost-only `Network.framework` HTTP/1.1 Hub (`127.0.0.1:7790–7799`), 32-byte `0600` bearer token in `hub.json`, constant-time verification, `shotreview://open?path=...` URL scheme, full JSON storage (`films.json`, `.shotreview/<stem>/{film,notes,channel}.json`, `jobs.json`, `settings.json`, 7-day rotating logs), 5-strategy `Tools/detect_shots.py`, and `Tools/make_test_film.py` (with a Geometry Nodes live frame-number HUD that works under `--factory-startup`).
- **M2 — Preview renders + player**: Single-concurrency Mac-wide `RenderQueue` (previews jump ahead of queued finals without interrupting a running final; Pause Final + Resume; `taskpolicy -b` background priority; `jobs.json` crash recovery), `Tools/render_shot.py` (runtime EEVEE enum detection + Cycles Metal GPU under `--factory-startup`), pure AVFoundation `VideoEncoder` (H.264 preview + ProRes 422 HQ final at exact rational `1001/24000` for 23.976 fps), zero-tolerance frame-accurate player over `AVMutableComposition`, `ShotStripView`, and `RendersView`.
- **M3 — Notes + Send**: Interactive 5-tool drawing canvas (`Pin`, `Arrow`, `Box`, `Ellipse`, `Pen` in accent orange / white / system red, normalized 0–1 coordinates), CoreGraphics `NoteImageCompositor` (`<noteId>.png` + `<noteId>-clean.png` + `<=1568 px / <=1.5 MB` MCP image prep), `NotesPanelView` with pinned Claude question cards, `ClaudeStatePillView` with Connect Claude sheet + Copy as message, and long-poll `GET /api/wait` (chunked `<=100 s`, 3 s waiting grace period).
- **M4 — MCP + skill**: `Shot Review.app/Contents/MacOS/shotreview-mcp` stdio JSON-RPC 2.0 server + `shotreview-mcp call <tool> '<json>'` shell mode covering all 14 SPEC §11.1 tools, `MCP_TOOL_TIMEOUT` 90% / 540 s chunked waits, inline base64 MCP `image` content blocks, hidden app auto-launch, Bridge proxy routes, and bundled `Skill/shot-review/SKILL.md`.
- **M5 — Shot Review Bridge**: Stdlib-only Blender 4.2+/5.2 extension (`BlenderAddon/shot_review_bridge/`) zipped into `Shot Review.app/Contents/Resources/shot_review_bridge.zip` and validated by Blender 5.2's strict `pkg_manifest_from_archive_and_validate(..., strict=True)`. Never starts in `bpy.app.background`, dispatches all `bpy` calls on Blender's main thread via `queue.Queue` + `bpy.app.timers`, pushes undo steps before/after (`Claude: <label>`), collects `depsgraph_update_post` changed datablocks, blocks file-replacing/quit calls, shows a 3D view header banner, and adds an N-panel with **Open in Shot Review**.
- **M6 — Targeted re-renders + Check fixes**: Live bridge snapshot capture (`.shotreview/<stem>/snapshots/<rev>.blend`, keeping newest 3), live bridge `/shots` preference, targeted re-render of only touched/dirty shots, `SharedDatablocksBannerView` with **Re-render all shots**, and `CheckFixesView` (Side-by-Side + interactive Wipe slider, drawing toggle, Approve / Reopen with reply, `⌘⌥F`).
- **M7 — Final render queue & ProRes delivery**: 16-bit PNG Cycles finals with stop/resume skipping finished frames (cleans 0-byte placeholders), per-shot ProRes 422 HQ (`apch`) at exact `1001/24000`, non-overwriting `_vNNN` delivery to `renders/`, automatic stitched film ProRes assembly when all enabled shots finish, and `RenderFinalSheetView` with custom per-film `renders/` folder & "Render with my add-ons" toggle.
- **M8 — Polish, Settings, Cleanup, Notifications**: Full `SettingsView` (`⌘,`) with the 3 Claude & Blender setup checks + Fix buttons (`~/.claude.json` backup + atomic edit + 5 s verify with manual JSON fallback, skill copy, Blender extension installer), `CleanupManager` (moves old snapshots/revisions to Trash while protecting active revisions and open-note `madeOnRev` frames), `NotificationManager` for all 4 SPEC §13 events, missing `.blend` **Relink…**, `README.md`, and Release build.

**Verified automatically (`python3 Tools/test_e2e.py`):**
- `swift test`: **34 tests across 8 suites passed** (0 warnings, 0 failures)
- `Tools/test_mcp.py`: real `shotreview-mcp` binary stdio + shell mode checks passed
- `Tools/test_bridge.py`: Blender 5.2 strict zip validation + all 7 endpoints + background guard + undo/datablocks/accident-guard passed
- `build/Shot Review.app` (Release): `plutil -lint Info.plist` OK, `codesign --verify --deep --strict` valid on disk (ad-hoc + Hardened Runtime)

---

## 2. Exact morning steps to try it

Because the overnight agent ran inside the Seatbelt sandbox, steps that touch paths outside this folder (`/Applications`, `~/.claude/skills/app-brand/registry.md`, `/Volumes/WORK DRIVE`, and live Blender Metal GPU init) were packaged into a single safe script instead of triggering approval dialogs while you were asleep.

### Step 1 — Run the one-time morning setup & install script
From Terminal in this project folder:

```bash
cd "/Users/duvan/Desktop/Personal/Apps & Plug-ins/Shot Review"
./Tools/morning_setup.sh
```

What `morning_setup.sh` does (and does **not** do):
1. Adds the `Shot Review` (`orange`) row to `~/.claude/skills/app-brand/registry.md` (if not already there) and runs `validate.mjs` and `build.mjs` — **does not commit or sync `~/.claude`** (remember to sync `~/.claude` when ready!).
2. Copies the Release `build/Shot Review.app` to `/Applications/Shot Review.app`.
3. Generates `TestFilm/TestFilm.blend` using an isolated `BLENDER_USER_RESOURCES="$PWD/.blender-test"` and verifies `detect_shots.py` on it.
4. If `/Volumes/WORK DRIVE` is mounted, runs **read-only** background `--factory-startup` shot detection + 3-frame preview renders on Blowzer (`Blowzer_Gift_Ad_all_shots.blend`) and Voltik (`ONER_final.blend` + `S5_endcard.blend`), writing outputs strictly to `Tools/real-film-detection/` and `Tools/real-film-tests/`. Never saves or writes to `WORK DRIVE`.
5. Leaves `~/.claude.json`, `~/.claude/skills/shot-review/`, and your real Blender untouched for Step 2.

### Step 2 — Connect Claude & Blender inside the app
1. Open `/Applications/Shot Review.app`.
2. Press **`⌘,`** (or click **Settings** in the sidebar) → **Claude & Blender Setup**.
3. Click the three fix buttons:
   - **Connect** on **MCP server registered** (backs up `~/.claude.json` first, adds only `mcpServers.shot-review`, verifies 5 s later)
   - **Install** on **Skill installed** (copies `SKILL.md` to `~/.claude/skills/shot-review/`)
   - **Install** on **Blender add-on installed** (installs & enables `Shot Review Bridge` in Blender 5.2; restart Blender if it was already open)

### Step 3 — Start a new Claude chat and try the full loop
Open a **new** Claude Code chat (so Claude picks up the new `shot-review` MCP server) and say:

> Open `/Users/duvan/Desktop/Personal/Apps & Plug-ins/Shot Review/TestFilm/TestFilm.blend` in Shot Review and wait for my notes

Then in Shot Review:
1. Watch the 3-shot test film render its EEVEE previews and play stitched at 23.976 fps (`sh010`, `sh020`, `sh030` with live frame numbers in view).
2. Pause on a frame, pick a drawing tool (`1`–`5`), draw on the frame, type a note, press `Return`, then **`⌘↩` (Send to Claude)**.
3. Watch Claude edit your open Blender live (`Cmd+Z` undoes each step cleanly), mark the note fixed, re-render only the touched shot, and review it in **Check fixes (`⌘⌥F`)**!

---

## 3. Unverified — try in the morning (sandbox / GUI checks)

These checks could not run inside the overnight Seatbelt sandbox (which blocks Metal GPU device enumeration for Blender `-b`, outbound loopback `connect()` for live TCP tests, paths outside the project folder, and interactive GUI automation):

- [ ] **Live Blender `TestFilm/TestFilm.blend` generation & preview render** — run `./Tools/morning_setup.sh` and `python3 Tools/test_e2e.py --live`.
- [ ] **Real films read-only check on `WORK DRIVE`** (Blowzer 13 scene shots + Voltik oner & `S5_endcard.blend` + 3-frame preview timing/missing texture check) — runs automatically inside `./Tools/morning_setup.sh` when `WORK DRIVE` is mounted; inspect `Tools/real-film-detection/` and `Tools/real-film-tests/`.
- [ ] **Live GUI Blender Bridge + `Cmd+Z` undo test** — run `python3 Tools/test_bridge.py --live-blender` (uses isolated `BLENDER_USER_RESOURCES`), or test directly in your open Blender after enabling the extension in Settings.
- [ ] **Live `shotreview-mcp` against running `Shot Review.app` Hub** — run `python3 Tools/test_mcp.py --live` while `Shot Review.app` is open.
- [ ] **GUI visual & interaction checks** — launch `Shot Review.app` in both Dark and Light appearances, verify frame-accurate stepping (`←`/`→` against the burned-in frame number on `TestFilm.blend`), drawing tools (`1`–`5`), Check Fixes wipe slider, and capture screenshots into `docs/screenshots/` if desired.
- [ ] **`~/.claude` sync due** — after `./Tools/morning_setup.sh` adds the `Shot Review` row to `~/.claude/skills/app-brand/registry.md` and runs `validate.mjs` + `build.mjs`, review `git diff` in `~/.claude` and run your usual commit/sync when ready.

---

## 4. Builder's calls & architecture notes

- **Zero third-party Swift packages**: Built the localhost HTTP/1.1 server directly on Apple's `Network.framework` (`NWListener` on `127.0.0.1`) and implemented newline-delimited MCP JSON-RPC 2.0 by hand in `ShotReviewCore/MCP/`. Zero SPM fetch overhead, fast builds, easy to maintain.
- **SwiftPM + `Tools/build_app.sh` bundle assembly**: Since `xcodegen` is not installed, `App/Package.swift` is the source of truth (opens directly in Xcode too) and `Tools/build_app.sh [--release]` builds both `ShotReview` and `shotreview-mcp`, zips `shot_review_bridge.zip`, bundles scripts/skill/icon/`Info.plist`, and signs locally with Hardened Runtime.
- **Live frame-number HUD in `Tools/make_test_film.py`**: Used Blender 5.2 Geometry Nodes (`Scene Time → Value to String → String to Curves → Realize Instances → Fill Curve`) parented to each camera so the exact frame number updates cleanly on every frame even under `--factory-startup` without needing Python autoexec.
- **Isolated data dir for tests**: `AppPaths` respects `SHOTREVIEW_DATA_DIR` (falling back to `~/Library/Application Support/Shot Review`) so automated tests never pollute your real Application Support directory.
- **Icon packing fallback**: Inside Seatbelt sandbox, `/usr/bin/iconutil` fails on iconsets, so `Branding/AppIcon.icns` was packed from the 10 `make-icon.swift`-generated PNGs using standard `.icns` chunks and verified via `file` and `sips`. Running `swift Branding/make-icon.swift orange Branding` outside the sandbox also works cleanly if you ever edit `drawSymbol()`.
- **Bundle ID**: `com.duvanprieto.shotreview`.

---

## 5. Suggested optional rule for `~/.claude/CLAUDE.md`

Per SPEC §11.4, `~/.claude/CLAUDE.md` was not edited. If you want Claude to automatically know about Shot Review across chats, you can add a one-liner like:

```markdown
- When reviewing or iterating on a Blender 3D film, use the `shot-review` skill and the `shot-review` MCP tools (`shot_status`, `shot_open`, `shot_wait`, `blender_exec`, `shot_preview`) instead of asking for manual renders or screenshots.
```

---

## 6. Next steps (when you're ready)

1. Run `./Tools/morning_setup.sh` and check its real-film detection output in `Tools/real-film-detection/`.
2. Open `/Applications/Shot Review.app`, click the 3 buttons in **Settings → Claude & Blender Setup**, and run a live review loop on `TestFilm/TestFilm.blend`.
3. Once you've tried it live and want to ship v1, say the app is done so we can run your full finish checklist (code simplification, CodeRabbit review, `swiftui-pro` / `macos-app-design`, and verification).

## First live run (2026-11-22)

Worked: `shot_status`, `shot_open` (3 shots found from markers), workbench previews (48 frames in ~4 s), `shot_wait` delivering notes with frame images, `blender_exec` with undo labels, `blender_look`, `shot_note_update`, `shot_ask`, `blender_save`, `shot_preview` (revision 2 snapshot).

Problems found:
- `blender_scene` reports `fcurvesCount: 0` and no keyframes for animated cameras: Blender 5 stores keys in layered actions (layers → strips → channelbag(slot)), and the bridge only reads the old `action.fcurves`.
- A read-only `blender_exec` that calls `frame_set()` (and puts the frame back) is reported as a change to `Scene` and listed in `sharedDatablocksChanged`, and it still adds an undo step. Should ignore frame_current-only changes.
- Editing `BrushedCylinder` (visible in all 3 shots) returned `shotsMarkedDirty: []` and `sharedDatablocksChanged: []`; only `shots_touched` in `shot_note_update` marks the shots. The bridge doesn't work out which shots see a changed object.
- `blender_look` (bridge path) captures the viewport with overlays on: other cameras' outlines, grid, light and empty gizmos, selection outline. Should turn overlays off (or render through the camera only) for the capture.
- Editing camera keyframes (Blender 5 layered actions on Cam_sh010/Cam_sh020) shows up in `changedDatablocks` only as `Scene "Scene"`, never as the actions or cameras, so the note's change list and the shared-datablock banner are wrong for animation fixes.
- `blender_save` replies `"dirty": true` right after a successful save (`shot_status` then shows `dirty: false`). The reply reads the flag too early.
- `fixedInRev` on a note is the revision *before* the fix (1); the fix only lands in rev 2 when `shot_preview` snapshots it. Check fixes may compare the wrong revisions.
- No way to just acknowledge a praise note ("good finish"). The only choices are fixed (marks shots dirty), wontfix (sounds like a refusal), or question.
- `shot_wait` gets moved to the background when Duvan types in the chat, so his chat message and the Shot Review answer arrive separately.

### Fixed the same day (not yet installed or committed)

All nine app problems above are fixed in the source and in `build/Shot Review.app` (bridge 1.1.0):
- Bridge `/look` hides viewport overlays and gizmos for the capture, then restores them.
- Bridge `/exec` compares before/after signatures of objects, actions (Blender 5 layered keys included), cameras, lights, collections and scene settings instead of trusting `depsgraph_update_post` (a `frame_set()` after an edit swallows it). Read-only code reports nothing, adds no undo step, and the playhead goes back. Edits push one undo step after the code runs.
- The hub sends the film's shots with each exec; the bridge returns `affectedShots` (camera changed, or a changed object is in the camera's view at sampled frames, before or after the edit) and `sharedDatablocksChanged` (world, lights, scene settings). Older bridges fall back to the old camera-name matching.
- `blender_scene` reads layered actions (`keyframes`, `channels`, `slot`, plus `dataAnimation` for lens/light keys).
- `/save` reads Blender's unsaved flag on the next tick (Blender clears it when it handles the save notifier).
- `fixedInRev` stays empty until the first preview of the note's shot queued after the fix finishes; Check fixes compares against it.
- New note status `noted` ("Noted" badge) for praise or FYI notes.
- `shotreview-mcp` answers requests concurrently and honours `notifications/cancelled`; a newer `shot_wait` from the same Claude session ends an older one ("replaced"), and a cancelled wait leaves events in the inbox.
- Settings flags an installed Blender add-on whose version differs from the bundled one.

To try it: install `build/Shot Review.app` to /Applications, use Settings → Install for the Blender add-on and the skill, restart Blender, and start a new Claude chat (running MCP servers keep the old code).
Tests: `python3 Tools/test_e2e.py` (48 Swift tests incl. `LiveRunFixesTests`, bridge mock suite, MCP binary). Real-Blender checks were run by hand on a scratch copy of the test film.

Test film problems (`Tools/make_test_film.py`, not the app):
- Each camera's frame-counter HUD is a real object, so other cameras' HUD backdrops show up in a shot (sh010 shows 2–3 grey boxes).
- In workbench previews the HUD number is invisible: white text on a light grey backdrop. It only shows in `blender_look`.
- sh020 starts almost exactly where sh010 ends (same angle, same lens), so that cut is a jump cut.
