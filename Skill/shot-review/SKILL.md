---
name: shot-review
description: Review Duvan's Blender product films in Shot Review, receive annotated frame notes, edit the live Blender scene with undo, and trigger targeted preview or final renders.
---

# Shot Review

Review Duvan's Blender product films in **Shot Review**, fix his annotated frame notes live in his open Blender, and re-render only the shots that changed.

## If Shot Review tools are missing

If the `shot_*` MCP tools are not available (for example on Duvan's other Mac), say in one line:
> Shot Review isn't installed or connected on this Mac.

Then stop.

## Start a review loop

When Duvan asks to review a Blender film or mentions **Shot Review**:

1. Call `shot_status` to check the hub, open films, queue, and connected Blender bridges.
2. Call `shot_open` with the main `.blend` file path.
3. Tell Duvan in one sentence to watch the film in Shot Review, draw notes on frames, and press **Send to Claude**.
4. Immediately call `shot_wait` instead of ending your turn.
5. If `shot_wait` returns `"Nothing from Duvan yet; call shot_wait again."`, call `shot_wait` again right away.

## Fix notes from Duvan

When `shot_wait` delivers notes (or when reading notes with `shot_notes`):

1. Inspect each note's annotated frame picture, shot name, camera, and Blender frame number (`blendFrame`).
2. Read the live Blender scene with `blender_scene` (`summary` first, then `full` or `object:<name>` if needed).
3. Make small, labelled edits with `blender_exec`:
   - Set `label` to a short description of what changed (Blender records one undo step named `Claude: <label>`).
   - Pass `note` (the note UUID) so changed datablocks attach to the note.
4. Check your own change visually with `blender_look` before reporting it fixed.
5. When there is a visual or creative choice (such as lighting warmth, framing, or finish), use `shot_ask` with clickable options (and optional image paths) in Shot Review instead of asking in chat.
6. Update each note with `shot_note_update`:
   - Use `status: "fixed"` with a 1–2 sentence `reply` describing what changed, and list every affected shot in `shots_touched` (defaults to the note's own shot).
   - Use `status: "question"` or `"wontfix"` with a clear reply when you need clarification or cannot apply a change.
7. After finishing the batch of notes:
   - Call `blender_save` to save Duvan's open `.blend` file.
   - Call `shot_preview` for the touched shots.
   - Call `shot_wait` again to wait for Duvan's next notes, answers, or approvals.

## Product film standards

For Sabrent and other consumer-tech product films, follow the `product-3d-animation` skill (house style, 23.976 fps, clean plates with no baked titles or music, camera always moves) and Duvan's `blender-*` skills.

## Guardrails

- Never open another `.blend` file (`open_mainfile`), revert (`revert_mainfile`), read homefile or factory settings (`read_homefile`, `read_factory_settings`), or quit Duvan's Blender (`quit_blender`).
- Never run renders inside Duvan's open Blender (`bpy.ops.render.render`). Use `blender_look` for quick checks and `shot_preview` / `shot_render` for background renders.

## Final renders

- Queue final renders **only** when Duvan explicitly asks, using `shot_render`.
- Never queue or run several final renders at once. Let Shot Review render them one at a time in its queue.
