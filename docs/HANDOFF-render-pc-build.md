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

## Where it stands (2026-11-26, about 10:40, written because the usage limit was near)

Everything is committed on branch `claude/shot-review-flamenco-connection-8e6880`, tip `bbb3cd2` plus this note.
Nothing is pushed or merged. Working tree clean except the earlier chat's untracked files (never commit them).

**Done**
- All ten tasks built, reviewed, live-tested on the real render PC (see the ledger below).
- Whole-branch final review + its fix wave + live-run bug fixes (frame copy is listing-only; see Gotchas).
- Builds are now signed with Duvan's Developer ID (`Tools/build_app.sh`), so Little Snitch stops asking per build.
- Finish checklist run (code-review high, security-review, simplify, swiftui-pro + macos-app-design, UX/wording):
  combined list in `docs/FINISH-REVIEW-render-pc.md`. Duvan approved **A1–A10 and B1–B17**; all fixed in 13 commits
  `108e1b0..bbb3cd2` (plus B18: the PC installer picks the newest copy of each file). Details:
  `.superpowers/sdd/2026-11-25-render-pc-flamenco/finish-fix-list.md` and `finish-fix-report.md` (git-ignored
  workspace in this worktree; if the worktree is gone, the ledger below has the summary).
- Gates on the signed rebuild of `bbb3cd2`: 372 Swift tests, 29 Python tests, `test_e2e.py`, `test_mcp.py` all pass.
- Installed in `/Applications` right now: the OLDER build from `a9fda08` (ad-hoc signed, before the finish fixes).
  The previous app is in the Trash as "Shot Review (before render PC 20261126-080550)".

**In flight when this was written (results may not have been read)**
1. Scoped re-review of the finish fix wave (range `108e1b0..bbb3cd2`): **arrived, clean.** All 28 items
   addressed, nothing Critical or Important, settled rules intact. Its four minor notes are in the ledger
   ("Finish fix wave re-review"); nothing to re-run.
2. Visual check + live test of the fixed build on the PC → `task-10g-report.md` in the workspace (screenshots in
   the old chat's scratchpad `task10g/`). Read its "Findings" table first.

**Next steps, in order (Duvan already said yes to all of these on 2026-11-26)**
1. Read the two in-flight results. If either has a Critical or Important problem: one small fix dispatch + scoped
   re-check + rebuild (`./Tools/build_app.sh --release`) + gates. Minor problems go on the list in
   `docs/FINISH-REVIEW-render-pc.md` under "can wait".
2. Re-send the changed installer files to the PC: `tailscale file cp` these three from `Tools/render-pc/` to
   `render-pc:` — `shotreview_render.js`, `install-shotreview-jobs.ps1`, `Install Shot Review Jobs.cmd` (send
   `shotreview_cleanup.js` too so the set is complete). They land in the PC's Downloads beside the old ones as
   "name (1)…". Tell Duvan in one sentence: double-click the NEWEST "Install Shot Review Jobs" file there. Then
   check with `POST /api/v3/jobs/check` that a `shotreview-render` job with a bad `script` path is refused (400) and
   that a normal app render still works (script_version stays 1; no Manager restart needed).
3. Install the signed fixed build to `/Applications` (he asked for it): confirm no render is running in his app
   (`~/Library/Application Support/Shot Review/jobs.json`), quit it with
   `osascript -e 'tell application "/Applications/Shot Review.app" to quit'`, move the old app to the Trash, `ditto`
   `build/Shot Review.app` in, `open` it. Tell him open Claude chats keep the old MCP until restarted.
4. Real Gift Ad final on the PC (he chose: the shortest enabled shot of
   `/Volumes/WORK DRIVE/Blowzer/03 3D/Blowzer Gift Ad/03 Scenes/Blowzer_Gift_Ad_all_shots.blend`): with the
   `shot-review` MCP tools — `shot_status`, `shot_open` that .blend, `shot_film` to list shots, `shot_render` for the
   shortest enabled one (one final only), `shot_job` to follow. Watch `renderedOn`, `stage`, `notice`. Report time,
   where it ran, and compare one frame by eye. Never open/revert/quit his Blender.
5. Merge into `feature/final-video-review` (his choice; nothing pushed): that branch is checked out in the MAIN
   checkout `/Users/duvan/Desktop/Personal/Apps & Plug-ins/Shot Review`, which has uncommitted `TestFilm/TestFilm.blend`
   and untracked files of other chats. Use `superpowers:finishing-a-development-branch`; a fast-forward is possible
   (this branch was cut from its tip `48bac73`): `git -C "<main checkout>" merge --ff-only
   claude/shot-review-flamenco-connection-8e6880`. Check first that no untracked file there would be overwritten
   (`Tools/render-pc/` has other chats' files with different names; `docs/HANDOFF-render-pc-flamenco.md` and
   `docs/remote-render-flamenco.md` are untracked there and not in this branch).
6. Give Duvan the sentence for his Render PC Guide (in `finish-fix-report.md`, item A8): files uploaded to the
   render PC can be read by everyone who has access to it.
7. Offer (ask first; it is part of his synced setup): copy `Skill/shot-review/SKILL.md` to
   `~/.claude/skills/shot-review/SKILL.md`, then `bash ~/.claude/setup/sync.sh`.
8. Then per his global rules: move this app to "Done" in `~/Desktop/App Ideas.md` if it is listed, and show "Up next".

## Models that worked

Implementers: `opus` for judgment-heavy tasks (1, 6, 7; 9 for UI), `sonnet` for 2, 3, 4, 5, 8, 10. Task reviewers:
`sonnet` (use `opus` for Tasks 6 and 7: concurrency). Always pass `model` explicitly.

## Gotchas

- **Settled rules, proven on the real PC; do not change them:** a frame file is opened only if its name is in the
  job-folder listing taken in the same pass, and the folder only after its parent lists it (macOS's SMB client
  remembers "no such file" for a path probed too early, and every retry renews it); zero-byte placeholders are
  ignored; `.part` copy + PNG check + rename; progress counts only frames on this Mac. A quit (`detach` / Task
  cancellation) touches nothing on the PC; only `terminate()` cancels the Flamenco job; network or share trouble
  never fails a job; after `completed`, missing frames fail it only after the grace of usable passes. A job with a
  `remoteJobId` is never failed or cancelled for a local reason. Without a remote executor (MCP in-process hub) a
  saved PC job is never changed on disk. `script_version` stays 1: the app must work with the job script already on
  the PC.
- Flamenco's `steps_completed` stays 0 for our task type; never build on step counts.
- Sandboxed test runs of the app: `SHOTREVIEW_DATA_DIR=<scratch> "build/Shot Review.app/Contents/MacOS/ShotReview"`;
  settings patch keys are flat (`renderPCAddress`, `renderPCSharePath`, `previewTarget`, `finalTarget`). The reports
  `task-10d-report.md` and `task-10f-report.md` in the workspace document the working live-test setup.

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
Note: Duvan chose to continue Tasks 3–10 in the original chat (hand-off card not used). Shared dispatch files: implementer-common.md, reviewer-common.md.
Task 3: dispatched (BASE 3b1a2f8, model sonnet)
Task 3: implementer DONE at e20af63 (step 1 only). Ruling: installer restarts the Manager whenever the job types are not listed after copying (not only when it created scripts\) — spec needs the types to load; brief's rule failed on a second run — cost if wrong: one extra Manager restart. Sent to review. Live steps 2–4 pending Duvan's double-click.
Task 3: review Approved at e20af63 (no Critical/Important). Ruling: fix three minors now (installer checks the scheduled task exists before stopping the Manager; cleanup rejects cmd metacharacters in renders_root; cleanup is a no-op when the folder is gone) — files go to the PC once and Duvan runs them by hand — cost: one small fix round.
Task 3: fix round 1/5 (3 addressed pending re-review; commits e20af63..66f07e2)
Task 3: minor (deferred): installer treats only `active` jobs as busy (not cancel-requested/pause-requested/requeueing).
Task 3: minor (deferred): .cmd breaks if the Downloads path contains `&` or `'`; declining UAC closes the window silently (same as the older .cmd).
Task 3: fix round 1/5 re-review: 3 addressed, 0 open, no new breakage (head 66f07e2).
Task 3: minor (deferred): cleanup's renders_root check doesn't reject `, ; = !`; installer kills flamenco-manager by process name.
Task 3: step 2 done by controller — four files sent to render-pc Downloads with `tailscale file cp` (2026-11-25 late evening); Duvan asked to double-click `Install Shot Review Jobs.cmd`. Steps 3–4 (dry-run + live run + cleanup of spike-546eb0df) PENDING until /api/v3/jobs/types lists shotreview-render and shotreview-cleanup.
Task 3: code complete (commits 3b1a2f8..66f07e2, review clean); live steps pending.
Task 4: dispatched (BASE 66f07e2, model sonnet)
Task 4: implementer DONE at 723f7e1 (205 tests green twice). Sent to review.
Task 5: dispatched (BASE 723f7e1, model sonnet) while Task 4 is in review (different files).
Task 4: review Approved (no Critical/Important). ⚠️ date strategy: controller checked the store's decoder vs the test's (see git grep dateDecodingStrategy) — same.
Task 4: minor (deferred): no test posts the settings patch through the HTTP route (decoding + 400 mapping); hand-written decoders need a "keep in sync" comment; address accepts a path/query.
Task 4: complete (commits 66f07e2..723f7e1, review clean)
Task 5: implementer DONE at fc2cb9c (217 tests green twice). Sent to review.
Task 6: dispatched (BASE fc2cb9c, model opus) while Task 5 is in review (different files).
Task 5: review Needs fixes — Important: server-supplied job/task ids go into the URL path unvalidated. Controller-confirmed gap: session may answer polls from URLCache. Fix round 1 sent to implementer ae1e40608a7aafd45 (review head was fc2cb9c).
Task 5: minor (deferred): redirect guard compares host only (not scheme/port); decode-failure error always says status 200; `script_version` with a bool/string default untested; `URLError.cancelled` rethrown raw and undocumented; test helper throws `.notFound` as a generic failure; no test for a followed same-host redirect or a 200 with an undecodable body.
Task 5: fix round 1/5 (2 addressed pending re-review; commit 8c927a3)
Task 5: fix round 1/5 re-review: 2 addressed, 0 open, no new breakage (head 8c927a3).
Task 5: minor (deferred): `logTail` returns the whole body with no size cap.
Task 5: complete (commits 723f7e1..8c927a3, review clean after 1 fix round). Note: 8c927a3 landed while Task 6 was in flight; Task 6's review range must exclude it.
Task 6: implementer DONE_WITH_CONCERNS at 306f3c9 (231 tests green x3; lanes suite 10/10). Review range 8c927a3..306f3c9. Sent to review (opus).
Task 6: carry to Task 8 — moving a QUEUED render-PC job that still has a remoteJobId (after relaunch, before re-attach) to This Mac does not cancel its Flamenco job; the hub's move route must cancel it.
Task 6: concern for final review — two finals of one film finishing together on different lanes: auto-assembly could be skipped once if HubService runs the two onShotRendered handlers out of order.
Task 6: review (opus) Needs fixes — Important 1: stale captured job used after the availability await (re-queued shot renders old snapshot/revision). Important 2: remoteJobId survives pause/cancel/failure so Resume re-attaches to a dead Flamenco job. Fix round 1 sent to implementer a05a37af16d553f86 (review head 306f3c9), with two related gaps by controller ruling: (3) new protocol method `cancelRemoteJob(id:settings:)` (default no-op) called when the queue clears a remote id of a job no lane is running — replaces the "carry to Task 8" note; (4) loadPersistedJobs without remote executor clears remoteJobId.
Task 6: carry to Task 7 — `stop()` cancels the lane's processingTask at the same moment as `detach()`: the executor must treat Task cancellation like detach, never like terminate. Executor must implement `cancelRemoteJob(id:settings:)` (cancel-requested + delete + cleanup of that job's folder, errors swallowed).
Task 6: minor (deferred): a move/cancel during the final resolveFilm/onShotRendered awaits is overwritten by .completed (pre-existing for cancel); a detached job stays .running in memory if start() is called again in the same process (not reachable today); test gap: pause during the availability await with an .available result; test cleanup runs unstructured; "1 frames" wording in remoteFramesMissing (plan-mandated, fix wording in Task 9's ux-writing pass).
Task 6: fix round 1/5 (4 addressed pending re-review; commits 306f3c9..a09d104; 234 tests green x2, lanes 10/10)
Task 6: fix round 1/5 re-review (opus): 4 addressed, 0 open. New breakage flagged: on the executor's failure path the queue clears remoteJobId without cancelling the Flamenco job.
Task 6: Ruling: no queue change — Task 7's executor contract guarantees "a throw from `execute` that is not a cancellation/detach leaves no live Flamenco job" (it never throws on network trouble; before any other throw after submit it cancels + tidies) — the spec's executor already works that way (§5/§6) — cost if wrong: an orphan job renders on the PC and Resume submits a second one; the final review must check this contract end to end.
Task 6: minor (deferred): a stale onRemoteJob Task from an old run could write an old id after Resume re-picked the job (guard keys on job id, not run); cancelRemoteJob Task reads settings when it runs, not when the action happened; early markFailed (film/shot/script not found) on a job waiting to re-attach cancels its still-rendering Flamenco job; final-guard bail-out (merge during the snapshot await) has no test.
Task 6: complete (commits 8c927a3..a09d104, review clean after 1 fix round, 1 ruling)
Task 7: dispatched (BASE a09d104, model opus)
Task 7: implementer DONE_WITH_CONCERNS at 384160c (260 tests green x2; new suites 10/10; build clean per controller). Concerns: executor file 775 lines; submit time-out after the Manager accepted leaves an unknown job; terminate while offline skips tidy. Sent to review (opus).
Task 7: review (opus) Needs fixes — I1: submit time-out / quit during POST leaves a live unknown job and reuses the attempt folder; I2: terminate while offline abandons the running job; I3: frames-missing decided on one listing, then PC frames deleted (also unmounted share = all missing); I4: half-written PNG can still be copied (smbfs metadata caching). Fix round 1 sent to implementer a6c25fdb4568f881c (review head 384160c).
Task 7: Rulings for the fix shape: (I1) `attempt` in job metadata, attempt reserved before submit, and before any fresh submit ADOPT a still-live own job with the same shotreview_job uuid, sweep finished ones — heals lost ids from quit too — cost if wrong: an adopted job renders an older snapshot than the user re-queued (the queue only re-attaches the same Shot Review job id, so same revision). (I2) execute returns promptly; unreachable cancels go to a persisted pending-cancel list drained when the PC is next reached — so "Render on this Mac instead" works offline — cost: a job may render on the PC until the Mac is back online. (I3) re-list up to 10 times; unmounted share/absent folder = reconnecting; no folder cleanup when frames are truly missing. (I4) PNG signature + IEND check before rename. Plus small fixes 5–9 and a pure-move file split as a separate commit.
Task 7: minor (deferred): non-network errors (HTTP 500, decoding) look like "Reconnecting…" forever; BlenderVersionProbe caches per path for the app lifetime and may run synchronously on a cooperative thread; NetFSMountURLSync has no limit; a copy that outlived its wait can land after execute returned; SIGTERM to the pack helper may not stop BAT's child Blender (verify in Task 10); verify in Task 10 that Flamenco accepts DELETE straight after cancel-requested.
Task 7: fix round 1/5 (9 addressed pending re-review; commits 384160c..5729515 fixes, daa86fc pure-move split; 268 tests green x2 at each)
Task 8: dispatched (BASE daa86fc, model sonnet) while Task 7's fix round is in re-review (Task 8 does not edit the executor files).
Task 8: implementer DONE_WITH_CONCERNS at eb8accc (275 tests green x2; test_mcp.py green). Concerns: tests written after the code (no RED); HubTransport untouched; renderPC always encoded (null when unknown); real executor built in AppViewModel.makeHub(). Sent to review.
Task 7: fix round 1/5 re-review (opus): 9 addressed, split daa86fc = PURE MOVE. New breakage: Important A — lost-submit-answer job listed late is never cancelled (no record when the second listing is reachable-but-empty; drain drops a uuid entry when nothing is listed). Important B — foreground test awaits without a time limit can hang the suite. Fix round 2 sent (review head daa86fc), with smalls: drain starvation + background drain, endRemotely tidy after detach, corrupt pending file moved aside, dead makeClient, three missing tests.
Task 7: minor (deferred): no control.stop check between the sweep and the POST (a terminate during the sweep still submits, then cancels); the pre-submit sweep cleans folders of `completed` attempts whose frames were never copied (undoes "keep the frames" for a frames-missing job whose delete timed out); `tidy` deletes finished shotreview-cleanup jobs of any Shot Review install on the shared PC (filters on submitter only); a job re-queued after relaunch and cancelled before execute runs is never adopted, so its Flamenco job is left; in stopRemote a non-network failure goes to endRemotely (deletes job + folder); a terminate waits out an in-flight copy up to 60 s; folder-missing-after-done doesn't try to remount.
Task 8: review Approved (no Critical/Important). ⚠️ checked by controller: HubService is built only in AppViewModel.makeHub() and shotreview-mcp/main.swift (no checker there). ⚠️ open: test_mcp.py's new `shot_preview` call queues a job in the in-process hub (loadStateWithoutHTTP(startRenderProcessing: false), but enqueue autostarts) — may launch a headless Blender on the dummy film in the sandbox; confirm/guard in Task 10.
Task 8: carry to Task 9 — M1: a render-PC status refresh already in flight is joined even when settings changed; clear the cache/in-flight check when render-PC settings are patched.
Task 8: minor (deferred): every stale `/status` poll can trigger an SMB mount attempt via the background refresh; RenderPCHubTests cleanup is fire-and-forget; no hub-level test for an unreachable PC with a final queued (fallback + notice) or for concurrent status calls sharing one check; tests were written after the code; up to 5 s delay before each final starts when the PC host doesn't answer.
Task 8: complete (commits daa86fc..eb8accc, review clean)
Task 9: dispatched (BASE = HEAD at dispatch, see next line; model opus) while Task 7 fix round 2 is in flight (different files).
eb8accc
Task 7: fix round 2/5 (2 Important + 5 small addressed pending re-review; commit 711a6ac on eb8accc; 284 tests green x2 in a throwaway worktree because Task 9's uncommitted edits were in the shared tree)
Task 9: implementer DONE_WITH_CONCERNS at de02009 (290 tests green x2). Not seen on screen: running PC card with stage, ready/busy/needsSetup/shareNotConnected rows, Render Final sheet (leave for Task 10). Sent to review.
Task 9: review Needs fixes — I1: a late status answer overwrites a newer one in AppViewModel; I2: "Pause Final" in the Renders waiting banner picks the first running job (may be the PC final) instead of the lane-aware pause; I3: a stale field draft can be saved back over a newer address/share. Fix round 1 sent to implementer af6896cd3c6222bb7 (review head de02009), with smalls: double commit on Return+focus loss, sticky address error, accessibilityLabel replacing visible button titles, notice caption truncation.
Task 9: minor (deferred): no view-model-level tests; states not yet seen on screen (running PC card with a stage; ready/busy/needsSetup/shareNotConnected rows; Render Final sheet) → Task 10 live run must screenshot them; confirm NSWorkspace opens smb:// for Connect.
Task 7: fix round 2/5 re-review (opus): A–G addressed. New breakage: Important 1 — in the real queue order `availability` (called right before every PC job without a remote id) starts a drain that cancels a late-listed lost-answer job before `execute` can adopt it (frames re-rendered; no orphan). Important 2 — two live attempts of one job (two lost answers): one adopted, the other orphaned forever. Fix round 3 sent (review head 711a6ac). Ruling on shape: job-aware `availability(job:settings:)` in the protocol with a forwarding default; the executor's drain from it excludes that job's entries; adopt the highest live attempt and cancel the others; plus `recordedAt` decodeIfPresent and a stronger offline-terminate test.
Task 7: minor (deferred): a quit no longer interrupts the start-of-execute drain (execute may take ~2×listTimeout to return and still sends saved stops); claims are a Set, not counted; an older attempt listed late while a newer one renders competes at priority 80 until execute ends; a quit during the first/second listing throws .uploadInterrupted instead of CancellationError (a later drain can cancel the job a relaunch would adopt); two corrupt pending files in the same second share a name.
Task 9: fix round 1/5 (3 Important + 4 small addressed pending re-review; commit 13de9de; 293 tests green x2; hand-checked the status race in a sandboxed instance)
NOTE 2026-11-26 01:13: render-pc went OFFLINE on Tailscale (last seen ~00:51) and /Volumes/Renders is unmounted. Not caused by this work as far as known. Task 3 live steps and Task 10 live run are blocked until it is back. Told Duvan.
Carry to Task 10: App Transport Security — the bundled app has no NSAppTransportSecurity key and the Manager is plain http://render-pc:8080 (and maybe http://100.100.80.59:8080). Verify from the BUILT app that URLSession can reach a non-loopback http address; if ATS blocks it, add `NSAllowsLocalNetworking = true` to the Info.plist in Tools/build_app.sh (covers unqualified host names and IP literals) rather than NSAllowsArbitraryLoads.
Task 7: fix round 3/5 (2 Important + 2 small addressed pending re-review; commit 522c475; 294 tests green x2 in a throwaway worktree)
Task 9: fix round 1/5 re-review: 7 addressed, 0 open, no Critical/Important breakage (head 13de9de).
Task 9: minor (deferred): text typed into Address/Frames share while that field's earlier save is in flight, then left, is never saved (overwritten by the next sync); a generic save error now triggers a status refresh; view-model/view wiring has no tests, only the pure helpers.
Task 9: complete (commits 711a6ac..13de9de excluding Task 7's 522c475, review clean after 1 fix round)
Task 10: part A dispatched (bundle, docs, skill copy in repo, ATS check with a local stand-in, test_mcp Blender check, gates; model sonnet; BASE = HEAD at dispatch, next line). Part B (live run on render-pc, Task 3 live steps) waits for the PC to come back online and for Duvan's installer double-click.
522c475
Task 7: fix round 3/5 re-review (opus): 4 addressed, 0 open; remaining joined-drain gap judged Minor (worst case: the accepted job is cancelled and re-rendered; no orphan, no frames deleted under a live job). No Critical/Important breakage (head 522c475).
Task 7: minor (deferred): the sparing also applies when availability(job:) answers .unavailable and the job falls back to this Mac — that job's own lost-answer PC job keeps rendering on the PC until another PC-lane drain runs; no detach/cancellation check before the removal loop of older attempts (a quit can still send a cancel/delete); a refused (non-unreachable) cancel is treated as settled; cleanup for an older live attempt is submitted right after cancel-requested (with several workers it could race the last frame); an adopted job without `attempt` metadata falls back to request.job.remoteAttempt; duplicate watch + stop entries for one attempt; test gap: no assertion that the adopted attempt's folder gets no cleanup.
Task 7: complete (commits a09d104..522c475 [384160c, 5729515, daa86fc, 711a6ac, 522c475], review clean after 3 fix rounds)
Task 10a: implementer DONE_WITH_CONCERNS at 90964a2 (release build, test_e2e, test_mcp, test_render_pc green; Swift suite 297 x2). ATS does not block plain http to a Tailscale IP from the built app (no Info.plist key added). test_mcp.py starts no Blender. Sent to review.
Carry to Task 10b (live run): (1) confirm the BUILT app reaches `http://render-pc:8080` by bare name (untested: PC offline); (2) a LAN IP address stayed "not reachable" from the built app even with NSAllowsArbitraryLoads — probably macOS Local Network privacy; decide whether to add NSLocalNetworkUsageDescription to the Info.plist; (3) screenshots of the states Task 9 could not show; (4) Task 3 steps 3–4; (5) time the pack helper on a ~1 GB scene; (6) SIGTERM to the pack helper vs BAT's child Blender; (7) DELETE right after cancel-requested accepted by Flamenco.
Task 10a: review Approved (no Critical/Important).
Task 10a: minor (deferred): SPEC §9 queue paragraph wording (double parenthesis; "Preview waits…" banner is per lane); SPEC §20 "One render at a time" now stale (per machine); README and SPEC §9 omit the busy-PC rule (finals wait in line, previews go to this Mac) and that the Mac still encodes; skill: the finals guardrail also belongs under "Guardrails"; build_app.sh guards the pack helper copy with `if -f` while the other new copies fail loudly; check `stage` is really present on shot_preview/shot_render results as SPEC/skill say.
Task 10a: complete (commits 522c475..90964a2, review clean). Task 10b (live run) and Task 3 steps 3–4 still pending: render-pc offline since ~00:51 on 2026-11-26.
Final review: dispatched on the code as it stands (BASE 48bac73 = branch start, HEAD 90964a2), model fable. Live-run fixes, if any, get their own scoped review afterwards.
Final review: first run cut off by a usage limit; agent a2930f1edeb282be7 resumed (2026-11-26).
Final review (fable) of 48bac73..90964a2: "With fixes". C1: relaunch with the film's drive unmounted makes the queue markFailed a re-attaching job → cancelRemoteJob kills the user's own PC render (and sibling: executor throws before the follow loop for a re-attaching job → id dropped without cancel). I1: completed job with no output folder = "Reconnecting…" forever (render_shot.py exceptions exit 0). I2: a merged newer revision keeps the old remote id; adoption ignores metadata revision → old scene's frames delivered as the new revision. I3: saved stops/failed tidies never drained unless a PC-lane job starts; cancelRemoteJob has no folder cleanup/offline record. I4: cleanup.js root check misses `, ; =` → rmdir on the wrong folder; root unvalidated in Swift. I5: no ATS/local-network keys in the built app. I6: BAT rewritten .blend copies (~1 GB each) accumulate in ~/Library/Caches. Plus minors.
Final review audit overturned two rulings narrowly: (1) "no queue change; the executor guarantees no live job after a throw" is false before the follow loop for re-attaching jobs → fixed in the wave (C1.3); (2) persisting the no-remote-executor downgrade of PC jobs → fixed (S1), because the shotreview-mcp in-process hub would wipe a detached job's id.
Ruling: final fix wave = everything in final-fix-list.md (C1, I1–I6, S1–S10), one fixer (opus), then exactly one scoped re-review — the list is what the reviewer marked FIX NOW plus cheap items that protect local-only use (S3) and long first uploads (S2) — cost if wrong: a larger wave than strictly needed.
Ruling: I5 — add NSAllowsLocalNetworking + NSLocalNetworkUsageDescription even though Task 10a saw no ATS block for a Tailscale IP (its test reached the Mac's own address, weak evidence) — narrow and harmless — cost if wrong: none; if still blocked in the live run, revisit.
Final fix wave: dispatched (BASE 4985463, model opus).
2026-11-26 morning: render-pc back online; Duvan ran the installer — /jobs/types lists shotreview-render and shotreview-cleanup (the versions sent at 66f07e2). /Volumes/Renders not mounted yet.
Task 3 live steps 3–4: dispatched (model sonnet, no commits; uses frozen copies of the scripts from 4985463) in parallel with the final fix wave. Its findings on E1–E6 (exit codes, DELETE after cancel, listing lag, argv) feed the wave's re-review and Task 10b.
NOTE: the final fix wave changes shotreview_cleanup.js (I4) and possibly shotreview_render.js → re-send the changed files to render-pc after the wave and ask Duvan to double-click the installer once more (copy only, no restart).
Task 3 live steps 3–4: DONE (report task-3-live-report.md). B dry-runs PASS; C pack+render frames "1,3-4" PASS (exactly 0001/0003/0004, `Cycles device: OPTIX (NVIDIA GeForce RTX 3090)`, picture matches the local Metal render); D cleanup PASS (folder gone, second run no-op, spike-546eb0df removed). E1 version guard: task fails exit 3, error line in logtail. E2 CONFIRMED BUG (= final review I1): exception → job `completed`, no folder. E3 cancel-requested + DELETE both 204 at once, job gone; Blender stop not proven (watch in Task 10b). E4: completed 0.1–0.4 s after last Saved; frames visible on the Mac within 1 s; 0-byte placeholders appear at frame start; **SMB negative cache: touching the output folder before it exists makes the Mac answer "No such file" for ~24 s+ — list the parent first** (sent to the fix-wave implementer as a requirement). E5: pack 1.06 s / 0.67 s on a tiny scene; submit→active 2–21 s. E6: argv order and spaces/ñ intact. DELETE removes the job's Shaman checkout. Mac clock 37.7 s behind the PC.
Task 3: complete (code 3b1a2f8..66f07e2 review clean; live steps passed 2026-11-26). Left on the PC: orphan checkout shotreview/BA3D1189-FC89-417F-8B6B-25BB0C34B6FF-qoo3 (~100 KB).
Final fix wave: implementer DONE_WITH_CONCERNS, 13 commits 4985463..2abcdf5 (C1, I1–I6, S1–S10 all reported fixed; live findings applied: parent-first share listing, placeholder test). 323 Swift tests green x3; RenderPC suites 10/10; Python 29; release build + e2e + mcp green. Only shotreview_cleanup.js changed among the PC files. Concerns: adoption orphans the freshly packed checkout (pre-existing); the drive hold is in memory only. Sent to the one scoped re-review (opus).
Ruling: do not re-send shotreview_cleanup.js to the PC right now — the installed version is compatible, the Swift side now validates the renders root and refuses a cleanup with a bad root, and Taildrop would save a second copy as "shotreview_cleanup (1).js" which the installer would not pick up; ask Duvan to delete the old four files in the PC's Downloads first, then re-send and re-run, at his convenience — cost if wrong: the PC keeps the looser root check until then.
Task 10b: dispatched (live run through the built app on render-pc, model opus), in parallel with the re-review.
Final fix wave re-review (opus, head 2abcdf5): C1, I1–I6, S2–S10, L1–L4 ADDRESSED; changed tests correctly re-pinned. S1 partly: residual Important — in a queue with no remote executor (the MCP in-process hub while the app is closed) `enqueue`'s duplicate merge still matches a saved queued render-PC job: it retargets it to This Mac and saves it, and if it had a remoteJobId with a new revision the id is dropped with no cancel and no saved stop (orphan render on the shared PC). No Critical.
Ruling: the S1 residual is real and load-bearing; smallest fix = in `enqueue`'s duplicate match skip `.renderPC` jobs when there is no remote executor (append a new This Mac job instead). It goes into the live-run fix dispatch together with whatever Task 10b finds and these cheap minors: `failOrHold` must not overwrite a paused/cancelled job as failed; log the hold once and read film.json off the hub actor; validate the normalized renders root (`D:/` accepted by Settings but refused by the executor) — one more small dispatch + scoped re-review is justified because the live run produces fixes anyway — cost if wrong: one extra round.
Final fix wave: minor (deferred): a held job delays behind another PC job started meanwhile; redundant cancel after a queue-side failure post-tidy; pausing a queued PC job deletes its not-yet-copied PC frames (a running one copies first); no quit re-check after the last copy pass in the failure branches (completed job only); BAT tracing/hashing prints nothing and counts toward the 10-minute quiet limit of the pack runner; adoption leaves the freshly packed checkout unused; cancelRemote doesn't re-check the fetched job's submitter; the BAT-cache cleanup could remove a rewritten copy another BAT user is using.
Task 10b (live run through the built app, from 2abcdf5): T1 status PASS (built app reaches render-pc by bare name; no Local Network prompt); T2 preview on PC PASS (17 s); T3 two lanes PASS; T4 pause/resume PASS (resume sent frames 5-48 to <uuid>-2); T5 quit/relaunch re-attach PASS; T6 fallback PARTIAL; T7 move to this Mac PASS; T8 FAIL; T9 picture PASS (PSNR 87 dB, OptiX vs Metal); T10 screens PASS; T11 timings done (pack 1–2 s on TestFilm; queue→first frame 18–38 s). PC has 2x RTX 3090 per the log.
Task 10b bugs: B1 progress double-counts PC `Saved:` lines with a timestamp prefix (91/48); B2 PRE-EXISTING: `/usr/bin/taskpolicy` hard-coded but macOS 27.2.1 has it at /usr/sbin → every local Background-priority render fails (default for finals; also breaks fallback and Render on This Mac Instead; affects Duvan's installed app too); B3 fast PC renders fail "N frames didn't reach this Mac" — SMB folder listing stale ~30 s vs 20 s give-up; B4 "Waiting in line" shown when the PC is idle. Minor: retry of a failed PC preview resends all frames; first status check after first launch said unreachable once; no PC log lines in the job log for renders under 30 s; currentFrame null for PC jobs; copied frames keep the PC's file times (clock 37 s ahead); delivery file versioning `_v001` for "Final v2" (pre-existing naming).
Ruling: one live-fix dispatch (opus) with live-fix-list.md = B1–B4 from the live run + R1–R4 from the final re-review, then one scoped re-review and a short live re-test of T6/T8/counter — B2 is pre-existing but breaks this feature's fallback, so it is in scope — cost if wrong: one more round.
Ruling: B3 fix shape — copy by exact file name the frames Flamenco's step count says are finished (never open a name before its step is reported), listing stays as second source, final grace 90 s — avoids both the stale listing and the negative name cache — cost if wrong: if step counts lag or mis-order, frames arrive via the listing as before.
Live fix: dispatched (BASE 2abcdf5, model opus).
2026-11-26: Duvan said "install the fixed build when it's ready" — authorises installing this branch's release build to /Applications once the live fix is re-reviewed and re-tested (quit his running Shot Review first only when no render is running in it; keep the old app in the Trash; relaunch). Repo skill copy → ~/.claude/skills is NOT covered: offer it.
Live fix: implementer DONE_WITH_CONCERNS, 5 commits 2abcdf5..5f2faed (B1–B4, R1–R4 reported fixed; 338 Swift tests x3; B2 proven with a real Background-priority render via /usr/sbin/taskpolicy). Concern: adopted/re-attached jobs don't use step counts (listing + completed rule + 90 s grace only). Sent to scoped re-review (opus) and a live re-test (sonnet) in parallel.
Live fix re-review (opus, head 5f2faed): B1–B4, R1–R4 all ADDRESSED; no Critical, no Important. Adopted/re-attached jobs without step counts judged acceptable to ship (progress may stall up to the listing refresh, then all frames copy by exact name on `completed`).
Live fix: minor (deferred): each timed-out film reload on a hung project drive leaves a GCD thread blocked (held job retries every 15 s → pool could fill after ~15 min of hang; fix: one reload per film at a time); a film removed from the library during a reload's read can be re-added; "Starting on the render PC" can show outside the queued wait (no active task but job not yet completed); notes/channel load and persistFilm of a reloaded film still run on the hub actor; a wrong comment at RenderQueue.swift:1004; follow-up: read `settings.frames` from GET /jobs/{id} so adopted/re-attached jobs use step counts; a task retried by Flamenco inside one final job skips a crashed frame's zero-byte placeholder → fails after the grace; a hung copy shows "Copying frames" with no limit; saved settings holding `D:/` aren't re-checked at load; design spec text not updated for the "Starting on the render PC" stage.
Live re-test (Task 10c, built from 5f2faed): R-T2 counter PASS (385 s Cycles final, never above files on disk); R-T3 fallback + Background local final PASS (/usr/sbin/taskpolicy); R-T4 stage PASS; R-T5 quit/relaunch during a fast render PASS (4.2 s); R-T6 pause/resume PASS; R-T7 move to this Mac PASS. **R-T1 FAIL: B3 not fixed** — fast previews freeze on "Reconnecting…" forever (3 of 6; folder lists all 48 names but stat/open of uncopied names says "No such file" for 7+ min until remount). Also: stage flips to "Starting…" during copying after completed; "Waiting in line" behind our own cleanup job; first status after launch "not reachable" again; once the share remounted as /Volumes/Renders-1 → "share isn't connected".
Ruling (overturns my B3 fix shape): exact-name opens are banned — macOS's SMB client negative-caches a name opened before it knew the file and every retry renews the entry. New shape: open a frame only when its name is in the current folder listing; after `completed` wait out the stale listing up to 180 s; a listed name that won't open is backed off 30 s, never hammered, and ends in frames-missing after the grace (no unbounded loop); add a kernel watch on the folder (O_EVTONLY + DispatchSource) hoping the SMB client then refreshes listings like it does for Finder — unproven; plus stage fixes, one retry on the first unreachable status, and finding the share at its real mount point (Renders-1). Cost if wrong: fast PC previews may take up to ~60 s longer at the end; correctness is not at risk.
Live fix round 2: sent to implementer ad6a13aa7ac0dae03 (BASE 5f2faed).
Live fix round 2: implementer DONE_WITH_CONCERNS, commits 50e5af9, 8e63cb0, 67842ef (listing-only opens, 180 s grace after completed, per-name back-off, folder watch, stage fixes, status retry, share found at its real mount point; 346 Swift tests x3).
Ruling: round 2's grace also counted unreachable time after `completed` → a render finished while the Mac was away would fail and strand its frames when the share takes >180 s to come back (breaks goal 6). Sent back (round 3): the grace counts only passes where the share and Manager answered; unreachable time never fails a job, before or after `completed`. Cost if wrong: none (stricter safety).
Live fix round 3: implementer DONE, commits 6b46740, b6c8fdf (grace counts only usable passes; flaky margins removed; 347 Swift tests x3). Rounds 2+3 (5f2faed..b6c8fdf) sent to scoped re-review (opus) and live re-test (sonnet) in parallel.
Live fix rounds 2+3 re-review (opus, head b6c8fdf): Q1, Q2, Q4–Q9 MET; Q3 not met for a bad-PNG name (re-copied every pass, no back-off). New breakage — Important: the share fallback `statfs(sharePath)` runs unbounded on a cooperative thread (RenderPCStatus.swift:96 via RemoteFollow.swift:104, 483): with a share mounted under an alias and hung, the follow freezes and Cancel/Move can't act until SMB times out; fix = answer the fallback from the getmntinfo table. Minor: bad PNG re-copied every pass for 180 s; strict flapping never ends a job with truly missing frames (escapable by Cancel/Move); no stop check after copyPass in the completed branch → a quit during the last copy can reach tidy() and touch the PC; "waiting for the film's drive" time after completed counts as usable; watch open/remount race keeps a stale watch; watch nudges allow ~2 passes/s (4× more Manager calls + listings on the shared PC); hub hung-volume test weakened to order-only; the two unreachable-after-completed tests don't prove the gap is excluded.
Ruling: these go into ONE last small patch after the live re-test reports (so it can include live findings too): statfs → mount table; stop check after copyPass; back-off for bad PNG; min gap between passes = pollInterval/2; drive-wait clears lastUsablePass; flapping credit min(gap, pollInterval). Then a final quick re-check and install.
Second live re-test (Task 10d, built from b6c8fdf): ALL PASS. S-T1 fast previews 10/10 completed on render-pc, app-completed minus Flamenco-completed min 2.7 s / median 3.7 s / max 5.3 s; the stale listing never appeared this time (shell listing reached 48 within 0.4–2.2 s vs 30–54 s in the morning — cannot say whether the folder watch is why). S-T3 slow frames arrive ~4.4 s after the PC saves them, counter never above files on disk, cancel tidies (job gone 1.5 s, folder 12 s). S-T4 relaunch re-attach 4.7 s; pause/resume only missing frames; fallback + Background local final; move to this Mac continues from the first uncopied frame. S-T5 unmounting the share mid-render: app remounts within 2–3 s; job never failed. Notes: Flamenco `steps_completed` stays 0 for our task type (so the removed step-count path would never have helped); stage was empty ~30 s during repeated unmounts and "Reconnecting…" lingered ~30 s after; no follow-loop lines in the app log; a PC final at priority 80 ran ahead of another user's remaining frames (as Duvan chose).
Final small patch (round 4): sent to implementer ad6a13aa7ac0dae03 — P1 statfs → mount table (Important), P2 stop check after the last copy pass, P3 bad-PNG back-off, P4 min gap between passes, P5 drive-wait clears usable time, P6 flapping credit, P7 Reconnecting stage shown/cleared promptly, P8 follow-loop log lines, P9 stronger tests. Then quick re-check + smoke on the PC, then install.
Live fix round 4: implementer DONE, commits 13eccd7, a9fda08 (P1–P9; 355 Swift tests x3). Sent to a quick scoped re-review (opus) and a live smoke on the PC (sonnet) in parallel; install follows if both are clean.
Final patch re-review (opus, head a9fda08): P1–P9 all MET; no Critical, no Important.
Final patch: minor (deferred): stage-change log lines are not rate-limited (a flapping share writes ~1–2k lines/hour); a project drive flapping every other pass after `completed` never adds usable time (job with truly missing frames waits while it flaps); `remount()` may now start a NetFS mount every ≤2 poll intervals and abandoned attempts could pile up if NetFS hangs (add a single in-flight flag); pre-existing: after `completed`, a pass whose copy timed out counts as usable, so a share that lists but hangs on reads can use up the grace and fail the job; a Cancel during the last copy after `completed` ends the job as cancelled even if every frame arrived.
Live smoke of the final build (Task 10e, a9fda08): BLOCKED, no test ran — Little Snitch on this Mac showed "claude via Shot Review wants to connect to render-pc … Shot Review has been modified" for the fresh ad-hoc build; not clicked (the owner's security decision). This also explains the earlier "first status says not reachable" observations. Every rebuilt (ad-hoc signed) copy will prompt once.
Ruling: installed anyway on Duvan's standing instruction ("install the fixed build when it's ready") — the final patch passed its re-review (P1–P9 MET, nothing Important), 355 tests x3, and the commit before it passed the full live re-test; the smoke of the last patch is blocked by his firewall prompt, not by the code; his installed app was broken for local Background finals (taskpolicy) — cost if wrong: a regression in the last small patch reaches his app; the previous app is in the Trash.
INSTALLED 2026-11-26 08:05: /Applications/Shot Review.app = build from a9fda08 (release, ad-hoc signed). Old app (built Nov 24) moved to ~/.Trash/"Shot Review (before render PC 20261126-080550).app". His app had no running or queued jobs. Relaunched.
2026-11-26 08:30: Duvan said "go for it" to the open list (smoke test, finish checklist, merging, stable signing identity, a real Gift Ad final on the PC).
Signing: this Mac already has "Developer ID Application: Duvan Prieto (QGTP7A46YH)"; Tools/build_app.sh now signs with it (override SHOTREVIEW_SIGN_IDENTITY; falls back to ad-hoc). Build from this commit is signed, TeamIdentifier QGTP7A46YH, `codesign --verify --deep --strict` OK.
Finish checklist: reviewers dispatched in parallel (report-only): simplify, code-review high, security-review, swiftui-pro + macos-app-design, ux-check/ui-polish/asset-check/ux-writing. Controller runs the verification gates. Findings → one combined list for Duvan; fix only what he approves.
Finish checklist: five reviews done (0 critical; important: code-review 4, security 2, simplify 2, UX 3, SwiftUI/Mac 0). Combined list written to docs/FINISH-REVIEW-render-pc.md (A1–A10 important, B1–B17 worth doing now, C1–C19 can wait). UX reviewer could not load the icons8 skills (told Duvan). Nothing fixed: waiting for Duvan's approval per his finish-checklist rule. Signed build NOT installed yet (install once, after the approved fixes). Smoke test 10f still running.
2026-11-26 ~09:30: Duvan's answers — fix A1–A10 and B1–B17; A8: tighten the job script and give him a sentence for the Guide (no Tailscale change now); merge into feature/final-video-review after the fixes (no push); real Gift Ad final = shortest enabled shot of 03 Scenes/Blowzer_Gift_Ad_all_shots.blend, after the fixes are installed.
Finish fix wave: dispatched (BASE 108e1b0, model opus) with finish-fix-list.md (A1–A10, B1–B17, plus B18: installer picks the newest copy of each file so a Taildrop re-send works). Fixer must not run build_app/e2e/mcp while smoke 10f uses build/.
After the wave: one scoped re-review → controller runs build + e2e + mcp → re-send the four installer files to the PC → install the signed build → Gift Ad final → merge into feature/final-video-review.
Smoke of the last patch (Task 10f, signed build of a9fda08 + signing): ALL PASS, no bugs. Little Snitch did not block the Developer-ID-signed build (first status check said ready). K1 5/5 fast previews (copy tail after Flamenco completed 5.4–13 s; SMB listing lag, no frames lost); K2 pause/resume/move OK, counter never above files; K3 re-attach 6.8 s; K4 unmount → back in 2.9 s, "Reconnecting…" shown 3.4–6.5 s; K5 7 log lines per fast preview; K6 fallback + Background local render. PC left clean.
Note for later: copy tail after `completed` varies 3–13 s between runs (macOS SMB listing lag); acceptable; a transport that doesn't depend on SMB listings would remove it.
Finish fix wave: implementer DONE_WITH_CONCERNS, 13 commits 108e1b0..bbb3cd2 (A1–A10, B1–B18 reported fixed; 372 Swift tests x3; node harness for both job scripts). Not run by the fixer: build/e2e/mcp, UI on screen, the Windows installer. Re-send to PC: shotreview_render.js, install-shotreview-jobs.ps1, Install Shot Review Jobs.cmd. Sent to scoped re-review (opus); controller builds and runs e2e/mcp.
Finish fix wave gates (controller, signed rebuild of bbb3cd2): release build signed TeamIdentifier QGTP7A46YH, codesign verify OK, test_e2e PASS, test_mcp PASS, 29 Python tests OK, 372 Swift tests PASS. Verified on the real Manager: GET /api/v3/jobs returns settings.blendfile as submitted (`{jobs}/…`), so B4/A8 assumptions hold.
IN FLIGHT when the hand-off was written (2026-11-26 ~10:40, usage limit near): (1) scoped re-review of the finish fix wave, agent a48332b595e5bbfee (opus), diff review-108e1b0..bbb3cd2.diff — its verdict comes back as a message to the old chat, NOT a file; if lost, re-dispatch it (prompt = "Re-review the finish fixes", inputs listed in finish-fix-list.md / finish-fix-report.md). (2) visual check + live test of the fixed build, agent ad2f3c6ff530382e9 (sonnet) → writes task-10g-report.md in this folder (screenshots under scratchpad/task10g).
Finish fix wave re-review (opus, head bbb3cd2) ARRIVED after the hand-off was written: A1–A10 and B1–B18 all ADDRESSED; no Critical, no Important; tests re-pinned, not weakened; settled rules intact. Minor (can wait): (1) pack helper error "Render PC asked for files that aren't part of this scene: <paths from the Manager>" still reaches errorMessage (Tools/pack_for_render_pc.py:573 → RenderPCPacker.swift:126) — print paths to the log, raise a fixed sentence; (2) "Can't reach the render PC." as a job error has no next step, and an unreadable answer shows "The render PC sent an error (200)."; (3) a job of ours whose id was never saved and whose blendfile isn't listed is left alone — the PC renders it in full ahead of the new attempt and its job/checkout/folder stay; (4) visual: status dot baseline in Settings; the stacked button row may overflow at narrow widths (see task-10g-report.md).
To verify on the first real render after the PC gets the tightened script: Flamenco hands the job script `{jobs}` UNEXPANDED (expected; if a two-way variable is ever added on the PC, the script would refuse every render with a 4xx).
Note: the installed ~/.claude/skills/shot-review/SKILL.md comes from another branch (voice notes, no render-PC section); the new guardrail reaches Claude only once the skill copies are merged and reinstalled.
STILL IN FLIGHT: visual check + live test (agent ad2f3c6ff530382e9) → task-10g-report.md.
````
