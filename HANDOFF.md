# Session hand-off (2026-11-23, final video review: built, final review + install + live check left)

**Goal:** Shot Review opens the finished film video Claude exports (e.g.
`/Volumes/WORK DRIVE/Voltik 252 AD/renders/final/test_v1/Voltik_test_v1.mp4`), Duvan draws notes on its real frames,
and Claude gets each note's source `.blend`/scene/camera/frame from a frame map (`<stem>.shotmap.json`).

**Done (branch `feature/final-video-review`, 13 commits on top of `main`, Duvan OK'd one commit per task):**
- Design `docs/superpowers/specs/2026-11-23-final-video-review-design.md`, plan `docs/superpowers/plans/2026-11-23-final-video-review.md`.
- Tasks 1–7 built with subagent-driven development, each reviewed and fix-looped to clean; plus a test-suite
  stabilisation fix (7cf7ecc) and a gap fix (9a75eef: stored map kept without sidecar; stale shown-on cleared).
- Task 8 steps 1–2: skill/README/SPEC updated (3474b9f); installed skill `~/.claude/skills/shot-review/SKILL.md`
  updated; `./Tools/build_app.sh --release && python3 Tools/test_e2e.py` fully green (169 Swift tests).
- Full ledger with every ruling and deferred minor: `.superpowers/sdd/2026-11-23-final-video-review/progress.md`
  (git-ignored; read it first — it is the recovery map). Per-task briefs/reports/diffs live beside it.

**Left (next step first):**
- [ ] Whole-branch final review: follow `superpowers:subagent-driven-development` → `references/final-review.md`
      (most capable model; point it at the ledger's "minor (deferred)" and "watch" lines; one fix wave).
      Worth triaging there: older banners (missing .blend, shared datablocks, error) may inflate the window like the
      fixed one; HubService.swift is ~3.8k lines (consider HubService+Versions.swift); duplicated test movie caches;
      ~2,400 leftover test folders in $TMPDIR; raw error in `unreadableSidecar` warning text.
- [ ] Ask Duvan before: quitting his running Shot Review and installing `build/Shot Review.app` to `/Applications`,
      installing the 1.3.0 Blender add-on, and asking him to save + restart Blender.
- [ ] Live check (Task 8 step 4) from a fresh chat — ASK Duvan first, it writes `Voltik_test_v1.shotmap.json` on
      WORK DRIVE: `shot_status` → bridgeVersion 1.3.0; `shot_open` with the video + map (ONER 1–539 →
      `3D/final/ONER_final.blend` blendStart 1; "S4 split" 540–700 two sources S4L region [0,0,0.5,1] and S4R
      [0.5,0,0.5,1], both ONER_final.blend blendStart 540; "End card" 701–836 → `3D/final/S5_endcard.blend`
      blendStart 1) → 3 segments, mappingVerified true; Duvan draws one note per segment (both split halves), sends;
      check payload sources/frames and that the image is the real video frame; `blender_look` with `source` works when
      that file is open and gives the "isn't open in Blender" message when not.
- [ ] Commit (Task 8 step 5), then `superpowers:finishing-a-development-branch` (merge only if Duvan says so; never push).
- [ ] Offer the `~/.claude` sync once (`bash ~/.claude/setup/sync.sh`): the installed shot-review skill changed.

**Gotchas:**
- Never commit `TestFilm/TestFilm.blend` (modified before this work).
- Never open/revert/quit Duvan's Blender or render in it; Claude never switches his Blender file.
- Testing the app without touching Duvan's: run a second instance with `SHOTREVIEW_DATA_DIR` in a scratchpad.
- Old `shotreview-mcp` processes in already-open chats keep old code; the live check needs a fresh chat
  (the open-film API response shape changed, so old MCP + new hub won't mix).
- Known: M2/M8 tests failed under load before 7cf7ecc; gate the final with several full-suite runs.

**Verify:** `swift test --package-path App --disable-sandbox` (169 tests), `python3 Tools/test_e2e.py`.
