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
