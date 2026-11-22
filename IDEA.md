# Shot Review

Added 2026-11-21. Full build spec: `SPEC.md` (written 2026-11-21 for an overnight build).

Duvan: "How can we implement it for the 3D videos that we're doing? Maybe we can create a regular app."
Later the same night: native macOS app for Blender that talks to Claude.

Like VideoHub (installed in `~/Applications/VideoHub`, github.com/TensaikunYT/Videohub), but for the Blender product videos, as a regular Mac app:
- Watch a quick preview render (EEVEE or low samples) of the film.
- Draw notes on frames, press "Send to Claude"; Claude gets frame, shot and note, fixes the Blender scene and waits for the next notes.
- Render queue for final Cycles renders, one at a time in the background; re-render only the frames/shots a note touched.

Decided by Duvan (2026-11-21): the app talks to Claude through a Claude Code chat (MCP server, like VideoHub), and Claude edits the scene live in his open Blender through a small add-on.
