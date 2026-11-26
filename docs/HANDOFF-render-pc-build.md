# Hand-off: building the Shot Review → render PC connection

Written 2026-11-25 by the chat that designed it and built the first tasks. This file is separate from `HANDOFF.md`
(the unfinished video-review work; don't overwrite that one) and from `docs/HANDOFF-render-pc-flamenco.md` in the
main checkout (the earlier chat's note about the PC set-up; untracked, not ours to commit).

## Goal

A render started in Shot Review can run on the office PC `render-pc` (Flamenco 3.9.3, RTX 3090) in its own lane
beside local renders, and look exactly like a local render. Design approved by Duvan:
`docs/superpowers/specs/2026-11-25-render-pc-flamenco-design.md`. Build plan (10 tasks):
`docs/superpowers/plans/2026-11-25-render-pc-flamenco.md`.

## What Duvan decided (don't reopen)

- Both machines render at once, one render per machine.
- Home = this same MacBook carried home (no second Mac).
- PC busy with someone else's render: finals wait in line, previews render on this Mac.
- Shot Review's jobs go ahead of other people's in the PC's line (priority 80).
- Build task by task with a reviewer after each (`superpowers:subagent-driven-development`), **one commit per task**
  on this branch. Never push or merge without asking.

## How to continue (next step first)

1. Load `superpowers:subagent-driven-development`. Run its `scripts/sdd-workspace <plan file>` from this worktree
   to create the git-ignored workspace, then **write `<workspace>/progress.md` from the "Ledger" section at the
   bottom of this file, verbatim** (the old workspace did not travel with the branch). Follow the skill's
   `references/resuming.md`.
2. Recreate the two shared dispatch files in the workspace:
   ```bash
   P=docs/superpowers/plans/2026-11-25-render-pc-flamenco.md
   awk '/^## Global Constraints/{f=1} /^## Review Focus/{f=0} f' "$P" > "$W/constraints.md"
   awk '/^## Appendix A/{f=1} f' "$P" > "$W/appendix-a.md"
   ```
   Briefs come from the skill's `scripts/task-brief <plan> <N>`.
3. Continue with the first task the ledger doesn't mark complete. Tasks are sequential (one implementer at a time).
4. **Task 3 needs Duvan once:** after the implementer commits the two job scripts and the installer, the controller
   sends the four new files to the PC with `tailscale file cp <file> render-pc:` (pre-authorised in the earlier
   hand-off) and asks Duvan, in one sentence, to double-click `Install Shot Review Jobs.cmd` in the PC's Downloads.
   Don't wait for him: go on with Tasks 4–9, and run Task 3's live steps 3–4 once
   `curl -s http://render-pc:8080/api/v3/jobs/types` lists `shotreview-render` and `shotreview-cleanup`.
5. After Task 10: whole-branch final review (skill's `references/final-review.md`, most capable model, point it at
   the ledger's "minor (deferred)" lines), then Duvan's finish checklist (`/simplify`, `/code-review high`,
   verification, `swiftui-pro`, `macos-app-design`, `/security-review` because it touches the network). Report
   findings first, fix only what he approves.
6. Ask Duvan before: installing a build to `/Applications`, a real Gift Ad final on the PC, toggling Tailscale for
   the lost-network test.

## Models that worked

Implementers: `opus` for judgment-heavy tasks (1, 6, 7; 9 for UI), `sonnet` for 2, 3, 4, 5, 8, 10. Task reviewers:
`sonnet` (use `opus` for Tasks 6 and 7: concurrency). Always pass `model` explicitly.

## Gotchas

- **Thin implementer reports happen.** Task 2's first report claimed done without ever running the script under
  Blender. Check each report for real evidence (commands + output) before review; resume the implementer with
  `SendMessage` to its agent id when evidence is missing.
- **Never commit** the earlier chat's files if they appear in the tree: `Tools/render-pc/Render PC Guide.*`
  (holds a private Tailscale invite link), `Setup Renders Share.cmd`, `setup-*.ps1`, `flamenco_submit_example.py`,
  `docs/HANDOFF-render-pc-flamenco.md`, `docs/remote-render-flamenco.md`. They live (untracked) in the main checkout
  at `/Users/duvan/Desktop/Personal/Apps & Plug-ins/Shot Review/`; read them there. Add files by explicit path.
- Never commit `TestFilm/TestFilm.blend`. Never touch Duvan's running Shot Review or Blender; app runs in tasks use
  `SHOTREVIEW_DATA_DIR=<scratch>`.
- The PC is shared with other people (see the Guide). Only touch jobs with `metadata.submitter = shot-review` and
  folders under `<renders>/shotreview/`. One test job at a time.
- **BAT:** version 1.23 misses textures inside linked libraries on Blender 5.3 files, so the helper uses BAT 2.1.0
  and **opens the snapshot in headless Blender**. For a 1 GB scene that costs time and memory: measure in Task 10.
  BAT 2 starts a second headless Blender to rewrite paths, with no time-out: Task 7's `BlenderPackRunner` needs an
  overall time-out. Rewritten `.blend` copies collect in `~/Library/Caches/Blender/bat/path_rewrite_files/`.
- Left on the PC by the Task 1 spike: frames folder `D:\Flamenco\renders\shotreview\spike-546eb0df\` (remove it with
  the `shotreview-cleanup` job in Task 3 step 4) and the orphan Shaman checkout `shotreview/spike-546eb0df-4uvy`.
- The Task 1 spike scene lived in the old chat's scratchpad and may be gone. Task 3's live run can build a new tiny
  scene (plane + external texture + linked library, Workbench, 480×270, folder name with a space) and pack it with
  `Tools/pack_for_render_pc.py`.
- `python3 Tools/test_e2e.py` needs `./Tools/build_app.sh` first, and it does not run `render_shot.py` under Blender.
- Measured 2026-11-25: Mac ↔ PC about 4 MB/s on office Wi-Fi (SMB over Tailscale). The share `/Volumes/Renders` is
  read-only and doesn't auto-mount after a Mac reboot.
- A `render-pc` skill now exists in `~/.claude/skills/render-pc/` (made by the earlier chat): PC facts and scripts.
- The Swift suite has been flaky under load: run it twice before calling a task done.

## Verify

```bash
swift test --package-path App --disable-sandbox
```
```bash
python3 -I Tools/test_render_pc.py
```
```bash
./Tools/build_app.sh && python3 Tools/test_e2e.py
```
```bash
curl -s http://render-pc:8080/api/v3/version
```

## Ledger (copy verbatim into `<workspace>/progress.md`)

````markdown
# SDD ledger — plan: docs/superpowers/plans/2026-11-25-render-pc-flamenco.md

Spec: docs/superpowers/specs/2026-11-25-render-pc-flamenco-design.md (approved by Duvan 2026-11-25).
Branch: claude/shot-review-flamenco-connection-8e6880 (fast-forwarded onto feature/final-video-review 48bac73).
Execution: subagent-driven, one commit per task (Duvan chose 2026-11-25). Never push/merge without asking.
Shared files for dispatches: constraints.md, appendix-a.md (this folder). Skill dir scripts: task-brief, review-package.
Untracked files from the earlier chat (never commit): Tools/render-pc/{Render PC Guide.*,Setup Renders Share.cmd,setup-*.ps1,flamenco_submit_example.py}, docs/HANDOFF-render-pc-flamenco.md, docs/remote-render-flamenco.md.

## Pre-flight scan (2026-11-25)

| Tasks | Produces vs consumes | Finding |
|---|---|---|
| 1 ↔ 7 | helper CLI + `[shotreview]` lines vs `BlenderPackRunner` | Agree. Runner supplies `--bat-wheel`/`--hash-cache` itself (not in `PackRequest`). |
| 1 ↔ 3 | spike checkout + extras vs T3 live run | Agree. |
| 2 ↔ 3 | `--config/--output-dir/--frames` vs JS args | Agree. |
| 2 ↔ 7 | config key `expectBlender` vs Swift `RenderExecutionConfig` | No task adds the Swift field. **Ruling:** Task 7 adds optional `expectBlender: String?` to `RenderExecutionConfig` (omitted from JSON when nil) — spec §4 requires it — cost if wrong: one extra field. |
| 3 ↔ 7 | job settings keys vs submission | Keys agree; values not spelled in T7. **Ruling:** `blendfile = "{jobs}/<checkoutPath>/<blendInCheckout>"`, `script = "{jobs}/<checkoutPath>/_shotreview/render_shot.py"`, `config = "{jobs}/<checkoutPath>/_shotreview/config.json"`, `storage.shaman_checkout_id = <checkoutPath>`; carry in the T7 dispatch — follows Appendix A — cost if wrong: caught by T10 live run. |
| 3 (self) | step 2 needs Duvan at the PC | **Ruling:** implementer does step 1 + commit; controller sends files (`tailscale file cp`, pre-authorised in the hand-off) and asks Duvan; live steps 3–4 run later, tasks 4–9 proceed meanwhile — plan says so — cost: T3 live check may land after T7. |
| 4 ↔ 6, 4 ↔ 8 | `RenderJob`/`AppSettings`/patch fields | Agree. |
| 5 ↔ 7 | `FlamencoAPI` | Agree (`FlamencoSettingValue` defined by T5: string/bool/int). |
| 6 ↔ 7 | `availability`, `detach`, error cases, `onStage/onRemoteJob/onNotice` | Agree. |
| 6 ↔ 8, 7 ↔ 8, 8 ↔ 9 | init params, `moveJobToThisMac`, `renderPCStatus` | Agree. |
| 9 (self) | tests optional for views | Accepted: view-level behaviour is checked live in T10. |
| 1,2,4,5,6,7,8,10 (self) | tests vs code | Agree. |

## Tasks
Task 1: dispatched (BASE 41d4a0d, implementer agent a8cdb14483173c27e, model opus)
Task 1: implementer DONE_WITH_CONCERNS at 205c5c7. Chose BAT 2.1.0 (1.23 misses a texture inside a linked library on 5.3 files). Concerns are observations; sent to review.
Task 1: carry to Task 7 — BAT 2 starts a second headless Blender to rewrite paths with no time-out: `BlenderPackRunner` needs an overall time-out.
Task 1: left on the PC — Shaman checkout `shotreview/spike-546eb0df-4uvy`, frames folder `D:\Flamenco\renders\shotreview\spike-546eb0df\` (remove with shotreview-cleanup in Task 3 step 4).
Task 1: ⚠️ live claims — controller checked the spike frames exist on /Volumes/Renders/shotreview/spike-546eb0df.
Task 1: minor (deferred): no unit tests for Manager/upload (425 retry, 417) and ProgressPrinter — a fake http.server test would cover them.
Task 1: minor (deferred): rewritten .blend copies pile up in ~/Library/Caches/Blender/bat/path_rewrite_files/ (each can be ~1 GB for real scenes) — nothing cleans them.
Task 1: minor (deferred): spaces/unicode in BAT's real layout only exercised live with spaces, no non-ASCII names.
Task 1: minor (deferred): orphan Shaman checkout shotreview/spike-546eb0df-4uvy on the PC (no API to remove a checkout without a job).
Task 1: note — helper now OPENS the snapshot in headless Blender (BAT 2 needs it): measure the time on a 1 GB scene in Task 10.
Task 1: complete (commits 41d4a0d..205c5c7, review clean)
Task 2: dispatched (BASE 205c5c7, model sonnet)
Task 2: implementer DONE at c107439 after a controller-requested real-Blender smoke run (cases a–e passed; exit code 3 confirmed). Sent to review.
Task 2: ⚠️ checked — nothing in App/, Tools/, Skill/, README or SPEC reads the old "Cycles configured for METAL GPU." log line. OPTIX/CUDA path untested on real hardware until Task 3 step 4 (live run on the PC must show `Cycles device: OPTIX`).
Task 2: minor (deferred): malformed `expectBlender` ("5.3-beta") or bad `--frames` raises a raw traceback instead of a `[shotreview] error:` line.
Task 2: minor (deferred): `--frames` isn't checked against the config's frameStart/frameEnd.
Task 2: minor (deferred): unit tests don't cover `configure_cycles_gpu`, `main()` wiring or exit code 3 (covered by a manual real-Blender smoke run only); stale `# pragma: no cover` comment.
Task 2: complete (commits 205c5c7..c107439, review clean)
Task 3: not started. Next. (Controller sends the installer to the PC and asks Duvan; see the hand-off note.)
````
