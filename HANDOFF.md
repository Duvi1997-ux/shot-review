# Session hand-off (2026-11-23, final video review: ready to build)

**Goal:** Shot Review should open the finished film video Claude exports for Duvan (e.g.
`/Volumes/WORK DRIVE/Voltik 252 AD/renders/final/test_v1/Voltik_test_v1.mp4`), let him draw notes on its real frames,
and send them to Claude with each note's source `.blend`/scene/camera/frame worked out from a frame map Claude provides.

**Done so far (no code changed yet):**
- Design approved by Duvan: `docs/superpowers/specs/2026-11-23-final-video-review-design.md` (incl. the 5 "Calls made
  after the builder review").
- Build plan written: `docs/superpowers/plans/2026-11-23-final-video-review.md` (8 tasks, TDD, each with tests).
- Duvan chose **subagent-driven** execution: use `superpowers:subagent-driven-development` with that plan (fresh
  implementer per task + reviewer per task, whole-branch review at the end).

**Left to do (next step first):**
- [ ] Create branch `feature/final-video-review` from `main` (Duvan's rule: never work/commit on `main`).
- [ ] Ask Duvan once whether per-task commits on that branch are OK. He hasn't answered yet; until he says yes, leave
      changes uncommitted (reviewers then read the working-tree diff per task).
- [ ] Run Tasks 1–8 of the plan with `superpowers:subagent-driven-development`.
- [ ] Task 7 (UI): load the `app-brand` skill first; screenshot vs a system window for corners.
- [ ] Task 8 live check: ask Duvan before writing `Voltik_test_v1.shotmap.json` on WORK DRIVE.
- [ ] At the end: offer the `~/.claude` sync (`bash ~/.claude/setup/sync.sh`), since the installed skill changes.

**Gotchas:**
- `TestFilm/TestFilm.blend` is already modified in git; leave it out of every commit.
- Voltik video facts: H.264 1920×1080, 24000/1001 fps, 836 frames. Sources: ONER 1–539 (`3D/final/ONER_final.blend`),
  split 540–700 (S4L left / S4R right, both `ONER_final.blend` f 540–700), end card 701–836 (`3D/final/S5_endcard.blend`).
  Shot Review's own film for that project (`ONER_final_L1b_wip.blend`) has a different cut now (ONER 1–517, LIFT 518–680),
  which is why the map is needed.
- Never open/revert/quit Duvan's Blender or render inside it. Claude never switches his Blender file to reach a source.
- Old `shotreview-mcp` processes in already-open chats keep old code; live checks need a fresh chat.

**Verify:** `swift test --package-path App --disable-sandbox` (per-task filters are in the plan), then
`./Tools/build_app.sh --release && python3 Tools/test_e2e.py`, install to `/Applications`, add-on 1.3.0, live check
from a fresh chat (plan Task 8).
