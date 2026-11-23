# Final video review — design

Date: 2026-11-23 · Status: draft for Duvan's approval

## Why

Claude often finishes a film in a regular chat and hands Duvan the exported video, for example
`/Volumes/WORK DRIVE/Voltik 252 AD/renders/final/test_v1/Voltik_test_v1.mp4`. Today Duvan can only give notes on it in
chat text. He wants to open that video in Shot Review, draw notes on its real frames, press **Send to Claude**, and have
Claude fix the Blender scene the way it already does for previews.

Duvan picked the approach: **Claude sends a frame map with the video** (see Approaches).

## What we learned from the real example

`Voltik_test_v1.mp4`: H.264, 1920×1080, 24000/1001 fps, 836 frames. The render logs next to it show it was stitched from:

| Video frames | Source |
|---|---|
| 1–539 | `3D/final/ONER_final.blend`, frames 1–539 (`ONER/ONER_0001…0539.png`) |
| 540–700 | a left/right split: `S4L` and `S4R`, both `ONER_final.blend` frames 540–700, composited side by side |
| 701–836 | end card, `3D/final/S5_endcard.blend` |

Shot Review's own film for this project (`ONER_final_L1b_wip.blend`) now has shots ONER 1–517 and LIFT 518–680: the cut
moved after the video was made, the split section has two sources, and the end card is another file. So a video frame
cannot be matched to the open film by frame number. Only whoever built the video knows the mapping, and that's Claude.

## Goals

1. Open a finished video (`.mp4` / `.mov`, anything AVFoundation plays) in Shot Review: from Claude (`shot_open` with
   the video path), by dropping it on the window, or with ⌘O.
2. Frame-accurate playback at the video's own rate (24000/1001 stays exact), frame step, the same drawing tools and
   notes panel as films.
3. Each note knows its **video frame + timecode** and, through the map, its **source**: `.blend` path, scene, camera
   (if given) and Blender frame. In a split-screen segment, the source is picked by where the note's drawing sits.
4. The image Claude receives is the **real video frame** (exact frame grab) with the drawing composited on it.
5. Claude fixes notes live with the existing `blender_*` tools and marks them with `shot_note_update`, same as today.
6. **Versions:** when Claude sends `test_v2` as the next version of `test_v1`, notes Claude marked fixed on v1 show on
   v2 at the matching frame, and Duvan approves or reopens them with Before (v1 frame) / After (v2 frame).
7. Videos without a map still open ("plain video"): notes carry the picture + video frame + timecode, no source.

## Non-goals

- Rendering or re-exporting the video from Shot Review. Claude still builds new versions in its chat.
- Editing the map inside Shot Review (Claude rewrites it if it's wrong).
- Retimed segments (speed ramps, reversed or held frames): a segment maps video frames 1:1 to Blender frames.
- Sound/waveform, Final Cut XML.

## Anti-goals (failure even if it "works")

- A note silently landing on the wrong `.blend` or frame. If the map doesn't fit the video (last mapped frame ≠ video
  frame count, gaps, overlaps), Shot Review shows a banner and every note from that video says "mapping unverified".
- Claude opening, reloading or switching Duvan's Blender file to reach a source. The existing guardrail stays: if the
  note's `.blend` isn't the one open in a connected Blender, Claude asks Duvan (`shot_ask` or a note reply) to open it.
- Breaking or slowing the existing `.blend` film workflow.

## Approaches considered

1. **Claude sends a frame map (picked by Duvan).** Claude knows how it built the video, so it hands over the map. Exact
   notes even for split screens and multi-file films; plain video as fallback. Costs Claude one extra step per export,
   written into the skill.
2. Shot Review matches frames to an open film by itself. Wrong for the real example (moved cut, split, end card in
   another file). Rejected.
3. Plain video only. Simple, but Claude has to work out file and frame from timecode every time; slow and error-prone.
   Kept only as the fallback inside 1.

## Design

### The map

A JSON sidecar next to the video, written by Claude: `<video stem>.shotmap.json`
(e.g. `Voltik_test_v1.shotmap.json`). `shot_open` also accepts the same object inline as `map` and then writes the
sidecar, so a later drag-and-drop of the video finds it too.

```json
{
  "version": 1,
  "video": "Voltik_test_v1.mp4",
  "previous": "../test_v0/Voltik_test_v0.mp4",
  "segments": [
    { "name": "ONER", "videoStart": 1, "videoEnd": 539,
      "sources": [ { "blend": "/Volumes/WORK DRIVE/Voltik 252 AD/3D/final/ONER_final.blend",
                     "scene": "Scene", "camera": "CAM_oner", "blendStart": 1 } ] },
    { "name": "S4 split", "videoStart": 540, "videoEnd": 700,
      "sources": [
        { "label": "S4L", "blend": "/…/ONER_final.blend", "scene": "Scene", "camera": "CAM_S4L",
          "blendStart": 540, "region": [0.0, 0.0, 0.5, 1.0] },
        { "label": "S4R", "blend": "/…/ONER_final.blend", "scene": "Scene", "camera": "CAM_S4R",
          "blendStart": 540, "region": [0.5, 0.0, 0.5, 1.0] } ] },
    { "name": "End card", "videoStart": 701, "videoEnd": 836,
      "sources": [ { "blend": "/Volumes/WORK DRIVE/Voltik 252 AD/3D/final/S5_endcard.blend",
                     "scene": "Scene", "blendStart": 1 } ] }
  ]
}
```

- Video frames are 1-based. `blendFrame = blendStart + (videoFrame − videoStart)`.
- `region` = normalized `[x, y, width, height]` of the picture, origin top-left. Optional; only needed when a segment
  has more than one source. The note's source is the region containing its drawing's centre (pin point, box centre,
  etc.). A drawing that spans regions, or a text-only note, gets all sources listed.
- `previous` (optional, relative or absolute) links a version to the one before it (goal 6).
- Validation: segments sorted, no overlaps, inside the video's frame count; `blend` paths absolute. Missing `.blend`
  files or gaps don't block opening; they produce the "mapping unverified" banner.

### In the app

- A video is a new kind of library item next to films. **Builder's call** whether it's a `Film` with `kind: .video`
  (reusing notes, channel, send/wait, notes panel, Claude pill) or its own type; reusing `Film` is the expected path.
  Its identity is the video's path; its data lives in `<video folder>/.shotreview/<video stem>/` like films.
- Segments show in the shot strip like shots (name, frame range, thumbnail). Selecting one jumps to it.
- Player: one `AVPlayer` on the file, zero-tolerance seeks, frame step at the track's own frame duration. The frame
  readout shows video frame, timecode and, for mapped frames, `ONER_final.blend · f 412`.
- Off for videos (hidden, not greyed): Preview/Final switch, re-render, Render Final, mark changed, shot detection.
  `shot_preview` / `shot_render` on a video return a clear error saying to export a new version instead.
- Note images: exact frame from the video file (`AVAssetImageGenerator`, zero tolerance) with the drawing composited.
- Sidebar groups versions linked by `previous` under one name (e.g. "Voltik_test · v1, v2").

### To Claude

- `shot_open` accepts a video path (plus optional `map`). Returns the item id, segments and any mapping warnings.
- Each note delivered by `shot_wait` / `shot_notes` includes: video path, video frame, timecode, segment name, the
  source(s) (`blend`, `scene`, `camera`, `blendFrame`), `mappingVerified`, and the composited image. Plain-video notes
  have no source.
- `blender_*` tools are unchanged. Claude picks the bridge by the source's `.blend` path; if that file isn't open in a
  connected Blender, Claude asks Duvan to open it.
- `Skill/shot-review/SKILL.md` (and the installed copy) gains: whenever you export a film for Duvan, write the
  `.shotmap.json` sidecar and call `shot_open` with the video (and `previous` when it's a new version); then
  `shot_wait`.

### Versions and checking fixes (goal 6)

- When a video with `previous` opens, notes on the previous version that are `fixed` (waiting for Duvan's approval)
  appear on the new version at the matching frame: same source `.blend` + Blender frame through both maps, falling back
  to the same video frame when either map lacks it.
- Check Fixes shows Before = previous version's frame, After = new version's frame, with Approve / Reopen. A reopened
  note goes back to Claude with the new frame image.

## Constraints

- Swift 6 / SwiftUI, macOS app as today; no new dependencies. Brand rules (`app-brand`, 16 pt continuous corners,
  capsule glass buttons) for any new UI.
- Existing safety rules: localhost only, `.shotreview` data from elsewhere is untrusted until confirmed (S1), never
  move/overwrite user files; the sidecar is the one new file Shot Review may write, only when Claude passed `map`
  inline, and never over an existing sidecar with different content (it writes `…shotmap.json` only if absent or
  identical, otherwise keeps the existing one and reports a warning).
- Tests: Swift tests for map parsing/validation, frame → source mapping (incl. regions and the Voltik example),
  version note carry-over; MCP harness case for `shot_open` with a video; `python3 Tools/test_e2e.py` stays green.

## Calls made after the builder review (Claude's calls; Duvan, check these)

1. **Claude looks at a video note's source.** `blender_look` gains an optional `source` input
   (`blend`, `scene`, `camera`, `frame`) as an alternative to `shot`. It works only when that `.blend` is open in a
   connected Blender (live bridge look); otherwise it returns "open <file> in Blender" and Claude asks Duvan. No
   background fallback render for video sources. The bridge gets whatever call it needs to set scene/camera/frame for
   the look and restore them after, as the current look already does for the playhead.
2. **Notes belong to the version they were made on.** They live in that version's `notes.json` with their own id. A
   newer version shows the previous version's notes that aren't approved yet (fixed, and also still-open ones,
   labelled "from v1") at the matching frame. Approving or reopening on v2 changes that same note (same id, so
   `shot_note_update` keeps working). Duvan can also approve on v1 before a v2 exists (Before only). New notes drawn
   on v2 belong to v2.
3. **A wrong map is corrected by Claude calling `shot_open` again with an inline `map`.** The inline map wins: Shot
   Review keeps its own copy of the map in the video's `.shotreview` data, replaces it, and rewrites the sidecar (it
   is Claude's file; the old one is moved to the Trash, never deleted). Editing the sidecar on disk without
   `shot_open` does nothing until the next `shot_open`. After a map change, drafts are re-mapped silently; notes
   already sent keep their old source and get a visible line "map changed — source is now …" in their payload and the
   notes panel, so nothing silently points at the wrong frame.
4. **Map errors:** `shot_open` refuses only a map it can't use at all (not valid JSON, no segments, a segment with
   `videoStart > videoEnd`, a source with no `blend`). Unsorted segments are sorted. Everything else (overlaps, frames
   past the video's end, gaps, relative or missing `.blend` paths, several sources without `region`) opens with the
   "mapping unverified" banner, and the warnings are returned to Claude so it can send a corrected map.
5. **Re-export to the same path:** the skill tells Claude to always export a new versioned name (`_v2`, …). If the
   file still changes (size, modified date or frame count differ from what was stored), Shot Review shows "this video
   changed since the notes were made" on the item and on its notes' payloads, and leaves the notes as they are.

## Left to the builder

- Data model shape (Film kind vs new type), file layout of the new code, UI details within the brand rules.
- How the frame readout and the "mapping unverified" banner look.
- Exact JSON field names in the note payload, as long as the fields above are present.
