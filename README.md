# Shot Review

Native macOS app for reviewing Blender 3D product films together with Claude Code — watch stitched previews frame-accurately, draw notes directly on frames, send batches to Claude to fix live in your open Blender with one-step undo, compare before/after fixes, and deliver ProRes 422 HQ finals for Final Cut Pro.

## How the Loop Works

1. **Open a film** (`.blend` file; drop onto the window or press `⌘O`). Shot Review automatically detects shots (sequencer edit scenes, camera-bound markers, multi-scene shots, or plain-marker oners) and queues fast background EEVEE previews.
2. **Watch & draw notes** — scrub frame-accurately at exact rational frame rates (`24 / 1.001` = 23.976 fps), pause on any frame, annotate with Pin, Arrow, Box, Ellipse, or Pen, and type your feedback.
3. **Send to Claude (`⌘↩`)** — composites your drawing onto the exact PNG frame and delivers the batch to a waiting Claude Code chat via the bundled `shotreview-mcp` MCP server.
4. **Live edits in your open Blender** — Claude inspects the scene and edits it live via the **Shot Review Bridge** extension (every step is one labeled `⌘Z` undo step; renders never block your open Blender).
5. **Re-render only what changed & Check Fixes (`⌘⌥F`)** — Shot Review snapshots your live scene, re-renders only touched shots, and lets you inspect Before/After side-by-side or with a wipe slider before approving or reopening.
6. **Render Final (`⌘⇧R`)** — renders only changed shots one at a time in background Cycles (16-bit AgX-baked PNGs, pause/resume safe), encodes ProRes 422 HQ per shot and stitched full film, and delivers non-overwriting `_vNNN.mov` files into `renders/`.

### Reviewing an exported video

Open a finished video (`.mp4`, `.mov`, `.m4v`) the same way, or let Claude open it with `shot_open`. Notes carry the real video frame, timecode and, through a frame map, the source `.blend`, scene, camera and Blender frame. Claude writes the map as `<video stem>.shotmap.json` next to the video (or passes it inline as `map`); split screens use `region`, new versions set `previous`, and fixed notes carry over to the next version for you to approve or reopen. A video without a map still opens as a plain video. Re-render, Render Final and shot detection don't apply to videos. See `docs/superpowers/specs/2026-11-23-final-video-review-design.md`.

`shot_open` inputs: `path` (a `.blend` or a `.mp4` / `.mov` / `.m4v`) and an optional `map` (the sidecar JSON object, videos only).

### Voice notes while playing

Turn on the mic button beside Play (or press `V`), press Play and talk. Each thing you say becomes a **draft** note on the frames you were watching:

- A pause of about a second starts a new note. A note starts where you began speaking and its range ends where you stopped, never past the end of that shot.
- Each note is pinned half a second before your first word, to make up for reaction time (**Settings → Voice Notes**, 0–2 s).
- A note shows up two to three seconds after you finish saying it: the recognizer runs about a second behind, and the note waits to see whether you carry on.
- Pause stops listening once you stop talking, so you can finish a sentence (the microphone closes about a second and a half after Pause if you say nothing, eight seconds at most). Stepping, scrubbing or pausing mid-sentence still lands the note on the right frames.
- Voice notes carry a mic on the timeline and a "Voice" badge in the Notes panel. Nothing is sent by itself: read them, fix a misheard word or draw on them with the pencil button on a draft, delete the ones you don't want, then Send (`⌘↩`) as usual.
- Speech is recognized on this Mac (Apple's Speech framework, in the language macOS is set to). The first time, macOS asks for the microphone, and may download the speech model.

The pencil button works on any draft, typed or spoken: it puts the note back in the note field on its own frame; Return saves the changes and Esc leaves the note as it was.

### Archiving old notes

Finished notes (fixed, noted or approved) pile up. Archive them to clear the Notes panel and the timeline without losing them: use the ⋯ button beside the note count, the archive button on a finished note, or **Notes → Archive Done Notes…** (`⌥⌘⌫`), which asks first. Archived notes are kept with the film in `notes-archive.json` (next to the film's notes file), so nothing is deleted.

**Show Archived Notes** (Notes menu or ⋯) switches the panel to the archive, where each note can be **Restored** to the live list or **Deleted** for good. On the newest version of a video, the archive also lists the archived notes of its older versions, marked "from vN". Archiving and restoring can be undone with `⌘Z`; deleting an archived note asks first and is final.

## Render on the render PC

Shot Review can send renders to the office render PC (a Windows machine running Flamenco) instead of this Mac. You watch them in the Renders list like any other render: progress bar, frames, time left, Pause and Stop. Use it for finals, or for previews too.

**One-time setup:** in Shot Review, open **Settings → Render On** and press **Show Setup Folder**. Copy the four selected files together to the render PC and double-click `Install Shot Review Jobs.cmd` there. Then press **Check Again**. The Render PC line should say Ready to render.

**Settings → Render On:**
- **Preview renders** and **Final renders**: choose This Mac or Render PC for each. Previews start on This Mac, finals on the Render PC.
- **Address**: where Flamenco runs, `http://render-pc:8080` by default.
- **Frames share**: the render PC's Renders folder as it shows up on this Mac, a folder under `/Volumes` (`/Volumes/Renders` by default). Press **Connect** if it isn't mounted. Connect and the automatic mount look for the share on the computer the Address names (`smb://<that host>/Renders`).

**If the render PC can't be used** (off, asleep, no network, not set up, share not mounted), the render runs on this Mac instead and the job says why. A final waits in line when the PC is busy with another render. Once a render has started on the PC it stays there, and if you'd rather not wait for it, press **Render on This Mac Instead**.

**A render on the PC keeps going** when this Mac sleeps or you quit Shot Review. Open Shot Review again and the job picks up where it is. If the network drops, the job shows "Reconnecting…" and carries on when it's back.

There is one render at a time per machine, so a final on the PC never holds up a preview on this Mac. When someone else's render is using the PC, a final waits in line there (press **Render on This Mac Instead** if you'd rather not wait), and a preview renders on this Mac. The frames come back to this Mac, and this Mac makes the movie from them. The design is in `docs/superpowers/specs/2026-11-25-render-pc-flamenco-design.md`.

## Architecture

- **`Shot Review.app`** (`App/Sources/ShotReview` + `ShotReviewCore`): Native Swift 6 / SwiftUI macOS app containing the local Hub (`127.0.0.1:7790–7799`, bearer-token authenticated), background Render Queue, AVFoundation rational-fps Video Encoder, and native review UI.
- **`shotreview-mcp`** (`App/Sources/shotreview-mcp`): Embedded stdio MCP server (`Shot Review.app/Contents/MacOS/shotreview-mcp`) exposing 14 tools (`shot_status`, `shot_open`, `shot_film`, `shot_wait`, `shot_notes`, `shot_note_update`, `shot_ask`, `blender_scene`, `blender_exec`, `blender_look`, `blender_save`, `shot_preview`, `shot_render`, `shot_job`) plus a shell fallback (`shotreview-mcp call <tool> '<json>'`).
- **Shot Review Bridge** (`BlenderAddon/shot_review_bridge/`): Stdlib-only Blender 4.2+/5.2 extension running a local main-thread-dispatched HTTP server (`127.0.0.1:9520–9529`), strictly disabled in `bpy.app.background` mode, with one-step undo and safety guards against file-replacing calls.
- **Claude Skill** (`Skill/shot-review/SKILL.md`): Bundled review workflow instructions installed into `~/.claude/skills/shot-review/`.

## Keyboard Shortcuts

| Shortcut | Action |
|---|---|
| `⌘O` | Open Film (`.blend`) or video |
| `⌘,` | Settings |
| `Space` | Play / Pause |
| `←` / `→` | Step back / forward 1 frame |
| `⇧←` / `⇧→` | Step back / forward 10 frames |
| `↑` / `↓` | Previous / Next shot |
| `N` | New note at current frame |
| `V` | Turn voice notes on / off (the mic button beside Play) |
| `1` – `5` | Drawing tools (Pin, Arrow, Box, Ellipse, Pen) |
| `I` / `O` | Set frame range start / end at the playhead |
| `Esc` | Cancel current draft drawing; in the note field, stop typing |
| `Return` | Add draft note (the drawing, the text, or both) |
| `⌘Return` | Send notes to Claude |
| `⌘R` | Re-render preview of current shot (`.blend` films only) |
| `⌘⇧R` | Render Final… (`.blend` films only) |
| `⌘⌥F` | Check Fixes (Before / After) |
| `⌥⌘⌫` | Archive all finished notes |

The plain keys (Space, arrows, N, V, Return, 1–5, I, O, Esc) pause while you type in a text field; click outside the field, press Return or Esc to get them back.

## Building & Installing

### Build Release `.app` bundle

```bash
./Tools/build_app.sh --release
codesign --verify --deep --strict "build/Shot Review.app"
```

### One-Time Morning Setup

Run once outside any sandbox to update the `app-brand` registry, install `/Applications/Shot Review.app`, generate `TestFilm/TestFilm.blend`, and run read-only checks on mounted real films:

```bash
./Tools/morning_setup.sh
```

Then open **`/Applications/Shot Review.app`**, press **`⌘,`** to open **Settings → Claude & Blender Setup**, and click the three buttons:
1. **Connect** — registers `shot-review` in `~/.claude.json` (creates a timestamped backup and verifies after 5 seconds).
2. **Install** — copies `SKILL.md` into `~/.claude/skills/shot-review/`.
3. **Install** — installs the **Shot Review Bridge** extension into Blender.

Start a new Claude Code chat so Claude picks up the newly registered MCP server.

## Testing

### Full verification suite (sandbox-safe)

```bash
python3 Tools/test_e2e.py
```

This runs:
- SwiftPM unit & integration tests (`App/Tests/ShotReviewCoreTests`)
- `Tools/test_mcp.py` (real `shotreview-mcp` stdio JSON-RPC + inline image + shell mode)
- `Tools/test_bridge.py` (manifest/zip strict validation + background guard + all 7 bridge endpoints)
- Bundle integrity & `codesign --verify --deep --strict` on `build/Shot Review.app`

### Live Blender end-to-end verification

```bash
python3 Tools/test_e2e.py --live
```

Also runs real isolated Blender (`BLENDER_USER_RESOURCES="$PWD/.blender-test"`) to build `TestFilm/TestFilm.blend`, run shot detection, render preview & final frames, and verify live GUI bridge editing and one-step undo.

## Data Layout & Safety

- **App data**: `~/Library/Application Support/Shot Review/` (`hub.json` mode `0600`, `bridges/`, `films.json`, `jobs.json`, `settings.json`, 7-day rotating `logs/`).
- **Per-film data**: `<film folder>/.shotreview/<mainStem>/` (`film.json`, `notes.json`, `channel.json`, `snapshots/`, `previews/`, `finals/`, `notes/`).
- **Deliveries**: `<film folder>/renders/` (never overwritten; auto-incremented `_vNNN.mov`).
- **Safety**: Localhost (`127.0.0.1`) only, constant-time bearer token auth, zero telemetry, never mutates `.blend` files on disk behind your back, and Storage Clean-Up only moves safely superseded items to the macOS Trash after confirmation.
