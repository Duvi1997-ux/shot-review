# Shot Review — build spec

Written 2026-11-21 for an overnight build by a Claude Code agent. Owner: Duvan.
Folder: `~/Desktop/Personal/Apps & Plug-ins/Shot Review` (this file lives there).

---

## 0. For the overnight builder — read this first

You are building a native macOS app end to end, unattended, overnight. Duvan is asleep. Rules:

1. **Work only in this folder** (plus the install targets named in this spec). `git init` here and commit locally after
   each milestone (section 16). Never push anywhere.
2. **Never change Duvan's real films or his open Blender.** Never save, write next to, or quit any `.blend` outside
   this folder, and never touch a Blender he has open. Build a test film yourself (section 17). The one exception:
   Duvan allowed **read-only** tests on two real films (section 17): open them only in a background Blender
   (`-b`), never save, and write every output inside this project folder, never into the film's folder. Test with an
   **isolated Blender** (`BLENDER_USER_RESOURCES` pointed at a folder inside this project), so his Blender
   preferences, add-ons and extensions are not changed.
3. **Load these skills before the work they cover:** `app-brand` (before any UI or icon), `macos-app-design`,
   `swiftui-expert-skill`, `blender-addon-dev` (before the Blender add-on), `blender-scripting`, `product-3d-animation`
   (to understand the films this is for), `icons8:motion` (before adding any animation), `icons8:ouch` (only if you add
   empty-state illustrations). `app-brand` says Mac apps use SF Symbols for icons; follow it.
4. **Order matters.** Build the milestones in section 16 in order. Each one must work before the next starts. If one
   is blocked for more than ~45 minutes, write down why in `HANDOFF.md`, stub it cleanly, and move on.
5. **When you stop** (done or out of time): write `HANDOFF.md` in this folder: what works, what doesn't, how to try it
   in the morning (exact steps), open questions, and the next step. Do not run the "finish checklist" from Duvan's
   `CLAUDE.md`; that is for when he says the app is done.
6. Don't ask questions; nobody will answer. Where this spec says "builder's call", decide and note it in `HANDOFF.md`.
   Where something is genuinely ambiguous, choose the option that is easiest to change later and note it.
7. **Run as an orchestrator so one session lasts the night.** Do each milestone in a fresh subagent (one per
   milestone, or per part of a big one) with a self-contained brief: the spec sections it needs, the files, the
   "done when" check. You read its report, verify the check yourself, commit, and update `HANDOFF.md`. This keeps your
   own context small. Duvan's global `CLAUDE.md` says to hand off to a new session at ~40% context; if you still get
   there, follow it (write `HANDOFF.md`, `hand_off_to_session`). If a new session can't be started from here, keep
   working as long as you can still track the work reliably, then stop with an up-to-date `HANDOFF.md`.
   `HANDOFF.md` is one document for both readers: the next session and Duvan in the morning.
8. **GUI checks are best effort.** Some checks need the screen (frame stepping, drawing, the Blender undo test,
   screenshots). If the screen is locked, a permission prompt can't be answered, or a GUI step stalls for more than a
   few minutes, verify the same thing headless where possible (scripts, unit tests, the hub API) and list the GUI check
   as "unverified — try in the morning" in `HANDOFF.md`. Never wait on a dialog.
9. **Duvan's `~/.claude` folder is a synced git repo with other work in progress.** The only change you make there is
   the brand registry row (section 13): edit it and run the skill's validate/build, but **don't commit** in `~/.claude`
   and don't run its sync script. Note in `HANDOFF.md` that a sync is due.

---

## 1. The idea in plain words

**Shot Review** is a Mac app for reviewing Duvan's Blender product videos (Sabrent-style 3D product films) together
with Claude.

1. Open a film (its `.blend` file). The app finds the shots in it.
2. The app renders a **quick preview** of every shot in the background (EEVEE, half size) and plays the whole film.
3. Duvan scrubs through it, stops on a frame, **draws on it** (arrow, box, circle, pen) and types what's wrong:
   "light too flat on the logo", "camera stops here, keep it drifting".
4. He presses **Send to Claude**. A Claude Code chat that is waiting on Shot Review receives the notes — with the frame
   picture and the drawing, the shot, the Blender frame number — fixes the scene **live in his open Blender** (he can
   watch it happen, and Cmd+Z undoes it), marks each note fixed with a short reply, and waits for the next notes.
5. Shot Review **re-renders the preview of only the shots that changed**, and Duvan checks each fix with a
   **before/after** view.
6. When he is happy, he presses **Render final**: full-quality Cycles renders, one at a time in the background, again
   only re-rendering the shots that changed since the last final. Output: ProRes files per shot and for the whole film,
   ready for Final Cut (where titles are added).

It is VideoHub (`~/Applications/VideoHub`, which Duvan uses for code-made videos) brought to Blender, as a real Mac app
instead of a browser page.

### How the app talks to Claude (decided by Duvan)

Through a **Claude Code chat**, the same way VideoHub does it. Shot Review ships a small **MCP server** that Claude Code
starts. Claude calls `shot_wait`, which blocks until Duvan presses Send to Claude, then returns his notes. Claude works,
then calls `shot_wait` again. This uses Duvan's Claude subscription (no API key, no per-token bill) and Claude keeps all
of his Blender skills. The app never calls the Claude API itself.

### Where Claude edits Blender (decided by Duvan)

**In Duvan's open Blender**, through a small Blender add-on ("Shot Review Bridge") that the app installs. Every change
is one undo step labelled with the note it fixes. Renders never run in his Blender: they run in a separate background
Blender process on a snapshot copy, so his Blender never freezes.

---

## 2. Why, and who it's for

- One user: Duvan, a 3D/motion designer making short premium product films in Blender 5.2 on macOS (two Macs; the
  `~/.claude` setup syncs between them). Films are many short shots (1–2 s), at 23.976 fps, cut and titled later in
  Final Cut Pro. House style: `~/.claude/skills/product-3d-animation/SKILL.md`.
- Today the loop is: render, watch, describe problems to Claude in words, Claude edits, render again, repeat. Words
  are a poor way to point at "this highlight on frame 412". VideoHub fixed this for code-made videos (watch, draw on
  frames, send to Claude, Claude fixes and waits, render only what changed) and Duvan loved it. Blender films don't
  fit VideoHub, which plays films from code in a browser.
- **Success:** Duvan reviews a film the way he reviews with a person: watch, point, say what's wrong; Claude fixes it
  while he watches; he sees the new version of just that shot within a minute or two, compares before/after, and the
  final render redoes only what changed.

## 3. Goals, non-goals, anti-goals

**Goals (v1, tonight)**
- Film library; open a film by its `.blend`; automatic shot detection.
- Fast preview renders per shot in a background Blender; frame-accurate player for the whole film.
- Notes drawn on frames, stored on disk, sent to Claude in one batch.
- MCP server + Claude skill so a Claude Code chat can wait for notes, read them with pictures, edit the open Blender,
  reply, ask clickable questions, and request re-renders.
- Blender Bridge add-on for live edits with undo.
- Re-render only the shots a fix touched; before/after check of fixes.
- Final render queue: one render at a time, progress, ETA, stop/resume, ProRes output per shot and film.

**Non-goals (not tonight)**
- Claude built into the app with an API key (phase 2 at most).
- Starting a Claude chat from the app automatically (phase 2; the `claude` CLI isn't on this Mac's PATH).
- Sound, music, titles, color grading (all done in Final Cut).
- Editing animation inside Shot Review; it is a review tool, Blender stays the editor.
- Sharing with clients, cloud, multiple users, render farm, Windows/Linux, App Store.

**Anti-goals (would make it a failure even if it "works")**
- Freezing or slowing Duvan's open Blender with renders.
- Changing a `.blend` file on disk behind his back while it's open in Blender (all scene edits go through the live
  bridge; the app never writes `.blend` files itself except snapshot copies inside `.shotreview/`).
- Losing his unsaved work: nothing may open another file, revert, or quit his Blender.
- Starting a final render he didn't ask for, or running two renders at once.
- Deleting files (only move to Trash, and only after he approves).
- A web page in a window (no Electron, no WebView UI). Native SwiftUI/AppKit.
- Anything leaving the Mac. No accounts, analytics or network beyond `127.0.0.1`.

## 4. Approaches considered

**How the app talks to Claude** — Duvan picked A.
- **A. MCP server + a Claude Code chat (picked).** Proven by VideoHub; uses his subscription and skills; small to build.
  Cost: a Claude chat must be open and waiting (when none is, notes queue up and are delivered at the next
  `shot_wait`).
- B. Claude API inside the app (API key, own agent loop with Blender tools). Works with no chat open, but per-token
  billing separate from the subscription, no access to his skills, and far more to build and tune.
- C. App spawns a headless Claude Code session per batch. Nice later, but needs a `claude` CLI (not on PATH here) and
  is fragile to version changes. Phase 2.

**Where Claude edits Blender** — Duvan picked live.
- **Live, in his open Blender via an add-on (picked).** He watches changes; undo works; no file clashes.
- Headless: the app runs Blender in the background on the `.blend`. Blender can stay closed, but clashes with an open
  copy of the same file.

## 5. The loop, step by step

```
Duvan                    Shot Review.app (hub)            shotreview-mcp (stdio)     Claude Code chat        Blender + Bridge
  │ open film ──────────▶ detect shots, queue previews
  │                       background Blender renders ──────────────────────────────────────────────────────▶ (separate process)
  │ watch, draw, type
  │ Send to Claude ─────▶ notes → inbox, wake waiters ◀── long-poll ◀── shot_wait ◀─── Claude waiting
  │                                                    ──▶ notes + frame images ──▶ Claude reads notes
  │                       ◀────────────── blender_exec / blender_scene / blender_look ◀───────────────────
  │                       ──────────────────────────────────────────────────────────────────────────────▶ exec on main thread,
  │ (sees Blender change)                                                                                   one undo step
  │                       ◀── shot_note_update(fixed, reply, shots_touched) ◀──────
  │                       ◀── shot_preview(shots) ◀─────────────────────────────── 
  │                       snapshot via bridge → background preview render of touched shots
  │                       ◀── shot_wait ◀──────────────────────────────────────── waits again
  │ Check fixes (before/after), approve or reopen
  │ Render final ───────▶ queue Cycles renders of changed shots, one at a time → ProRes
```

## 6. Architecture

Three parts, all in this folder, all shipped inside or next to the app:

1. **Shot Review.app** (SwiftUI, AppKit where needed). Contains:
   - the **hub**: an HTTP+JSON server on `127.0.0.1` (default port 7790, next free up to 7799), bearer token auth.
     Owns all state: films, shots, notes, inbox, questions, render queue, bridge connections. Runs while the app runs.
     Closing the window does not quit the app (`applicationShouldTerminateAfterLastWindowClosed = false`).
   - the **render queue** (spawns background Blender processes) and the **encoder** (AVFoundation).
   - the **UI**.
2. **shotreview-mcp**: a Swift command-line tool embedded in the app bundle
   (`Shot Review.app/Contents/MacOS/shotreview-mcp`). Claude Code starts it over stdio. It is a thin client: every
   tool call becomes an HTTP call to the hub. If the hub isn't running it launches the app hidden
   (`open -g -a "<app path>"`) and waits up to 20 s for `hub.json`. Also has a shell mode:
   `shotreview-mcp call <tool> '<json>'` (prints the result as JSON), the fallback when MCP isn't connected and for tests.
   Use the official MCP Swift SDK (`modelcontextprotocol/swift-sdk`) if it builds cleanly with this Xcode; otherwise
   implement MCP stdio by hand (newline-delimited JSON-RPC 2.0: `initialize` with `instructions`, `tools/list`,
   `tools/call`, `notifications/initialized`, `ping`). Builder's call.
3. **Shot Review Bridge**: a Blender extension (Python, stdlib only) that runs a tiny HTTP server inside Duvan's open
   Blender so the hub can run code, read the scene, take a viewport look, save a snapshot copy and save. Source in
   `BlenderAddon/shot_review_bridge/`, zipped into the app bundle's Resources for installing.

Shared discovery file: `~/Library/Application Support/Shot Review/hub.json` (mode 0600):
`{ "port": 7790, "token": "<64 hex chars>", "pid": 1234, "version": "1.0.0" }`. Written at app start, removed on quit.
Bridges register in `~/Library/Application Support/Shot Review/bridges/<blender pid>.json`:
`{ "port": 9520, "pid": 5678, "blender": "5.2.2", "filepath": "/…/film.blend", "dirty": false, "startedAt": "…" }`.

```
 Claude Code ──stdio──▶ shotreview-mcp ──HTTP+token──▶ Hub (in Shot Review.app) ──HTTP+token──▶ Bridge (in Blender GUI)
                                                        │
                                                        ├──spawns──▶ Blender -b (preview/final renders, shot detection)
                                                        └──AVFoundation──▶ .mov per shot / film
```

## 7. Data and files on disk

**App-level** (`~/Library/Application Support/Shot Review/`): `hub.json`, `bridges/`, `films.json` (paths of known
films, order, last opened), `jobs.json` (render queue, survives restarts), `settings.json`, `logs/` (rotating, 7 days).

**Per film** — a film is **one main `.blend` file**, plus optional extra `.blend` files Duvan adds to it as extra
shots (for example Voltik's `S5_endcard.blend` after `ONER_final.blend`). A film is never "a folder": Duvan's real
folders hold several films, old versions and backups side by side (`Chilly Pop Pro/` has three films and a dated
backup; `Blowzer Gift Ad/03 Scenes/` has ten `.blend` files including v1/v2/v3 of one scene). Everything Shot Review
makes goes in a hidden folder next to the main file, one subfolder per film, so films sharing a folder never mix:

```
<folder of the main .blend>/
  Blowzer_Gift_Ad_all_shots.blend       ← Duvan's file(s), never written by the app
  .shotreview/
    Blowzer_Gift_Ad_all_shots/          ← one folder per film, named after the main file
      film.json                         ← film settings, shot list (detected + Duvan's edits), revisions
      notes.json                        ← all notes and their history
      channel.json                      ← inbox for Claude, open questions + answers
      snapshots/<rev>.blend             ← copies saved via the bridge for rendering (keep the newest 3)
      previews/<shotId>/<rev>/0001.png… ← preview frames; shot.mov beside them
      finals/<shotId>/<rev>/0001.png…   ← final frames (16-bit PNG); shot.mov (ProRes 422 HQ)
      notes/<noteId>.png, <noteId>-clean.png   ← frame with drawing composited, and without
  renders/                              ← finished finals for Final Cut, never overwritten
    Blowzer_Gift_Ad_all_shots_01_sleeve_front_v003.mov
    Blowzer_Gift_Ad_all_shots_film_v003.mov
```

`film.json` keeps the main file's path; if the file is renamed or moved, the app asks Duvan to point to it again
(Relink…) and keeps the notes. The renders folder can be changed per film.

**Shot** (in `film.json`): `id` (stable UUID), `name` (marker or camera name, editable), `order`, `blendFile`
(relative), `scene`, `camera`, `frameStart`, `frameEnd` (Blender scene frames), `enabled`, `previewRev`,
`finalRev`, `dirtyPreview`, `dirtyFinal`, `dirtyReason`.

**Film**: `id`, `name`, `folder`, `fps` + `fpsBase` (exact; 23.976 = 24 / 1.001), `resolution`, `previewSettings`
(engine, percent, samples), `renderWithUserAddons` (default false, see section 9), `revision` counter.

**Note**: `id`, `shotId`, `blendFrame` (scene frame — what Claude needs), `filmFrame` (position in the stitched film),
optional `rangeEnd`, `text`, `drawing` (list of shapes: kind = pin|arrow|box|ellipse|pen, points normalized 0–1,
color), `status`, `madeOnRev` (preview revision it was drawn on), `fixedInRev`, `replies` (list of
`{from: "claude"|"duvan", text, at}`), `createdAt`, `sentAt`, `fixedAt`.

**Note status**: `draft` (in the app, not sent) → `sent` → `working` (delivered to Claude) → `fixed` (Claude) →
`approved` (Duvan, after checking) — or `reopened` (Duvan adds a reply; goes out again with the next send), `question`
(Claude needs more info; its reply shows on the note), `wontfix` (Claude explains why).

## 8. Shot detection

Run a background Blender on the saved file (`Blender -b --factory-startup <file> --python detect_shots.py -- <out.json>`)
or, when that file is open in a connected Blender, ask the bridge (live state, unsaved changes included). Rules for
the main file, first that applies wins:

1. **An edit scene**: a scene whose sequencer holds scene strips. Each scene strip is a shot, in timeline order: the
   strip's scene, its camera override (or that scene's camera), and the part of that scene's frames the strip shows.
2. **Camera-bound timeline markers** in the active scene (`marker.camera` set): each marker starts a shot that runs to
   the frame before the next bound marker, or to `frame_end`. Name = marker name.
3. **Several scenes with a camera each** (Duvan's Blowzer Gift Ad: `01_sleeve_front_34_left` … `13_…`): one shot per
   scene, its frame range, in natural name order (so `2_` comes before `10_`). Scenes without a camera are skipped.
4. **One camera with plain markers** (a "oner", one continuous take, like Voltik's `ONER_final`): the markers split it
   into sections. Each section is a shot for notes and re-rendering; rendered back to back they are the same take.
5. Otherwise the whole scene is one shot. (A oner without markers is one shot; Duvan can add markers in Blender, or
   split it in the app at the playhead, which stores the split in `film.json` without touching the file.)

**Extra files** added to the film (e.g. `S5_endcard.blend`) are detected with the same rules and their shots follow
the main file's. Duvan can rename, reorder, disable, split and re-detect shots in the app. Re-detection keeps note
links by matching (file, scene, marker/strip/camera name).

## 9. Rendering

**Blender binary**: auto-detect `/Applications/Blender.app/Contents/MacOS/Blender` (5.2.2 on this Mac); Settings can
change it. All renders run as separate processes; never inside Duvan's Blender.

**What gets rendered**: if the film's `.blend` is open in a connected Blender, the hub first asks the bridge for a
snapshot: `bpy.ops.wm.save_as_mainfile(filepath=<.shotreview/snapshots/<rev>.blend>, copy=True, relative_remap=True)`.
`copy=True` keeps his file path and unsaved state untouched; `relative_remap=True` keeps textures resolving. Otherwise
render the saved file on disk. Every render records which revision it came from.

**Background Blender start**: `--factory-startup` by default. Duvan's Blender loads several add-ons at start (BlenderKit,
MPFB, a Blender Toolkit WebSocket server); they slow startup and can open ports. Factory startup also drops his user
preferences, so the render script must set Cycles' device itself: `compute_device_type = "METAL"`, refresh devices,
enable all, `scene.cycles.device = "GPU"`. A film setting "Render with my add-ons" drops `--factory-startup` for films
that need an add-on at render time.

**Preview render** (per shot): engine `BLENDER_EEVEE` (the only EEVEE id in 5.2; read the enum at runtime anyway),
50% resolution, 16 samples, the file's own color management, motion blur and compositor kept. Options in film
settings: Workbench (fastest) or Cycles 32 samples + denoise. Output PNG 8-bit RGB into `previews/<shot>/<rev>/`,
plus a `shot.mov` (H.264 or HEVC via VideoToolbox) for smooth playback. The PNGs stay for exact frame grabs.

**Final render** (per shot): the file's own render settings untouched (normally Cycles), 100% resolution, PNG 16-bit
RGB (color-managed, so the AgX look is baked in; EXR would be linear and wrong for delivery). `render.use_overwrite =
False` and placeholders on, so a stopped render resumes where it stopped. Encode ProRes 422 HQ per shot, then the film
as all enabled shots back to back. Copy to `renders/` with the next free `_vNNN` (never overwrite).

**Frame rate**: build every movie with the exact rational rate: `fps / fps_base` → for 23.976 use frame duration
1001/24000. Never round to 24. Never conform.

**Two lanes (render PC)**: each job has a target, `this-mac` or `render-pc` (Settings → Render On: previews default to
This Mac, finals to Render PC). The queue runs one job per lane, so a final on the PC never blocks a preview on the
Mac. Inside a lane the order below is unchanged. A job whose PC lane isn't usable (Manager unreachable, no awake
worker, job script missing or outdated, Shaman off, share not mounted) moves to the Mac lane with a `notice`. When the
PC is busy with someone else's render, a final is sent anyway and waits in line on the PC ("Render on This Mac
Instead" is offered on its row), while a preview renders on this Mac. Frames come back to the job's frames folder and
this Mac encodes the movie, as for a local render. Design:
`docs/superpowers/specs/2026-11-25-render-pc-flamenco-design.md`.

**Remote executor flow** (PC lane): take the snapshot; `pack_for_render_pc.py` (Blender + the vendored BAT wheel)
traces the scene and uploads missing files to Flamenco's Shaman; submit a `shotreview-render` job (priority 80,
metadata `submitter: shot-review`); poll the Manager every 2 s for task status and the log tail for `Fra:` progress;
copy frames from the share into the job's normal frames folder; delete the Flamenco job and the PC's working folder.
Pause and Stop cancel the Flamenco job (frames already copied stay; resume asks only for the missing frames). A PC job
survives Shot Review quitting or the Mac sleeping: on launch it is re-attached from its saved remote job id. A job
already on the PC is never failed or cancelled for a local reason: when its film's drive is out of reach it waits
("Waiting for the project drive to reconnect") and re-attaches once the drive is back. Stops and tidies that couldn't reach the PC
are saved and sent at launch and after every render PC check that finds the PC.

**Job fields**: `renderedOn` (`this-mac` / `render-pc`; jobs saved before this decode as `this-mac`), `stage` (short
text for the Renders list, e.g. "Sending scene 45%", "Waiting in line on the render PC", "Copying frames",
"Reconnecting…", "Waiting for the project drive to reconnect")
and `notice` (why a job ran on this Mac, or another heads-up). `shot_status` carries `renderPC: {state, detail}`; jobs
in `shot_preview`, `shot_render` and `shot_job` results carry `renderedOn`, `stage`, `notice`.

**Queue**: one render process at a time in each lane (this Mac, render PC), previews included. Previews jump ahead of
queued finals but never interrupt a running one; when a preview waits for a final in its own lane, the UI says
"Preview waits for the final render of sh030 (about 6 min)" with a
**Pause final** button (stops it; resume later skips finished frames). Jobs persist in `jobs.json`; on relaunch,
queued jobs stay queued and a job that was running is re-queued (resume). Per job: progress from Blender's stdout
(`Fra:N`, `Saved: '…'`; count saved frames), ETA from average seconds per saved frame, Stop, Reveal in Finder, log.
Render priority setting: Normal (default for previews) / Background (`taskpolicy -b`; slower, Mac stays responsive).

**Dirty tracking** ("re-render only what changed"), v1 rules:
- A shot is `dirtyPreview` + `dirtyFinal` when Claude marks a note fixed and lists it in `shots_touched` (the note's own
  shot by default), or when a `blender_exec` changed that shot's camera (from the bridge's changed-datablock report).
- The bridge also reports every changed datablock name per exec (e.g. `Material "Aluminium"`, `World`). The app shows
  these on the job/note so Duvan can judge, and offers "Re-render all shots" when a shared datablock (World, a material,
  render settings) changed. Automatic per-datablock dependency tracking is phase 2.
- Duvan can mark any shot dirty by hand. **Render final** renders only shots with `dirtyFinal` or no final yet; a
  "Render all" option exists.

## 10. Notes and drawing

- Pause on a frame; pick a tool: **Pin** (click), **Arrow**, **Box**, **Ellipse**, **Pen**. Default color is the app
  accent; white and system red are also offered. Shapes are stored normalized (0–1) so they survive resolution changes.
- A text field appears next to the drawing; Return adds the note as a **draft** at that frame (optionally a range:
  Shift-click the end frame on the timeline). Drafts collect in the Notes panel.
- **Send to Claude** (Cmd+Return) sends all drafts and reopened notes at once: writes them to the inbox, renders the
  note pictures (`<id>.png` with the drawing composited onto the exact PNG frame, `<id>-clean.png` without), and wakes
  any waiting `shot_wait`. If no Claude is waiting, the notes stay in the inbox for the next `shot_wait`, and the
  button's menu offers **Copy as message** (a short text with the film path and note list, to paste into a chat).
- **Check fixes**: walks through notes marked fixed. For each: the note's frame on the revision it was drawn on vs the
  same scene frame on the newest preview, as side-by-side and as a wipe slider; the drawing toggles on/off; buttons
  **Approve** and **Reopen** (with a reply). Needs the newer preview to exist; if it's still rendering, say so.

## 11. Talking to Claude

### 11.1 MCP tools (`shotreview-mcp`)

All results are JSON text; where a picture helps Claude, the result also carries MCP `image` content (PNG/JPEG,
long edge ≤ 1568 px, ≤ 1.5 MB) plus the file path. Films can be named by id or main `.blend` path.

| Tool | Input | Does / returns |
|---|---|---|
| `shot_status` | — | Hub up, app version, connected Blender bridges (version, open file, unsaved?), films, queue summary. |
| `shot_open` | `path` | Adds/opens a film by its main `.blend`, detects shots, shows it in the app, queues previews of shots that have none. Returns film id + shots. |
| `shot_film` | `film` | Shots (name, scene, camera, frames, preview/final revs, dirty flags), counts of notes by status, render settings. |
| `shot_wait` | `film?`, `seconds?` | Blocks until Duvan sends notes, answers a question or approves something, then returns them (with the note pictures inline). Near its limit it returns `"Nothing from Duvan yet; call shot_wait again."` Default 540 s (VideoHub measured Claude Code returning normally at 650 s; honor `MCP_TOOL_TIMEOUT` if set: 90% of it). Internally long-polls the hub in pieces ≤ 100 s. Marks delivered notes `working`. |
| `shot_notes` | `film`, `status?` | Notes with all fields + pictures. |
| `shot_note_update` | `note`, `status` (`working`/`fixed`/`question`/`wontfix`), `reply`, `shots_touched?` | Updates a note; `fixed` requires a reply of one or two sentences; `shots_touched` defaults to the note's shot and sets dirty flags. |
| `shot_ask` | `film`, `question`, `options` (`label`, optional `image` path), `multi?` | Shows a question card with clickable answers in the app; the answer arrives through `shot_wait`. |
| `blender_scene` | `film?`, `detail` (`summary`/`full`/`object:<name>`) | Live scene info from the bridge: scenes, cameras, markers, frame range, fps, render settings, objects/materials/lights (summary keeps it short). |
| `blender_exec` | `code`, `label`, `note?` | Runs Python in Duvan's open Blender as one undo step named `Claude: <label>`. Returns stdout, stderr/traceback, result, changed datablocks. Refuses file-replacing calls (section 12). |
| `blender_look` | `shot`, `frame?`, `width?` | A quick look from the shot camera at a frame: viewport render in the live Blender (`bpy.ops.render.opengl`), falling back to a one-frame EEVEE render of a snapshot. Returns the image. For Claude to check its own fix before asking for a preview. |
| `blender_save` | — | Saves Duvan's open file (like Cmd+S). |
| `shot_preview` | `film`, `shots?` | Snapshot + queue preview renders (default: shots with `dirtyPreview`). Returns job ids. |
| `shot_render` | `film`, `shots?`, `all?` | Queue final renders. Only when Duvan asked (the skill says so; the app also shows them clearly in the queue). |
| `shot_job` | `job`, `wait_seconds?` | Job progress; optionally waits up to 540 s for it to finish. |

MCP `initialize` must return `instructions` that summarize the loop in section 11.3 (Claude Code shows server
instructions to the model).

### 11.2 Hub API

Internal; shape it as you like (REST + JSON, plus server-sent events or `AsyncStream` for the UI). Must have: bearer
token on every request; `GET /api/ping`; film/shot/note/job CRUD used by the tools; a long-poll wait endpoint that
answers within 100 s; bridge proxy endpoints; an `open` endpoint used by the URL scheme. Register the URL scheme
`shotreview://open?path=<file>` so Blender (and anything else) can open a film in the app.

**Claude state pill** in the film toolbar, from hub facts only:
- **Claude waiting** — a `shot_wait` for this film (or for any film) is open, or ended < 3 s ago (grace so it doesn't blink).
- **Claude working** — notes were delivered and no new `shot_wait` yet (fades back after 30 min of silence).
- **No Claude connected** — otherwise. Clicking it opens a sheet: "Open a Claude chat and say: *Open
  `<film path>` in Shot Review and wait for my notes*" with **Copy** and **Open Claude** (find the Claude app's bundle
  id with `osascript -e 'id of app "Claude"'`).

### 11.3 The Claude skill (ship as `Skill/shot-review/SKILL.md`, install to `~/.claude/skills/shot-review/`)

Write it in plain, short sentences. It must tell Claude:
- When Duvan asks to review a Blender film (or says "Shot Review"): `shot_status`, then `shot_open`, then tell him in
  one sentence to watch it in Shot Review, draw notes and press Send to Claude, then call `shot_wait` instead of ending
  the turn. "Nothing yet" means call `shot_wait` again.
- For each note: look at its picture, read the scene (`blender_scene`), make the change with `blender_exec` (small,
  labelled steps, label = what changed), check with `blender_look`, then `shot_note_update` fixed with a one-or-two
  sentence reply and `shots_touched`. Use `shot_ask` (clickable options, pictures allowed) for visual choices instead of
  asking in the chat. Then `blender_save`, `shot_preview` for the touched shots, and `shot_wait` again.
- For Sabrent/product films, follow the `product-3d-animation` skill (house style, 23.976 fps, clean plates, camera
  always moves) and the `blender-*` skills.
- Never open another file, revert, read factory settings or quit Duvan's Blender. Never run renders inside his Blender.
- Final renders only when Duvan asks, through `shot_render`, never several at once.
- If the `shot_*` tools aren't available (for example on Duvan's other Mac, which gets the skill through sync but may
  not have the app), say that Shot Review isn't installed or connected on this Mac, in one line, and stop.

### 11.4 Connecting Claude Code

Settings → **Claude** shows three checks with a fix button each:
1. **MCP server registered** — user scope in `~/.claude.json`:
   `"mcpServers": { "shot-review": { "type": "stdio", "command": "/Applications/Shot Review.app/Contents/MacOS/shotreview-mcp", "args": [] } }`.
   Prefer `claude mcp add --scope user shot-review -- <path>` when a `claude` CLI exists (look in PATH,
   `~/.claude/local/claude`, `~/.local/bin/claude`); it is not on PATH on this Mac. Otherwise edit `~/.claude.json`
   directly: back it up first (`~/.claude.json.shot-review-backup-<date>`), re-read it right before writing, change only
   the `shot-review` key, write atomically, and check 5 s later that the key is still there (Claude Code also writes
   this file). If it isn't, show the exact JSON to add and say so.
2. **Skill installed** — copy `Skill/shot-review/` from the app bundle into `~/.claude/skills/shot-review/`.
3. **Blender add-on installed** (section 12).

Say in the sheet: "Start a new Claude chat to pick this up" (MCP servers load when a session starts).
Do not edit `~/.claude/CLAUDE.md` (Duvan's own file); suggest a rule for it in `HANDOFF.md` instead.

## 12. Shot Review Bridge (Blender extension)

- Extension format (`blender_manifest.toml`, `schema_version = "1.0.0"`, id `shot_review_bridge`, name "Shot Review
  Bridge", `blender_version_min = "4.2.0"`, permissions `network = "Local server for the Shot Review app"`,
  `files = "Saves snapshot copies for Shot Review"`). Stdlib only (no aiohttp, no pip).
- Install: Blender 5.2 has `Blender --command extension install-file -r user_default -e <zip>` (check `--help` for
  the exact flags) — it installs and enables. Fallback: copy into
  `~/Library/Application Support/Blender/5.2/extensions/user_default/` and tell Duvan to enable it once. The app's
  Settings button does this. If Blender is open, say "Restart Blender or enable it in Preferences".
- **Never start the server when `bpy.app.background` is True** (render and detection processes load the user's add-ons
  when "Render with my add-ons" is on; a second server would clash).
- Server: `http.server.ThreadingHTTPServer` on `127.0.0.1`, port 9520 (next free up to 9529), daemon thread. Every
  request needs the token from `hub.json` (re-read when missing or rejected, so the add-on works even if Shot Review
  started after Blender). Requests go onto a `queue.Queue`; a `bpy.app.timers` function (every 0.05 s, persistent)
  runs them on Blender's main thread and hands back the result. bpy must only be touched on the main thread.
- Writes and updates `bridges/<pid>.json` (port, file path, unsaved flag) on start, `load_post`, `save_post`, and every
  few seconds for the unsaved flag; removes it on unregister and at exit.
- Endpoints: `GET /ping`, `GET /scene?detail=`, `POST /exec {code, label}`, `POST /snapshot {path}`, `POST /look {camera,
  frame, width, path}`, `POST /save`, `GET /shots` (markers/scenes/cameras for detection).
- **exec**: push an undo step before and after (`bpy.ops.ed.undo_push(message="Claude: <label>")`; if that fails from a
  timer, wrap in `bpy.context.temp_override(window=…, area=…)` with a 3D view). Run with `exec()` in a namespace that
  has `bpy`, `mathutils`, `C`, `D`; capture stdout/stderr and the traceback; collect changed datablocks from a
  `depsgraph_update_post` handler during the call; time out after 120 s. Refuse code that contains
  `open_mainfile`, `read_homefile`, `read_factory_settings`, `revert_mainfile`, `quit_blender` (an accident guard, not
  security). Show a small "Claude is editing…" note in the 3D view header while code runs (builder's call how).
- Sidebar panel (3D view → N panel → "Shot Review"): connection status, last command, **Open in Shot Review** button
  (opens `shotreview://open?path=<current file>`; asks to save first if the file was never saved).

## 13. The app's UI

Native SwiftUI, `NavigationSplitView`. Dark by default with a light theme that follows the system (app-brand rule for
standalone Mac apps). Sketch of the film view:

```
┌ Films ──────────┬─────────────────────────────────────────────────────┬ Notes ────────────────────┐
│ ▣ Blowzer X6  3 │ Blowzer X6    [ Preview | Final ]   ● Claude waiting   (Render final…) │
│ ▣ Rocket 5    0 │ ┌─────────────────────────────────────────────────┐ │ ? Claude asks: warmer rim? │
│                 │ │                                                 │ │   [ Cooler ] [ Warmer ]    │
│ Renders       1 │ │          player — drawing canvas when paused    │ │ sh030 · f 412 · 00:17:04   │
│ Settings        │ │                                                 │ │ "light too flat on logo"   │
│                 │ └─────────────────────────────────────────────────┘ │ ● Fixed — "Raised the rim…" │
│                 │  00:00:17:04   ◂ ▸   ⌖ ↗ ▢ ◯ ✎   [ note text…   ] │ …                          │
│                 │  ├ sh010 ✓ ┼ sh020 ✓ ┼ sh030 ⟳ 40% ┼ sh040 • ┤      │ [ Check fixes ]  [ Send 3 ]│
└─────────────────┴─────────────────────────────────────────────────────┴────────────────────────────┘
```

- **Sidebar**: Films (cover = a middle frame of the latest preview, count of open notes, a mark while Claude works on
  it), Renders (queue badge), Settings. Drop a `.blend` anywhere to open it; drop more onto a film to add extra shots (e.g. an end card).
- **Player**: AVPlayer over an `AVMutableComposition` of the shot movies; seeks with zero tolerance; frame step;
  timecode in SF Mono with monospaced digits (`Brand.Font.mono`); note pins on the timeline; shot boundaries labelled.
  Preview/Final switch shows finals where they exist.
- **Shot strip**: one tile per shot with a state: up to date ✓, changed — needs preview •, rendering with %, final ✓ vN,
  final outdated. Right-click: re-render preview, render final, mark changed, rename, disable, reveal frames.
- **Notes panel**: Claude's open questions on top as cards with clickable answers; notes grouped by shot with
  thumbnail, frame, text, status chip, Claude's reply; filter Open / Fixed / All; Check fixes; Send to Claude.
- **Renders page**: queue + history: progress, ETA, Stop / Pause final, Reveal in Finder, open log.
- **Settings**: Blender path; preview defaults; render priority; Claude (section 11.4); Blender add-on; storage (sizes
  of `.shotreview/` per film, **Clean up…** moves old snapshots/frames to Trash after showing what and how much).
- **Notifications** (UserNotifications): preview ready, Claude fixed N notes, Claude asks a question, final render done.
- **Keyboard** (menu items too): Space play/pause · ←/→ one frame · Shift+←/→ ten frames · ↑/↓ previous/next shot ·
  N new note here · 1–5 drawing tools · Esc cancel drawing · Return add note · Cmd+Return Send to Claude ·
  Cmd+R re-render preview of this shot · Cmd+Shift+R Render final… (confirmation sheet) · Cmd+Option+F Check fixes ·
  Cmd+O open film.
- **Brand** (`app-brand` skill — its rules override generic defaults): copy `templates/BrandTheme.swift`, generate
  `BrandHue.swift` for the accent, use `Brand.Colors.*`, `Brand.Space`, `Brand.Radius`, button styles, one primary
  button per view (Send to Claude in the film view). Accent: **orange** (builder: add the row
  `| Shot Review | Blender | orange | Review app for Blender product films; talks to Claude Code (2026-11-21) |` to the
  registry, run its `validate.mjs` and `build.mjs`, commit in the skill folder). Corners per Duvan's rule: continuous
  corners; 16 pt panels/cards/rows, 10 pt fields, 6 pt badges; capsule buttons, circle icon buttons; on macOS
  `.glassProminent` ignores `.buttonBorderShape(.capsule)`, so draw glass buttons with `glassEffect(…, in: Capsule())`.
  Icon: make it with the skill's `make-icon.swift` (white film-frame symbol, one orange note-pin shape as the accent).
- **Motion**: load `icons8:motion` before animating anything; transform/opacity only; honor Reduce Motion. Keep it
  minimal (panel changes, note pin drop, Claude pill state change).
- Empty states with one plain line and one action ("Drop a .blend here or press Cmd+O").

## 14. Safety and security

- Hub and bridge listen on `127.0.0.1` only; 32-byte random token in `hub.json` (0600); constant-time token compare.
- `blender_exec` is full code execution inside Blender — that's its job; it's only reachable locally with the token.
- The app writes only: its Application Support folder, `.shotreview/` and `renders/` inside film folders, the add-on
  install, the skill folder, and the one `~/.claude.json` key (with backup). Clean-ups go to Trash after Duvan confirms.
- No network beyond localhost; no telemetry.

## 15. Tech stack and project layout

- Swift 6, SwiftUI + Observation (`@Observable`), structured concurrency; AppKit only where SwiftUI falls short
  (drawing canvas event handling, player view if needed). macOS deployment target 26.0 (this Mac runs 27.2; Xcode 27.2).
- Not sandboxed (spawns Blender, writes film folders and `~/.claude.json`); Hardened Runtime on; signed for local
  development ("Sign to Run Locally" is fine). Bundle id `com.duvanprieto.shotreview` (builder's call if a pattern
  exists in Duvan's other apps in `../`).
- HTTP server in the app: a small, well-known Swift package (Hummingbird 2 or FlyingFox) or Network.framework —
  builder's call; keep dependencies to one or two.
- Create the Xcode project with the Xcode MCP tools (`XcodeNewProject`, …) or XcodeGen if installed — builder's call.

```
Shot Review/
  SPEC.md  IDEA.md  HANDOFF.md  README.md
  App/                         Xcode project: targets ShotReview (app), shotreview-mcp (CLI, embedded),
                               ShotReviewCore (models, hub client, shared JSON types), tests
  BlenderAddon/shot_review_bridge/   (+ build script that zips it into the app's Resources)
  Skill/shot-review/SKILL.md
  Branding/                    make-icon.swift, icon outputs
  Tools/                       make_test_film.py, detect_shots.py, render scripts, test harness
  TestFilm/                    generated test film (git-ignored renders)
```

## 16. Milestones (build in this order; commit after each)

| # | Milestone | Done when |
|---|---|---|
| M0 | Project, brand, icon | App launches with the branded empty state in dark and light; registry row added and validated; icon builds. |
| M1 | Hub + films + shot detection | Opening `TestFilm/TestFilm.blend` lists 3 shots with correct names, frames and fps 24/1.001; `films.json` and `film.json` written; hub answers `/api/ping` with the token and rejects without it. The detection script, run read-only on the two real films (section 17), finds 13 scene shots in Blowzer and the oner's sections plus the end card in Voltik; results saved to `Tools/real-film-detection/`. |
| M2 | Preview renders + player | Previews of all 3 shots render in a background Blender (isolated env), `shot.mov` files play stitched; frame step lands on exact frames (check the frame number burned into the test film). |
| M3 | Notes + Send | Draw each shape kind, add notes, Send; `notes.json` and `channel.json` updated; note PNGs show the drawing at the right spot. |
| M4 | MCP + skill | `shotreview-mcp` passes a scripted stdio test: `initialize`, `tools/list`, `shot_open`, `shot_wait` returns notes sent through the hub (with image content), `shot_note_update` changes status in the UI; shell mode works. |
| M5 | Blender Bridge | In a GUI Blender started with the isolated env and the extension enabled, `blender_exec` changes the test film, Cmd+Z in Blender undoes it in one step, refused calls are refused, `blender_look` returns an image, the bridge never starts in `-b` mode. |
| M6 | Re-render touched shots + Check fixes | After a fix on sh020 with `shots_touched: [sh020]`, only sh020 re-renders from a bridge snapshot; Check fixes shows before/after of that note. |
| M7 | Final render queue | Final of one shot renders (Cycles, low samples for the test), ProRes 422 HQ at 24000/1001, film assembled, copied to `renders/` with `_v001`; stop + resume skips finished frames; only one render runs at a time. |
| M8 | Polish + install | Settings checks and fix buttons, notifications, shortcuts, clean-up, README. Build Release and install to `/Applications/Shot Review.app`. **Leave the three connection steps (MCP server, skill, Blender extension) for Duvan's morning**: he clicks them in Settings → Claude, so his live Claude setup and Blender aren't changed while he sleeps. `HANDOFF.md` gives him the exact clicks and the first sentence to say to Claude. |

Tonight must-ship: M0–M6. M7–M8 if time allows; whatever is left goes first in `HANDOFF.md`.

## 17. Testing

- **Test film**: `Tools/make_test_film.py`, run with `Blender -b --factory-startup --python Tools/make_test_film.py`.
  It builds `TestFilm/TestFilm.blend`: a simple product stand-in (rounded box + cylinder, a metal and an emissive blue
  material), 3 cameras bound to 3 markers (`sh010` 1–48, `sh020` 49–96, `sh030` 97–144), 24 fps with fps_base 1.001,
  1920×1080, a moving camera in every shot, and the **frame number as a text object** in view (so frame accuracy is
  visible in previews).
- **Real films, read-only** (Duvan said yes on 2026-11-21), on the external drive `WORK DRIVE`:
  - `/Volumes/WORK DRIVE/Blowzer/03 3D/Blowzer Gift Ad/03 Scenes/Blowzer_Gift_Ad_all_shots.blend` (1.1 GB, one scene
    per shot, 13 shots).
  - `/Volumes/WORK DRIVE/Voltik 252 AD/3D/final/ONER_final.blend` (a oner) + `S5_endcard.blend` beside it (the end card).
  Use them for shot detection and for a preview render of **a few frames of one shot** each, in a background Blender
  with `--factory-startup` (exactly how the app renders), output into `Tools/real-film-tests/`. Never save them, never
  open them in a GUI Blender, never write in their folders (so don't open them through the app, which would create
  `.shotreview/` there; drive the detection and render scripts directly, or point the app's data folder at the project
  for this test). If `WORK DRIVE` isn't mounted, skip these tests and say so in `HANDOFF.md`. Report what you found
  about their layout (scenes, cameras, markers, frame rates, textures that didn't resolve, render time per frame).
- **Isolated Blender**: `BLENDER_USER_RESOURCES=<this folder>/.blender-test` for every test Blender (GUI and
  background), so Duvan's prefs and extensions are untouched.
- **Unit tests** (XCTest/Swift Testing): shot detection parsing, note model + status changes, dirty rules, Blender
  stdout progress parsing, rational frame rate math, hub token check, inbox/wait wake-up, MCP message encoding.
- **Integration**: a script in `Tools/` that drives the whole loop without a human: open film → previews → post notes
  via the hub → MCP client gets them via `shot_wait` → `blender_exec` through a GUI test Blender → `shot_note_update` →
  `shot_preview` → assert only the touched shot re-rendered and its frames changed.
- **UI check**: screenshots (the `peekaboo` MCP or `screencapture`) of every screen in dark and light; compare corners
  and materials with a system window side by side (Duvan's `CLAUDE.md` rule). Save them in `docs/screenshots/`.

## 18. Verified facts and gotchas (checked on this Mac, 2026-11-21)

- macOS 27.2.1, Xcode 27.2, Blender 5.2.2 LTS at `/Applications/Blender.app`.
- Blender 5.2 render engine ids: EEVEE is `BLENDER_EEVEE` (no `_NEXT`). `wm.save_as_mainfile` has `copy` and
  `relative_remap`. `--command extension` has `install-file`. `--addons` and `BLENDER_USER_RESOURCES` exist.
- Duvan's Blender loads BlenderKit, MPFB and a "Blender Toolkit WebSocket Server" add-on (port 9400) at start, even
  with `--command`. Hence `--factory-startup` for renders, and ports 9520+ for the bridge.
- The `claude` CLI is not on PATH. Claude Code here runs inside the Claude desktop app; it loads user-scope MCP servers
  from `~/.claude.json` (that's where VideoHub's `videohub` entry lives). New MCP servers appear in new chats only.
- VideoHub's measurements (`~/Applications/VideoHub/docs/AGENT-WAIT.md`): Claude Code had no tool-call limit up to
  650 s; `MCP_TOOL_TIMEOUT` sets one; progress notifications do not extend it. Hence 540 s waits.
- bpy is main-thread only → queue + `bpy.app.timers`.
- 23.976 fps must be 24000/1001 everywhere (house style rule 1).
- Product-skill note: don't run tests in Duvan's open `.blend`; use `Blender -b --factory-startup --python …`.

## 19. Phase 2 (not tonight)

Reviewing an exported video (frame map, split screens, versions) was built after this spec; see
`docs/superpowers/specs/2026-11-23-final-video-review-design.md`. It is not a Phase 2 item any more.

- "Start Claude for me": launch a headless Claude Code session per batch when a `claude` CLI exists.
- Claude built into the app with an API key, for when no chat is open.
- Automatic dependency tracking (which shots a datablock change affects).
- Export shot list / markers to Final Cut (FCPXML); import Final Cut's cut back.
- A client review link (export a review page with notes).
- Render on the second Mac. (Rendering on the office render PC through Flamenco now exists: see
  `docs/superpowers/specs/2026-11-25-render-pc-flamenco-design.md` and §9. A second Mac is still not supported.)

## 20. Calls made while writing this (Duvan, check these)

- The app's **accent is orange** (Blender's color; the registry suggested amber, but you didn't like the yellow for
  Sound Manager).
- Claude **saves your open file** (`blender_save`) after each round of fixes, like Cmd+S. Every change is still its own
  undo step.
- Renders use a **snapshot copy** of your live scene, so you never have to save before a preview.
- Previews: **EEVEE at 50%, 16 samples**; finals: **your file's own settings**, 16-bit PNG → **ProRes 422 HQ**.
- **One render at a time per machine** (this Mac, the render PC), previews jump the queue but don't interrupt a running
  final (Pause final button instead).
- The builder may commit to a local git repo in this folder overnight (never pushes) and install the app to
  `/Applications`. It does **not** touch your Claude setup or your real Blender: you click Connect in Settings →
  Claude in the morning (MCP server, skill, Blender add-on). Its only change in `~/.claude` is the brand registry
  row, left uncommitted for your next sync.
- A film is **one main `.blend`** (plus extra files you add, like an end card), not a folder, because your folders hold
  several films and old versions. Its data lives in `.shotreview/<file name>/` next to it.
- Shot detection order: edit scene with scene strips → camera-bound markers → one scene per shot (your Blowzer layout)
  → plain markers splitting a oner (your Voltik layout) → whole scene. You can split, rename and reorder in the app.
- The overnight build runs as one session that hands each milestone to a fresh subagent, so it doesn't run out of
  room halfway through the night.
