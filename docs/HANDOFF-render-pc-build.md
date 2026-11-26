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
````
