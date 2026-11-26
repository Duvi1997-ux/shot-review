# Render on the render PC (Flamenco) — design

Date: 2026-11-25 · Status: draft for Duvan's approval

Background and PC setup: `docs/remote-render-flamenco.md`, `docs/HANDOFF-render-pc-flamenco.md`.

## Why

Renders tie up Duvan's Mac. The office PC `render-pc` (RTX 3090, Flamenco 3.9.3, reachable over Tailscale from the
office and from home) is set up and tested. Duvan wants a render started in Shot Review, by him or by Claude through
`shot_preview` / `shot_render`, to be able to run on that PC and show progress and results exactly like a local render.
The Mac stays the editing and review machine.

Duvan decided (2026-11-25):

- **Both machines can render at once**, one render per machine.
- Home means **this same MacBook carried home**, not a second Mac running Shot Review.
- When the PC is busy with someone else's render: **finals wait in line, previews don't** (they render on this Mac).
- Shot Review's jobs **go ahead of other people's** in the PC's line.

## What we measured (2026-11-25, Mac on office Wi-Fi)

| Fact | Number | What it means |
|---|---|---|
| Mac ↔ PC file speed (SMB read, 8 in parallel) | about 4 MB/s | A 1.1 GB scene takes about 5 minutes to send |
| 720p preview PNG | 1.3 MB | About 3 frames per second come back |
| Cycles 1080p / 1024 samples | 3090: 36 s, Mac far slower | Long Cycles finals are where the PC wins |
| EEVEE blockout, 1,200 frames | PC 8.5 min vs Mac about 8 min | Light renders gain no speed; they only free the Mac |

Every render sends a fresh copy of the scene file (each snapshot is a new file), so quick previews are faster on the Mac.

## Goals

1. A setting picks where each kind of render runs: **Previews: This Mac / Render PC**, **Finals: This Mac / Render PC**.
   Defaults: previews on This Mac, finals on the Render PC.
2. A render on the PC looks the same in Shot Review as a local one: progress bar, frames counter, ETA, pause, resume,
   cancel, the finished `shot.mov`, final delivery to `renders/`, Check Fixes, notifications.
3. **Two lanes:** one render at a time per machine. A final on the PC never blocks a preview on the Mac.
4. If the PC can't be used when a job is about to start, the job **renders on this Mac instead** and says why.
5. Works the same from the office and from home (Tailscale name `render-pc`, nothing to switch).
6. A PC render **survives the Mac**: closing the lid, quitting Shot Review or going home doesn't stop it. Shot Review
   picks the job up again when it's back.
7. `shot_preview` / `shot_render` keep their inputs. Their results and `shot_job` also say where the job ran.
8. Scenes with outside files (textures, linked `.blend` libraries, caches, fonts) render correctly on the PC.

## Non-goals

- More than one render PC, or more than one worker. One task per job; no splitting a shot across machines.
- Encoding video on the PC. The Mac encodes, as today.
- Installing or updating Blender, add-ons or Flamenco on the PC from Shot Review.
- Changing how Duvan's live Blender or the bridge add-on works (no add-on update needed for this).
- Rendering video-review films (they have no shots to render; unchanged).
- Picking a PC render up from a different Mac. The job is remembered in this Mac's `jobs.json`. (Each Flamenco job
  still carries film, shot, kind and revision in its metadata, so it is readable on the Flamenco page and a second
  Mac could be supported later.)

## Anti-goals

- A render that silently produces a different picture on the PC (missing texture, wrong device, wrong color settings).
  Missing files are reported, never ignored.
- A final that restarts from frame 1 because the network dropped.
- Frames or scene copies piling up on the PC's `D:` drive forever.
- Anything that makes local-only use worse or slower when the PC is off.

## Constraints

- Flamenco API has no login; it is reachable only inside Duvan's Tailscale network. Shot Review talks only to the
  address in Settings (default `http://render-pc:8080`).
- The frames share `\\render-pc\Renders` is read-only from the Mac (`/Volumes/Renders`). The Mac can't delete there.
- Flamenco's task log reaches the Manager in chunks (10 KB or 30 s), so it lags. Step counts and files on the share
  are immediate.
- The Manager only looks for its `scripts` folder at start-up, so the first job-script install needs one Manager restart.
- Shot Review's rule stays: Claude queues finals only when Duvan asks. Now "one at a time" means per machine.
- The Mac's Blender is 5.3.0 and the PC's must match. Films that render with user add-ons need those add-ons on the PC.
  Neither can be read from the Flamenco API, so both are checked by the render script on the PC (see §4).
- **The PC is shared.** Other people send their own Flamenco jobs to the same single worker
  (`Tools/render-pc/Render PC Guide.md`), their frames go to `D:/Flamenco/renders/<their name>/`, and anyone on the
  Flamenco page can cancel or delete any job. Shot Review only ever touches jobs and folders it created.
- Final frames are 16-bit PNGs at full size, several times larger than the 1.3 MB preview frames measured. On a slow
  link, copying them back can take longer than a fast (EEVEE) final takes to render.

## Approaches

**Getting the scene and its files to the PC**

| | How | Trade-off |
|---|---|---|
| **A. Trace and send only what's new (picked)** | A Python helper run by the Mac's Blender uses Blender Asset Tracer (BAT, the tool Flamenco's own add-on uses) to list every file the snapshot needs, fix paths, hash them and upload to Shaman only what the PC doesn't have | Textures and libraries go once; only the snapshot `.blend` goes each time. Needs BAT to read Blender 5.3 files (see Risks) |
| B. Pack everything into one file | Headless Blender opens the snapshot, packs all textures and libraries, saves one file, upload that | No tracer needed, but every render resends every texture. At 4 MB/s that is unusable for final scenes |
| C. Keep a synced copy of the project on the PC | Sync the project folder to `D:` and render from there | Flamenco doesn't support sync folders; 22 GB to keep in step; the handoff ruled it out |

**Running the job on the PC**

| | How | Trade-off |
|---|---|---|
| **A. Own job script, same render script (picked)** | `shotreview_render.js` installed once on the PC runs `render_shot.py` (shipped inside each job) through Flamenco's `blender-render` command | Same settings logic as local renders. One-time install on the PC |
| B. Built-in `simple-blender-render` | Bake camera, range, engine and samples into a prepared `.blend` on the Mac first | No install, but opens and resaves a 1 GB file on the Mac for every job and can't force OptiX |

**Getting frames back**

| | How | Trade-off |
|---|---|---|
| **A. Copy frames while it renders (picked)** | Shot Review copies each finished PNG from the share into the normal local frames folder; the Mac encodes as today | Local folder is identical to a local render, so encode, resume and Check Fixes need no change. Copy time hides inside render time for Cycles |
| B. Encode on the PC, copy only the MOV | Flamenco `frames-to-video` | Smaller transfer, but a second encoder to keep matching `VideoEncoder` (color tags, ProRes settings), and no local frames for resume |

Duvan left the how to Claude; these picks are Claude's.

## How it works

```
enqueue ──▶ job.target = setting for its kind (This Mac / Render PC)
                │
      ┌─────────┴──────────┐
  Mac lane              PC lane                       (one running job each)
  BlenderRenderExecutor FlamencoRenderExecutor
  (unchanged)             1 check PC is usable ── no ──▶ move job to Mac lane, with a notice
                          2 pack + upload (Python helper, progress shown)
                          3 submit Flamenco job, remember its id on the RenderJob
                          4 poll job + copy finished frames into the local frames folder
                          5 done ──▶ RenderQueue encodes and delivers exactly as today
                          6 tidy the PC (delete Flamenco job + its frames folder)
```

### 1. Two lanes in `RenderQueue`

- `RenderJob` gains `target` (`thisMac` / `renderPC`; old `jobs.json` entries read as `thisMac`), `remoteJobId`,
  `stage` (short text for the Renders list: "Sending scene 45%", "Waiting for the render PC", "Copying frames",
  "Reconnecting…") and `notice` (why a job fell back).
- The queue keeps one running job, process handle, stop intent and progress parser **per lane**, and one processing
  loop per lane. Inside a lane the order is unchanged: previews before finals.
- The "Preview waits for the final render of …" banner only shows when both are in the same lane.
- `HubService` sets `target` from Settings when it queues jobs. The Render Final sheet shows a **Render on** picker,
  pre-set from Settings, for that batch.
- Tests and callers that pass no remote executor get today's single-lane behaviour.

### 2. Is the PC usable? (checked when a PC job is about to start)

All must pass, with a 5 s limit: Manager answers `GET /api/v3/version`; at least one worker is `awake`; job type
`shotreview-render` exists with the version Shot Review expects; Shaman is enabled; the frames share is mounted
(Shot Review tries to mount `smb://render-pc/Renders` itself, quietly, with the saved keychain login).

If any fails, the job moves to the Mac lane with a `notice` such as "Render PC not reachable. Rendering on this Mac."
The notice shows on the job row, in the job's log, and in the MCP result. Once a job has been submitted to the PC it
never moves by itself (see §6).

**Busy with someone else's render** (the Manager has active or queued jobs that Shot Review didn't submit):

- A **preview** doesn't wait: it moves to the Mac lane with the notice "Render PC is busy with another render.
  Rendering on this Mac."
- A **final** is submitted anyway and waits. Its stage reads "Waiting in line on the render PC" until its task
  starts, and the row offers **Render on this Mac instead**.
- Shot Review submits at Flamenco priority 80 (other people's jobs default to 50), so its jobs start before other
  waiting work. Flamenco never interrupts a task that is already rendering; with other people's chunked jobs the wait
  is one chunk.
- Shot Review's own jobs are recognised by a `submitter: shot-review` metadata field, never by name.

### 3. Pack and upload: `Tools/pack_for_render_pc.py`

Run as `Blender -b --factory-startup --python pack_for_render_pc.py -- --blend <snapshot> --manager <url>
--checkout shotreview/<job id> --extra <render_shot.py> --extra <config.json>`.

- Traces the snapshot with BAT; project root = the film's folder. Files outside it land under `_outside_project/`
  and BAT rewrites the paths in a temporary copy of the `.blend` (the snapshot on disk is never changed).
- Hashes each file (SHA-256), with a cache keyed by path + size + modified time so textures aren't rehashed.
- Shaman: `checkout/requirements` → upload missing files (streamed, largest last so progress is honest) →
  `checkout/create`. Uses the path Shaman returns (it may add a suffix).
- Prints `[shotreview]` lines Swift reads: `upload <done>/<total> bytes`, `missing <path>`, and at the end
  `checkout <path>` and `blend <path in checkout>`.
- Files BAT can't find are listed as `missing`. Shot Review shows them on the job ("2 files missing on this Mac: …")
  and still renders, the same result a local render would give.
- BAT ships as a pinned wheel in `Tools/vendor/` (copied from the Flamenco 3.9.3 add-on, GPL, licence file beside
  it), loaded by putting the wheel on `sys.path`. No code is downloaded at run time.
- Cancel or pause during upload = terminate the helper. Shaman keeps what finished, so a retry continues.

### 4. The Flamenco job

- One-time install on the PC: `Tools/render-pc/shotreview_render.js` and `shotreview_cleanup.js` into
  `D:\flamenco-3.9.3-windows-amd64\scripts\`, by a one-click `Install Shot Review Jobs.cmd` (creates the folder,
  copies both files, restarts the Manager task only if the folder was new). Delivered with `tailscale file cp`.
  Settings shows whether the PC has it and which version.
- `shotreview-render` builds one task with one `blender-render` command:
  `{blender} {blenderArgs} [--factory-startup] {jobs}/<checkout>/<blend> --python {jobs}/<checkout>/_shotreview/render_shot.py
  -- --config {jobs}/<checkout>/_shotreview/config.json --output-dir <renders root>/shotreview/<job id>-<attempt>
  --frames <list>`, with the step count set to the number of frames.
- `render_shot.py` gains `--output-dir` and `--frames` (override the config), and picks the GPU by platform: Metal on
  the Mac as today, **OptiX with only GPU devices on** elsewhere, falling back to CUDA then CPU, printing which it used.
- The config sent to the PC is the same `RenderExecutionConfig` as local, plus `expectBlender` (the Mac's Blender
  version). On the PC the script stops before rendering, with a clear `[shotreview] error:` line, when the major or
  minor version differs ("Render PC has Blender 5.2, this Mac has 5.3"). The job then fails in Shot Review with that
  reason and Duvan can press **Render on this Mac instead**. A patch-level difference only prints a warning.
- Films with **Render with my add-ons** on are sent without `--factory-startup`, so they use the PC's own add-ons.
  The script prints the PC's enabled add-ons to the log, and the job row carries the notice "Uses your add-ons: the
  render PC needs the same ones." (Claude's call: warn, don't block.)
- Renders root on the PC is a Setting (default `D:/Flamenco/renders`), matching the share (default `/Volumes/Renders`).

### 5. Progress and frames back

- Every 2 s: `GET /jobs/{id}` and `/jobs/{id}/tasks`, and list `<share>/shotreview/<job id>-<attempt>/`.
- A PNG is copied when it is non-empty and its size hasn't changed since the last look (or the task is done). Copy to
  a temporary name in the local frames folder, then rename, so a half-copied file never counts.
- Each copied frame feeds a `Saved: '<local path>'` line to `onOutputLine`, so `BlenderProgressParser`, the counter
  and the ETA work unchanged and count **frames that are really on the Mac**.
- `logtail` lines are also passed along for the current frame and sample display and written to the job log, minus
  the PC's own `Saved:` lines.
- Job `completed` → copy what's left → check every requested frame is there → return. `RenderQueue` then encodes.
- Job `failed` → the job fails in Shot Review with the last log lines as the reason.

### 6. Pause, resume, cancel, quit, lost network

- **Pause / cancel** a PC job: `setstatus cancel-requested` on the Flamenco job; frames already copied stay.
- **Resume**: the executor looks at the local frames folder and submits a new Flamenco job for **only the missing
  frames** (finals; previews always start a new revision as today).
- **Network lost** (lid closed, leaving the office): the job stays `running` with stage "Reconnecting…" and retries
  forever with back-off. It never fails or falls back by itself. Duvan can cancel it, or press **Render on this Mac
  instead** on the row, which cancels the PC job and re-queues the missing frames locally.
- **Quit Shot Review**: PC jobs are left running on the PC (local jobs pause as today). On launch, a job with a
  `remoteJobId` re-attaches: still rendering or waiting → carry on; finished → copy and encode.
- **Cancelled or deleted on the PC by someone else** (or gone when re-attaching): Shot Review never resubmits by
  itself. The job stops as failed with "This render was cancelled on the render PC." Frames already copied stay, and
  **Resume** sends only the missing frames.
- **Sleep**: nothing special; it behaves like lost network.

### 7. Tidy the PC

After all frames are safely on the Mac (and after cancel): `DELETE /jobs/{id}` (removes the job and its checkout),
then a tiny `shotreview-cleanup` job removes `<renders root>/shotreview/<job id>-<attempt>`. Its script only accepts
a folder name shaped like a Shot Review job id, so it can't remove anything else. Uploaded files stay in Shaman's
store for reuse; Shaman clears unused ones after 31 days by itself.

### 8. What Duvan sees

Settings, new section between Render Priority and Storage:

```
Render On
  Preview renders   [ This Mac | Render PC ]
  Final renders     [ This Mac | Render PC ]
  Render PC         ● Ready · worker awake · job script v1                 [Check Again]
  Address           http://render-pc:8080
  Frames share      /Volumes/Renders
  If the render PC can't be reached, the job renders on this Mac and tells you.
```

Status line states: Ready / Not reachable / Worker asleep / Needs one-time setup (with **Show Setup File**) /
Frames share not connected (with **Connect**).

Renders list row for a PC job: a small "Render PC" tag beside the kind, the stage text while sending
("Sending scene 45%"), then the normal bar, frames and ETA. A fallen-back job shows its notice in the caption.

### 9. Claude side

- `shot_preview`, `shot_render`: same inputs. Each job in the result carries `renderedOn` (`this-mac` / `render-pc`)
  and `notice` when it fell back. `shot_job` adds `stage`.
- `shot_status` adds `renderPC: {state, detail}` so a session can tell why something ran locally.
- Skill and README: one short section; the guardrail becomes "never more than one final per machine, and only when
  Duvan asks".

## Risks and how the plan handles them

1. **BAT 1.23 reading Blender 5.3 files.** Flamenco's add-on switches to BAT 2 from Blender 5.1.1. First plan task is
   a spike: pack a 5.3 snapshot that has an outside texture and a linked library, render it on the PC, compare with a
   local render. If BAT 1 fails, use BAT 2 inside the same headless-Blender helper (it packs the open file). The
   helper's output lines stay the same either way, so nothing else changes.
2. **Half-written frames on the share.** Handled by the size-stable rule plus the final recount; the spike measures it.
3. **Windows paths with spaces** (`.../Blowzer Gift Ad/...`). Arguments go as a list, not a shell string; the spike
   uses a path with spaces.
4. **First install needs Duvan at the PC once.** One-click file; Settings says when it's missing; until then
   everything renders on the Mac.
5. **Fast finals may be slower through the PC.** The spike measures a real 16-bit final frame and the copy-back time.
   On today's Wi-Fi an EEVEE final is likely quicker on the Mac; the **Render on** picker in the Render Final sheet is
   the control for that, and its caption says so. If copy-back turns out to be the bottleneck even for Cycles finals,
   encoding on the PC (approach B under "Getting frames back") is the follow-up, not part of this build.

## Left to the builder

- Swift file layout (new `Rendering/FlamencoRenderExecutor.swift`, `FlamencoClient.swift`, lane changes in
  `RenderQueue.swift`), protocol changes for stage/remote id/detach, exact wording of stage and notice texts
  (through `/ux-writing`).
- Whether to compress the `.blend` copy before upload (measure: CPU time vs 4 MB/s).
- Poll intervals and back-off numbers; hash cache location (app support folder).
- Mount call (NetFS) details and how the PC status is cached for Settings.
- Test set-up: fake Flamenco server for Swift tests; Python tests for the new `render_shot.py` arguments.

## How we'll know it works

- Unit tests: lanes (a PC final and a Mac preview run together; order inside a lane), fallback, re-attach, resume
  with only missing frames, old `jobs.json` still loads, settings patch.
- Live, with a scratch data folder so Duvan's running Shot Review isn't touched: TestFilm preview and final on
  `render-pc`; pause and resume; pull the network mid-render; PC job untouched by quitting; `D:` tidy afterwards.
- Then, with Duvan's OK: one real Gift Ad shot as a final on the PC, compared with the same frame rendered locally.
- Finish checklist as usual (simplify, code review, verification, swiftui-pro, macos-app-design, security review).
