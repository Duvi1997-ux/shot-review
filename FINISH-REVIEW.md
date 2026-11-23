# Shot Review: finish checklist findings (2026-11-22)

Report only. Nothing has been fixed. Duvan picks what gets fixed.

**What ran:** `/simplify`, `/code-review high` (core, plus bridge, Tools and app UI), `verification-before-completion`, `swiftui-pro`, `macos-app-design`, `/security-review`, `ux-check`, `ui-polish`, `asset-check`, `ux-writing` (with `app-brand`). Blender add-on: code review only.

**Verification (fresh, 2026-11-22):** `python3 Tools/test_e2e.py` passed everything: 48 Swift tests in 9 suites, the MCP stdio + shell harness, the bridge harness (all 7 endpoints), `codesign --verify --deep --strict`, and `plutil`. The installed `/Applications/Shot Review.app` is byte-identical to the latest build (both binaries), its signature is valid, and no source file is newer than the build. In today's live run with bridge 1.1.0, all 9 earlier fixes worked in Duvan's real Blender.

**Disproved:** "plain-key shortcuts (Space, n) can't be typed in the note field" (two reviewers flagged this). Duvan typed "please make this a smooth animation from the previous frame" into the note field today. Not tested: digits and arrow keys in text fields, and Space/arrows moving the player while a sheet is open.

---

## 1. Bugs that can lose work, apply an edit twice, or hang Blender (fix first)

| # | Where | Problem | Fix |
|---|---|---|---|
| B1 | `BlenderAddon/shot_review_bridge/__init__.py:1661, 2005` | Claude code that calls `sys.exit()` (or raises KeyboardInterrupt) escapes `except Exception`. The request hangs for 120 s, then the bridge can stop answering until Blender restarts, or Blender quits. | Catch `BaseException` in `_handle_exec` and `_run_job`. |
| B2 | `__init__.py:1965-1980` | After a 504 timeout the job stays queued and still runs later. Claude retries, so the edit is applied twice, with two undo steps. | Mark the job cancelled on timeout; the pump skips cancelled jobs. |
| B3 | `__init__.py:1702, 1712` | Shot detection runs after the undo push, outside any `try`. If it raises, the edit was applied but returns 500 (Claude retries it) and the "Claude is editing" header stays stuck. | Move it inside the `try`; reset the header and state in `finally`. |
| B4 | `MCP/MCPToolDispatcher.swift:508`, `MCPServer.swift:167` | If a `shot_wait` is cancelled just as notes arrive, the hub has already emptied the inbox but the reply is dropped, so the notes are lost. | Put the events back in the inbox (requeue), or keep events until the next wait acknowledges them. |
| B5 | `MCPServer.swift:176` | When Claude Code reconnects the MCP server mid-wait, the old process keeps its hub waiter for up to 540 s and soaks up new notes, writing them to a closed pipe. | On end of input, cancel waits in flight (sends `cancelWait`); only drain short calls. |
| B6 | `App/AppViewModel.swift:319-336` | `addDraftNote()` clears the note text and drawing before saving. If the save fails, the note is gone. | Clear only after success, or put them back on error. |
| B7 | `__init__.py:879, 757-765, 842-848, 622-689, 957` | Some edits are invisible to change tracking: deleting a collection, unlinking an object from one, deleting an animated object, pose-bone / view-layer / custom-property edits. Result: no undo step (Duvan's next ⌘Z also removes Claude's edit) and no shots marked dirty. | Track those in the signatures; for animated objects mark every shot in the scene; fall back to the depsgraph result when signatures see nothing. |
| B8 | `Rendering/FixComparison.swift:89`, `HubService.swift:2551` | Notes fixed under the old build carry a wrong `fixedInRev` (the pre-fix revision), and the new code trusts it, so Check fixes can show a revision without the fix as "After". | Clear or migrate old `fixedInRev` values when loading notes. |
| B9 | `__init__.py:1816`, `Tools/render_shot.py:170` | Blender 5 has `image_settings.media_type` (confirmed in Blender 5.2.2). With a film whose output is set to video, setting `file_format = "PNG"` fails, so `/look` and previews break. | Set `media_type = "IMAGE"` first, restore after. |
| B10 | `Views/PlayerController.swift:212-215` | Pausing doesn't read the real current time, so a note made by pausing playback can land one frame off. | In `pause()`, work out the frame from `currentTime()` and seek exactly. |
| B11 | `__init__.py:1084, 982` | Finding affected shots calls `frame_set` 5 times per shot on the live scene. On big films with simulations this can hang Blender (then B2) and reset simulation caches. A prop flying through between samples is missed. | Cap the total samples; with unbaked simulations, fall back to marking shots by scene. |
| B12 | `__init__.py:51-57, 252` | The guard doesn't block `recover_last_session`, `recover_auto_save`, or `save_as_mainfile` without `copy=True` (which repoints Duvan's session at another file). | Add them; block at run time rather than by scanning the code text. |

## 2. Security

| # | Severity | Where | Problem | Fix |
|---|---|---|---|---|
| S1 | Medium | `HubService.swift:1694-1722`, `FilmStore.swift:62-94` | A `.shotreview` folder from someone else (client or collaborator) is fully trusted. Its `notes.json` reaches Claude as Duvan's notes, so a planted note could talk Claude into running code with `blender_exec`. `film.json` can redirect saves and final renders and turn off `--factory-startup`. | On load, force the paths to the opened file, reset `rendersFolder` and `renderWithUserAddons`, reject id clashes, and flag notes not made on this Mac for Duvan to confirm. |
| S2 | Low | `Setup/ClaudeSetup.swift:365, 429` | The fallback edit writes `~/.claude.json` and its backup readable by other accounts (0644). Right now `~/.claude.json` is 0644; it isn't proven that Shot Review did this. | Write with 0600 (or keep the original mode). |
| S3 | Low | `Hub/HTTPServer.swift:139, 271-301`, `__init__.py:2135` | The hub buffers up to 64 MB per connection and the bridge reads any claimed body size before checking the token, with no timeouts. Any local process could tie up the app or Blender. | Check the token right after the headers, cap the body size, add idle timeouts. |
| S4 | Low | `Blender/BridgeClient.swift:65-72` | Shared Macs only: a stale bridge entry could send the token to another user's process. | Treat EPERM as "not running". |
| S5 | Low | `App/AppViewModel.swift:911-921` | A `shotreview://open?path=` link opens any `.blend` without asking (the delivery step for S1). | Confirm before opening a film that isn't already in the library. |

Checked and safe: localhost only, token checked before routing (so web pages can't reach `blender_exec`), constant-time token comparison, token never logged, UUID-only ids in paths, no shell in subprocesses, `~/.claude.json` edit is minimal with a backup, cleanup only inside `.shotreview`.

## 3. Smaller bugs

| # | Where | Problem |
|---|---|---|
| B13 | `PlayerController.swift:116, 157` | Scrubbing while a preview finishes: the playhead snaps back to where it was. |
| B14 | `__init__.py:1801, 1810` | `/look` sets the camera before `frame_set`, so marker camera switching overrides it. |
| B15 | `HubService.swift:1349`, `BridgeClient.swift:153` | The camera-name fallback still runs with bridge 1.1.0 and can mark shots in other `.blend` files dirty. |
| B16 | `Setup/ClaudeSetup.swift:712` | Add-on version check: CRLF or `# comment` gives a junk version, and a newer installed bridge is flagged for "update" (a downgrade). |
| B17 | `HubService.swift:1097` | The Claude status pill flickers on every superseded or cancelled wait. |
| B18 | `Views/NotesPanelView.swift:561` | Reopen only works on Fixed notes, so a note wrongly marked Noted can't be sent back. |

## 4. Speed

| # | Where | Problem |
|---|---|---|
| P1 | `ShotReviewApp.swift:592-593`, `NotesPanelView.swift:154,169,427-448` | The whole film screen (notes panel, shot strip) redraws 60×/s during playback; note cards check the disk twice per redraw. |
| P2 | `HubService.swift` (15 places), `AppViewModel.swift:139,172` | Every film change reloads every film (3 hub calls per film), on each finished shot render and each `blender_exec`. |
| P3 | `Rendering/RenderQueue.swift:985-990` | `jobs.json` (all past jobs) is rewritten up to 4×/s during renders. |
| P4 | `Storage/AtomicStore.swift:18-38` | Two new date formatters per decoded date. |
| P5 | `MCP/HubTransport.swift:65`, `MCPServer.swift:119` | A ping before every MCP call; tool results (big images) are encoded twice. |

## 5. Mac app conventions (`macos-app-design`, `swiftui-pro`)

| # | Where | Problem |
|---|---|---|
| M1 | `ShotReviewApp.swift:51` | `WindowGroup` lets you open several windows that all share one state; a sheet opens in all of them. Use a single `Window(id:)`. |
| M2 | `ShotReviewApp.swift:64-68` | ⌘, switches a sidebar page instead of opening a real Settings window. |
| M3 | `ShotReviewApp.swift:426-531` | The film header is hand-drawn instead of using the window toolbar, so there's no film name in the title and no overflow when narrow. |
| M4 | `PlayerAndCanvasView.swift:350`, `NotesPanelView.swift:506`, `ShotReviewApp.swift:192` | Drawing isn't on ⌘Z; Esc wipes the drawing and "Delete draft" deletes with no undo. |
| M5 | `ShotReviewApp.swift:63` | No View → Show/Hide Sidebar (⌃⌘S): add `SidebarCommands()`. |
| M6 | `ShotReviewApp.swift:277-324` | No way to remove a film from the library. |
| M7 | `ShotReviewApp.swift:78-196` | Not tested: Space and arrows may move the player behind an open sheet (Check fixes). |

## 6. Accessibility

| # | Where | Problem |
|---|---|---|
| A1 | `NotesPanelView.swift:612-613` | Note cards use a tap gesture: not reachable by keyboard, not announced as buttons. |
| A2 | `PlayerAndCanvasView.swift:708-725, 717`, `CheckFixesView.swift:761-768` | Timeline, frame range and wipe slider are mouse-drag only. |
| A3 | `RendersView.swift:345-358, 509, 517`, `SettingsView.swift:529`, `ShotReviewApp.swift:300, 514, 822`, `PlayerAndCanvasView.swift:303-344, 690` | Icon buttons and dots without labels; tool and color buttons don't say which is selected. |

## 7. Brand and look (`app-brand`, `ui-polish`)

| # | Where | Problem |
|---|---|---|
| U1 | `Brand/BrandTheme.swift` | Still brand 1.0.0: radii 4/8/12, plain (not continuous) corners, primary/secondary buttons not capsules. Copy the 1.1.0 template over it. |
| U2 | `RendersView.swift:362,426,527`, `SettingsView.swift:496,592,766,917`, `NotesPanelView.swift:379`, `RenderFinalSheetView.swift:247` | Rows use 10 pt (or 6 pt) corners; your rule says about 16 pt. Add a `brandRow()`. |
| U3 | `NotesPanelView.swift:237/249` and 5 more places | A glass primary button sits next to a solid secondary; use the existing (unused) `BrandGlassCapsuleButtonStyle`. |
| U4 | `SettingsView.swift:944` | "Move to Trash" is orange; destructive actions must be system red. |
| U5 | about 36 places, e.g. `SettingsView.swift:400,453,558` | `text3` (35 %) used for real text: about 3.0:1 contrast in dark mode, 2.4:1 in light. Use `text2`. |
| U6 | `ShotStripView.swift:239,262`, `RendersView.swift:535,559` | System green mixed with brand green. |

## 8. Wording (`ux-writing`)

- Error banners show raw system errors (about 25 places in `AppViewModel.swift`). Say what failed and what's safe, and label the close button.
- Em dashes in titles (`Render Log — …`, `Render Final — …`), `Fra:12` → "Frame 12".
- Empty states say what's missing but not what to do (Renders, Fixed notes, empty library, all shots off).
- Labels: "Claude waiting" → "Claude ready", "Send 3" → "Send 3 notes", "Copied to Clipboard" → "Copied", "Multi-select" → "Pick any", "Orange Accent" → "Orange", plus a clearer shared-datablocks message.
- "(s)" plurals, mixed title/sentence case, and a red "Move N items to Trash".

## 9. Code cleanup (`/simplify`): no behavior change

- The shot detection code exists twice (`__init__.py:1113-1353` and `Tools/detect_shots.py`) and the two copies have already drifted. Share one file (about −230 lines).
- Copies of the same code: film matching (`HubTransport.swift:225` / `HubService.swift:1219`), the two HTTP clients, snapshot pruning, 4 process launchers, `queuePreviews`/`queueFinals`, `openFilm`/`redetectShots`, `loadCGImage` ×3, about 70 lines of `VideoEncoder` writer setup, about 20 copies of the error-handling block in `AppViewModel`.
- Status rules (open / unsent notes, needs preview/final) scattered over 4–6 files.
- Dead code: `HubClient.addBlend/redetectFilm/triggerOpen/listJobs`, `FilmStore.loadBridges`, `AppPaths.rendersDir(forMainBlendPath:)`, `InboxEventKind.noteReopened`, the duplicate `/api/open` route, an ignored `paths` parameter.
- The bridge computes "after" bounds it never uses on every `/exec`.
