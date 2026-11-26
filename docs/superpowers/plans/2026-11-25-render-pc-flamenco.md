# Render on the render PC (Flamenco) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Shot Review render can run on the office PC `render-pc` through Flamenco, in its own lane beside local renders, and look exactly like a local render.

**Architecture:** `RenderQueue` gets two lanes (This Mac / Render PC), one running job each. A new `FlamencoRenderExecutor` packs the snapshot with a Python helper (BAT + Shaman upload), submits a `shotreview-render` Flamenco job that runs the same `render_shot.py`, copies finished frames from the SMB share into the normal local frames folder, and lets the existing queue code encode and deliver. Everything Flamenco-specific sits behind two small protocols so tests need no network.

**Tech Stack:** Swift 6.2 (strict concurrency, macOS 26, SwiftPM, Swift Testing as used in `App/Tests`), Python 3 inside Blender 5.3 (stdlib + vendored Blender Asset Tracer wheel), Flamenco 3.9.3 REST API, JavaScript job-compiler scripts, PowerShell for the PC installer.

**Spec:** `docs/superpowers/specs/2026-11-25-render-pc-flamenco-design.md` (read it first). Verified Flamenco facts: Appendix A below.

## Global Constraints

- No new Swift package dependencies. Python code uses only the stdlib, `bpy` and the vendored BAT wheel.
- Shot Review talks only to the address in Settings (default `http://render-pc:8080`). Nothing is downloaded and run at run time.
- Never touch Duvan's running Shot Review, his Blender, or his data: every app or hub run in a task uses `SHOTREVIEW_DATA_DIR=<scratch folder>`. Never open, revert or quit his Blender.
- Never commit `TestFilm/TestFilm.blend`. Never commit the files an earlier chat left in `Tools/render-pc/` (`Render PC Guide.*`, `Setup Renders Share.cmd`, `setup-*.ps1`, `flamenco_submit_example.py`) or `docs/HANDOFF-render-pc-flamenco.md` / `docs/remote-render-flamenco.md`: they belong to that chat, and the Guide holds a private invite link. Add files by explicit path, never `git add -A`.
- The PC is shared. Only ever cancel, delete or clean jobs and folders this work created (metadata `submitter: shot-review`, folders under `<renders root>/shotreview/`). One test job on the PC at a time. No final render of a real film without asking Duvan.
- Defaults, verbatim from the spec: address `http://render-pc:8080`, share `/Volumes/Renders`, share URL `smb://render-pc/Renders`, renders root `D:/Flamenco/renders`, previews on This Mac, finals on Render PC, Flamenco priority `80`, poll every 2 s, usability check limit 5 s.
- UI work loads `app-brand` first, then `swiftui-pro`; user-facing text goes through `icons8:ux-writing`. Corners and buttons follow the brand (capsules, continuous corners). No animation is added.
- Full gates: `swift test --package-path App --disable-sandbox` and `python3 Tools/test_e2e.py`. Run the Swift suite twice before calling a task done (it has been flaky under load).

## Review Focus

1. **Paths with spaces or accents** (`/Volumes/WORK DRIVE/Blowzer/03 3D/Blowzer Gift Ad/…`, `Diseño/`): pack, checkout path and Windows arguments must keep them intact. Test: Task 1 step 2 (`test_pack_plan_keeps_spaces_and_unicode`), Task 3 live dry-run with a spaced path.
2. **A texture or library that is missing on the Mac:** reported as `missing`, render still runs. Test: Task 1 (`test_missing_dependency_is_reported_not_fatal`), Task 7 (`remoteJobCarriesMissingFilesNotice`).
3. **The share stops answering** (network lost while mounted; SMB listings can hang): the queue must stay responsive and the job shows "Reconnecting…". Test: Task 7 (`hungShareListingDoesNotBlockQueueAndShowsReconnecting`).
4. **Network lost while sending the scene:** job fails with "Lost the render PC while sending the scene. Resume to continue."; resume re-runs the helper, which skips stored files. Test: Task 7 (`uploadFailureIsResumable`).
5. **PC job says completed but frames are missing** (disk full, wrong folder): job fails naming how many frames are missing; nothing is encoded. Test: Task 7 (`completedRemoteJobWithMissingFramesFails`).

---

## File Structure

| File | Responsibility |
|---|---|
| `Tools/pack_for_render_pc.py` (new) | Trace snapshot dependencies with BAT, hash, upload to Shaman, create checkout, print `[shotreview]` lines |
| `Tools/vendor/blender_asset_tracer-*.whl` + `Tools/vendor/README.md` (new) | Pinned BAT wheel and its licence/source note |
| `Tools/render_shot.py` (modify) | `--output-dir`, `--frames`, GPU by platform, Blender version guard, add-on listing |
| `Tools/test_render_pc.py` (new) | Python unit tests for the two scripts' pure functions |
| `Tools/render-pc/shotreview_render.js`, `shotreview_cleanup.js` (new) | Flamenco job types |
| `Tools/render-pc/Install Shot Review Jobs.cmd`, `install-shotreview-jobs.ps1` (new) | One-click installer for the PC |
| `App/Sources/ShotReviewCore/Models/JobModels.swift`, `SettingsModels.swift` (modify) | `RenderTarget`, new `RenderJob` and `AppSettings` fields |
| `App/Sources/ShotReviewCore/Rendering/FlamencoClient.swift` (new) | `FlamencoAPI` protocol, DTOs, `FlamencoClient` (URLSession) |
| `App/Sources/ShotReviewCore/Rendering/RenderPCStatus.swift` (new) | `RenderPCChecker`: usable / busy / why not; share mounting |
| `App/Sources/ShotReviewCore/Rendering/RenderPCPacker.swift` (new) | `RenderPCPacking` protocol + `BlenderPackRunner` (runs the helper) |
| `App/Sources/ShotReviewCore/Rendering/FlamencoRenderExecutor.swift` (new) | The remote `RenderExecutor` |
| `App/Sources/ShotReviewCore/Rendering/RenderQueue.swift` (modify) | Lanes, fallback, move-to-Mac, detach |
| `App/Sources/ShotReviewCore/Hub/HubService.swift`, `HubClient.swift`, `MCP/*` (modify) | Target on enqueue, settings patch, status, MCP text |
| `App/Sources/ShotReview/Views/SettingsView.swift`, `RendersView.swift`, `RenderFinalSheetView.swift`, `App/AppViewModel.swift` (modify) | UI |
| `App/Tests/ShotReviewCoreTests/RenderPC*Tests.swift` (new) | Swift tests, one file per task |

---

### Task 1: Pack helper and the BAT spike

Proves the riskiest assumption first: BAT reads Blender 5.3 files and a packed scene renders correctly on the PC.

**Files:**
- Create: `Tools/pack_for_render_pc.py`, `Tools/vendor/` (wheel + `README.md`), `Tools/test_render_pc.py`

**Interfaces:**
- Produces (command line, used by Task 6's `BlenderPackRunner`):
  ```
  <Blender> -b --factory-startup --python Tools/pack_for_render_pc.py -- \
    --blend <abs .blend> --project <abs film folder> --manager <url> \
    --checkout shotreview/<job uuid> --bat-wheel <abs .whl> --hash-cache <abs .json> \
    [--extra <abs local file>=<path in checkout>]... [--dry-run]
  ```
  stdout lines (one per line, flushed): `[shotreview] trace <files> <bytes>`, `[shotreview] missing <abs path>`, `[shotreview] upload <done bytes>/<total bytes>`, `[shotreview] checkout <checkout path from Shaman>`, `[shotreview] blend <posix path inside checkout>`, `[shotreview] error: <text>` (then exit code 1). `--dry-run` stops after `trace`/`missing` and prints one `[shotreview] file <path in checkout>` per file.
- Pure functions (importable without `bpy`, tested in `Tools/test_render_pc.py`): `parse_extra(arg: str) -> tuple[Path, str]`, `pack_path_for(source: Path, project: Path) -> str` (inside project → relative posix path; outside → `_outside_project/<path without anchor>`), `file_sha256(path) -> tuple[str, int]` with `HashCache(path)` keyed by `(abs path, size, mtime_ns)`, `files_needing_upload(requirements_response: dict) -> list[dict]` (`unknown` first, `uploading` last), `largest_last(specs) -> list`.

- [ ] **Step 1: Vendor BAT.** Fetch `http://render-pc:8080/flamenco-addon.zip`, extract `flamenco/wheels/blender_asset_tracer-1.23-py3-none-any.whl` and `…-2.1.0-…whl` into `Tools/vendor/`. Write `Tools/vendor/README.md`: source (Flamenco 3.9.3 add-on), licence (GPL-2.0-or-later), SHA-256 of each wheel, "do not edit".
- [ ] **Step 2: Write failing unit tests** in `Tools/test_render_pc.py` (`unittest`, run with `python3 -I Tools/test_render_pc.py`): `test_pack_path_inside_project`, `test_pack_path_outside_project_goes_under_outside`, `test_pack_plan_keeps_spaces_and_unicode` (`/Volumes/WORK DRIVE/Diseño/tex a.png` round-trips), `test_hash_cache_hit_skips_rehash` (second call doesn't open the file), `test_hash_cache_miss_on_mtime_change`, `test_uploading_files_go_last`, `test_largest_last`, `test_parse_extra_rejects_missing_equals`.
- [ ] **Step 3: Run them, expect import failure.**
- [ ] **Step 4: Implement the pure functions**, run tests, expect pass.
- [ ] **Step 5: Spike the tracer.** Build a scratch project in the session scratchpad with headless Blender 5.3: `Spike Project/scene/main.blend` using (a) an external PNG texture by relative path in `Spike Project/tex dir/`, (b) a PNG by absolute path outside the project, (c) a linked object from `Spike Project/lib/asset.blend`, then save a copy to `Spike Project/.shotreview/main/snapshots/1.blend` with `relative_remap=True` (how the bridge makes snapshots). Trace that snapshot with BAT 1.23 loaded from the wheel (`sys.path.insert(0, wheel)`): `blender_asset_tracer.pack.Packer(snapshot, project, target, noop=…)` or its `trace.deps()`; print what it finds. **Decision rule:** all three dependencies found and the rewritten `.blend` opens in Blender 5.3 with no missing files → use BAT 1.23, delete the 2.1.0 wheel. Otherwise use BAT 2.1.0 inside the same helper (open the snapshot with `bpy.ops.wm.open_mainfile`, `pack.BATPacker` with a directory target in a temp folder). Record the outcome in `Tools/vendor/README.md`. Keep the CLI and output lines identical either way.
- [ ] **Step 6: Implement `main()`**: trace → rewritten copies in a temp dir → hash with cache → `POST /api/v3/shaman/checkout/requirements` → upload each needed file as a streamed body (`http.client`, `Content-Length`, header `X-Shaman-Original-Filename`), accept any 2xx and 208, retry `425` files at the end (max 50 rounds, 2 s apart) → `POST /api/v3/shaman/checkout/create` → print `checkout`/`blend`. Print `upload` at most 4 times a second. A missing file prints `missing` and is left out. Connection errors print `[shotreview] error: Can't reach the render PC (<reason>)`.
- [ ] **Step 7: Add `test_missing_dependency_is_reported_not_fatal`** (unit level: the function that builds the upload list from a trace result with one non-existent path returns it under `missing`, not in `files`). Run all tests.
- [ ] **Step 8: Live check.** Run the helper against `render-pc` with the spike snapshot and checkout `shotreview/spike-<random>`. Then submit a 2-frame `simple-blender-render` job (pattern in Appendix A) with `metadata.submitter = "shot-review"`, output `D:/Flamenco/renders/shotreview/spike-<random>/######`. Expected: job `completed`; both frames on `/Volumes/Renders/shotreview/spike-…/` show all three textures/objects (compare against the same frames rendered locally; view the images). Time a second run of the helper: expect no uploads. Delete the test job (`DELETE /api/v3/jobs/{id}`).
- [ ] **Step 9: Commit** `Tools/pack_for_render_pc.py Tools/vendor Tools/test_render_pc.py`.

### Task 2: `render_shot.py` on any machine

**Files:** Modify `Tools/render_shot.py`; Test `Tools/test_render_pc.py`

**Interfaces:**
- Produces: CLI `--config <json> [--output-dir <dir>] [--frames "<list>"]`; config key `expectBlender` (`"5.3.0"`, optional).
- Pure functions: `parse_frames(text: str) -> list[tuple[int, int]]` (`"3,5-10,11"` → `[(3,3),(5,11)]`, merged, sorted; raises `ValueError` on junk), `pick_gpu_backends(platform: str) -> list[str]` (`"darwin"` → `["METAL"]`; else `["OPTIX","CUDA"]`), `blender_version_problem(expected: str | None, actual: tuple[int,int,int]) -> tuple[str | None, str | None]` returning `(error, warning)`: major/minor differ → error `"Render PC has Blender 5.2, this Mac has 5.3."`; patch differs → warning; `None` expected → `(None, None)`.

- [ ] **Step 1: Failing tests** (stub `sys.modules["bpy"]` with a dummy before importing `render_shot`): `test_parse_frames_merges_and_sorts`, `test_parse_frames_rejects_junk`, `test_gpu_backends_by_platform`, `test_version_error_on_minor_mismatch` (exact message above), `test_version_warning_on_patch_mismatch`, `test_no_expectation_no_check`.
- [ ] **Step 2: Run, expect fail. Step 3: Implement.**
  - Rename `configure_cycles_metal` → `configure_cycles_gpu(scene)`: try each backend from `pick_gpu_backends(sys.platform)`; enable **only** devices whose `type` equals the backend (CPU off); print `[shotreview] Cycles device: OPTIX (<device names>)`; none → CPU with `[shotreview] warning: no GPU found, rendering on CPU`.
  - `main()`: version check first (error → print `[shotreview] error: <text>` and `sys.exit(3)`); `--output-dir` replaces `config["outputDir"]`; `--frames` renders each merged range in turn (set `frame_start`/`frame_end`, `render(animation=True)`), without it behaviour is unchanged; print `[shotreview] add-ons: <sorted enabled module names>` once.
- [ ] **Step 4: Run tests; run `python3 Tools/test_e2e.py`** (local renders unchanged). Expected: all green.
- [ ] **Step 5: Commit.**

### Task 3: Flamenco job types and the PC installer

**Files:** Create `Tools/render-pc/shotreview_render.js`, `shotreview_cleanup.js`, `install-shotreview-jobs.ps1`, `Install Shot Review Jobs.cmd`

**Interfaces:**
- Produces job type `shotreview-render`. Declared settings (all strings unless noted): `blendfile`, `script`, `config`, `output_dir`, `frames`, `factory_startup` (bool), `script_version` (int32, `default: 1`, `visible: "hidden"`). One task named `render` (type `blender`) with one `blender-render` command: `exe: "{blender}"`, `exeArgs: "{blenderArgs}"`, `argsBefore: ["--factory-startup"]` only when `factory_startup`, `blendfile`, `args: ["--python", script, "--", "--config", config, "--output-dir", output_dir, "--frames", frames]`, total step count `frameCount(frames)`. Throws when a required setting is empty.
- Produces job type `shotreview-cleanup`. Settings `renders_root`, `folder`. `compileJob` throws unless `folder` matches `/^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}-[0-9]+$/` or `/^spike-[a-z0-9]+$/`, and unless `process.platform == "windows"`. One task `cleanup` (type `misc`) with command `exec`: `exe: "cmd.exe"`, `args: ["/c", "rmdir", "/s", "/q", <renders_root + "\\shotreview\\" + folder, forward slashes turned into backslashes>]`.
- Installer: copies both `.js` from its own folder into `D:\flamenco-3.9.3-windows-amd64\scripts\` (creating it), and restarts the scheduled task `Flamenco Manager` **only if it had to create the folder**; refuses to restart while any job is `active` (asks Duvan to run it again later); prints what it did; safe to run twice. The `.cmd` just launches the `.ps1` elevated (same pattern as `Setup Renders Share.cmd`).

- [ ] **Step 1: Write both scripts and the installer.**
- [ ] **Step 2: Send to the PC**: `tailscale file cp` the four files to `render-pc:`. Ask Duvan (one sentence) to double-click `Install Shot Review Jobs.cmd` in the PC's Downloads. Do not continue this task until `GET /api/v3/jobs/types` lists `shotreview-render` and `shotreview-cleanup`; other tasks (4–9) do not depend on it.
- [ ] **Step 3: Dry-run** `POST /api/v3/jobs/check` for both types: valid settings → 204; cleanup with `folder: "../x"` → 400.
- [ ] **Step 4: Live run** with the Task 1 spike checkout plus `render_shot.py` and a `config.json` as extras, `--frames "1,3-4"`, a film-folder name containing a space: expect frames `0001.png`, `0003.png`, `0004.png` on the share and the log line `Cycles device: OPTIX` when the spike scene uses Cycles. Then run `shotreview-cleanup` for that folder and confirm it's gone from the share; delete both test jobs.
- [ ] **Step 5: Commit** the four new files (explicit paths).

### Task 4: Models and settings

**Files:** Modify `Models/JobModels.swift`, `Models/SettingsModels.swift`, `Hub/HubService.swift` (`PatchSettingsRequest` + its apply at ~line 2760); Test `App/Tests/ShotReviewCoreTests/RenderPCModelsTests.swift`

**Interfaces — Produces:**
```swift
public enum RenderTarget: String, Codable, CaseIterable, Sendable {
    case thisMac = "this-mac", renderPC = "render-pc"
    public var displayName: String   // "This Mac" / "Render PC"
}
// RenderJob adds (all default so existing call sites compile):
public var target: RenderTarget      // JSON key "renderedOn"; missing key decodes as .thisMac
public var remoteJobId: String?
public var remoteAttempt: Int        // JSON default 0
public var stage: String?
public var notice: String?
public struct RenderPCSettings: Codable, Equatable, Hashable, Sendable {
    public var address = "http://render-pc:8080"
    public var sharePath = "/Volumes/Renders"
    public var shareURL = "smb://render-pc/Renders"
    public var rendersRoot = "D:/Flamenco/renders"
}
// AppSettings adds: previewTarget (.thisMac), finalTarget (.renderPC), renderPC (RenderPCSettings()); old JSON decodes with these defaults.
// PatchSettingsRequest adds optional: previewTarget, finalTarget, renderPCAddress, renderPCSharePath, renderPCRendersRoot.
```
`renderPCAddress` is accepted only if it parses as an `http`/`https` URL with a host; otherwise the patch throws `HubServiceError.invalidSettings("Enter the render PC's address like http://render-pc:8080.")` (add the case if missing).

- [ ] **Step 1: Failing tests:** `oldJobsJSONDecodesAsThisMac` (a job JSON without the new keys), `jobEncodesRenderedOnKey` (`"renderedOn":"render-pc"`), `oldSettingsJSONGetsDefaults` (the current `settings.json` text → previews `.thisMac`, finals `.renderPC`, address default), `patchRejectsBadAddress` (`"render-pc"` and `"ftp://x"` rejected, `"http://100.100.80.59:8080"` accepted), `patchUpdatesTargets`.
- [ ] **Step 2–4: Fail, implement, pass** (`swift test --package-path App --disable-sandbox --filter RenderPCModels`).
- [ ] **Step 5: Commit.**

### Task 5: `FlamencoClient`

**Files:** Create `Rendering/FlamencoClient.swift`; Test `RenderPCClientTests.swift`

**Interfaces — Produces:**
```swift
public enum FlamencoError: Error, LocalizedError, Sendable, Equatable {
    case unreachable(String)      // connection/timeout; message is user-facing
    case notFound                 // 404
    case server(status: Int, message: String)
}
public struct FlamencoWorker: Codable, Sendable, Equatable { public let id, name, status: String }
public struct FlamencoJobType: Sendable, Equatable { public let name: String; public let scriptVersion: Int? }   // from the `script_version` setting's default
public struct FlamencoJob: Codable, Sendable, Equatable { public let id, name, status, type: String; public let metadata: [String: String]? }
public struct FlamencoTask: Codable, Sendable, Equatable { public let id, name, status: String; public let steps_completed, steps_total: Int? }
public struct FlamencoSubmission: Encodable, Sendable {  // name, type, priority, submitter_platform = "darwin", settings: [String: FlamencoSettingValue], metadata: [String: String], storage.shaman_checkout_id
}
public protocol FlamencoAPI: Sendable {
    func version() async throws -> String
    func workers() async throws -> [FlamencoWorker]
    func jobTypes() async throws -> [FlamencoJobType]
    func shamanEnabled() async throws -> Bool
    func jobs() async throws -> [FlamencoJob]
    func submit(_ job: FlamencoSubmission) async throws -> FlamencoJob
    func job(id: String) async throws -> FlamencoJob
    func tasks(jobId: String) async throws -> [FlamencoTask]
    func logTail(taskId: String) async throws -> String      // "" on 204
    func setStatus(jobId: String, status: String, reason: String) async throws
    func deleteJob(id: String) async throws                  // 404 counts as success
}
public struct FlamencoClient: FlamencoAPI { public init(baseURL: URL, session: URLSession = FlamencoClient.makeSession(), timeout: TimeInterval = 5) }
```
`makeSession()` is ephemeral, no cookies, no proxy credentials, `waitsForConnectivity = false`. Requests never follow a redirect to another host.

- [ ] **Step 1: Failing tests** with a `URLProtocol` stub: paths and methods for every call (Appendix A), `submit` body shape (snapshot the JSON keys: `name,type,priority,submitter_platform,settings,metadata,storage`), `logTail` 204 → `""`, 404 → `.notFound`, `deleteJob` 404 → no throw, connection refused → `.unreachable`, a redirect to another host is not followed, `jobTypes` reads `script_version` default `1`.
- [ ] **Step 2–4: Fail, implement, pass. Step 5: Commit.**

### Task 6: Lanes in `RenderQueue`

**Files:** Modify `Rendering/RenderQueue.swift`; Test `RenderPCLanesTests.swift`

**Interfaces:**
- Consumes: Task 4 models.
- Produces:
```swift
public enum RenderAvailability: Sendable, Equatable { case available; case unavailable(notice: String) }
public protocol RenderExecutor: Sendable {
    func execute(request:onStarted:onOutputLine:) async throws          // unchanged
    func availability(kind: RenderJobKind, settings: AppSettings) async -> RenderAvailability   // default: .available
}
public protocol RenderRunningProcess: Sendable { func terminate(); func detach() }   // detach default = terminate()
// RenderExecutionRequest adds (defaulted): settings: AppSettings, onStage: (@Sendable (String?) -> Void)?,
//   onRemoteJob: (@Sendable (_ id: String?, _ attempt: Int) -> Void)?, onNotice: (@Sendable (String) -> Void)?
// RenderQueue.init adds: remoteExecutor: (any RenderExecutor)? = nil
public func moveToThisMac(id: UUID) throws -> RenderJob
public var hasRemoteExecutor: Bool { get }
// RenderQueueError adds: .remoteCancelled ("This render was cancelled on the render PC."),
//   .remoteFramesMissing(Int) ("The render PC finished, but <n> frames didn't arrive."),
//   .uploadInterrupted ("Lost the render PC while sending the scene. Resume to continue.")
```
- Behaviour pinned:
  - `enqueue`: a job whose `target == .renderPC` while `remoteExecutor == nil` is stored as `.thisMac`, no notice.
  - One running job per lane; in each lane previews before finals. `runningJobId`, `runningProcess`, `stopIntent`, `activeParser`, `lastProgressBroadcastAt` become per-lane state.
  - Before running a `.renderPC` job: `availability(kind:settings:)`; `.unavailable(notice)` → `target = .thisMac`, `notice = notice`, status stays `.queued`, Mac lane is kicked. Never for a job that already has a `remoteJobId`.
  - `waitingOnFinalDescription` only when the waiting preview and the running final share a lane.
  - `moveToThisMac`: allowed for a `.renderPC` job that is queued, running, paused or failed; if running, stop it with cancel intent first; result is `.queued`, `.thisMac`, `remoteJobId = nil`, `stage = nil`, `notice = "Moved to this Mac."`; completed frames on disk are kept (final resume skips them).
  - `stop()` (app quit): Mac lane as today; PC lane calls `detach()` and leaves the job `.running` in `jobs.json`. `loadPersistedJobs` resets `.running` → `.queued` as today and **keeps** `remoteJobId`.
  - `onStage` / `onRemoteJob` / `onNotice` update the job and broadcast; `onRemoteJob` also persists `jobs.json`.
  - The remote lane's request has `priority` ignored and `blenderPath` still set (the packer needs it).

- [ ] **Step 1: Failing tests** (fake executors that block until released): `pcFinalAndMacPreviewRunTogether`, `twoMacJobsStillRunOneAtATime`, `previewsGoFirstInEachLane`, `unavailablePCFallsBackWithNotice`, `jobWithRemoteIdNeverFallsBack`, `noRemoteExecutorMeansSingleLane`, `waitingBannerOnlyWithinALane`, `moveToThisMacCancelsRemoteAndRequeues`, `quitDetachesPCJobAndKeepsRemoteId`, `stageAndRemoteIdReachTheJob`, `pauseAndCancelWorkPerLane`.
- [ ] **Step 2–4: Fail, implement, pass**, then the full suite twice (existing M2/M6/M7 queue tests must stay green untouched).
- [ ] **Step 5: Commit.**

### Task 7: `FlamencoRenderExecutor`, checker and packer runner

**Files:** Create `Rendering/RenderPCStatus.swift`, `Rendering/RenderPCPacker.swift`, `Rendering/FlamencoRenderExecutor.swift`; Test `RenderPCExecutorTests.swift`, `RenderPCStatusTests.swift`

**Interfaces:**
- Consumes: `FlamencoAPI` (Task 5), lanes API (Task 6), helper CLI (Task 1), job settings (Task 3).
- Produces:
```swift
public enum RenderPCState: String, Codable, Sendable { case ready, busy, unreachable, workerAsleep, needsSetup, shamanOff, shareNotConnected }
public struct RenderPCStatus: Codable, Equatable, Sendable { public let state: RenderPCState; public let detail: String }  // detail is user-facing
public protocol ShareMounting: Sendable { func ensureMounted(sharePath: String, shareURL: String) async -> Bool }   // real one: NetFS, no UI, keychain login only
public struct RenderPCChecker: Sendable {
    public init(makeClient: @escaping @Sendable (URL) -> any FlamencoAPI, mounter: any ShareMounting)
    public func status(settings: RenderPCSettings) async -> RenderPCStatus     // whole check ≤ 5 s
}
public struct PackRequest: Sendable { blendPath, projectFolder, managerURL, checkoutName, extras: [(local: URL, inCheckout: String)], blenderPath }
public struct PackResult: Sendable, Equatable { checkoutPath: String; blendInCheckout: String; missingFiles: [String] }
public protocol RenderPCPacking: Sendable {
    func pack(_ request: PackRequest, onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
              onProgress: @escaping @Sendable (_ done: Int64, _ total: Int64) -> Void) async throws -> PackResult
}
public struct BlenderPackRunner: RenderPCPacking   // runs Tools/pack_for_render_pc.py, parses its lines; wheel + script via AppPaths.scriptURL
public struct FlamencoRenderExecutor: RenderExecutor {
    public static let jobScriptVersion = 1
    public init(makeClient:…, packer: any RenderPCPacking, checker: RenderPCChecker, pollInterval: Duration = .seconds(2), listTimeout: Duration = .seconds(5))
}
```
- Behaviour pinned:
  - `status`: order of checks and results — connection error → `.unreachable` "Render PC not reachable."; no worker `awake` → `.workerAsleep` "The render PC's worker isn't running."; type `shotreview-render` missing or `scriptVersion != jobScriptVersion` → `.needsSetup` "The render PC needs its one-time setup."; Shaman off → `.shamanOff`; mount fails → `.shareNotConnected` "The Renders share isn't connected."; any job with status `active`/`queued` whose `metadata["submitter"] != "shot-review"` → `.busy` "Render PC is busy with another render."; else `.ready`.
  - `availability`: `.ready` → available; `.busy` → previews unavailable with notice "Render PC is busy with another render. Rendering on this Mac.", finals available; every other state → unavailable with `"<detail> Rendering on this Mac."`.
  - `execute`, fresh job: stage "Sending scene 0%…100%" from pack progress → submit (`name: "Shot Review · <film> · <shot> · <kind> r<rev>"`, `type: "shotreview-render"`, `priority: 80`, metadata `submitter: shot-review, film, shot, kind, revision, shotreview_job`) → `onRemoteJob(id, attempt)` → poll loop.
  - Frames to request: finals → every shot frame without a non-empty local PNG; previews → all. Nothing missing → return at once without contacting the PC.
  - Output folder: PC `<rendersRoot>/shotreview/<job uuid>-<attempt>`, Mac `<sharePath>/shotreview/<job uuid>-<attempt>`; `attempt` increases with every submission of the same Shot Review job.
  - Poll loop every `pollInterval`: job status + tasks + share listing, all off the queue actor; a listing or request that exceeds `listTimeout` or throws `.unreachable` → stage "Reconnecting…", back-off 2 s → 30 s, never throws. Task `queued` while others run → stage "Waiting in line on the render PC"; task `active` → stage `nil`.
  - Copy rule: PNG with size > 0 and the same size as at the previous look, or any non-empty PNG once the task is `completed`; copy to `<name>.part` in the local frames folder then rename; emit `Saved: '<local path>'` through `onOutputLine`. Log-tail lines are forwarded except those starting with `Saved:` (after stripping the `pid=N > ` prefix) and deduplicated across polls.
  - Ends: job `completed` → final copy pass → all requested frames present, else throw `.remoteFramesMissing(n)` → tidy → return. Job `failed` → throw `RenderQueueError.blenderExited(code: 1, detail: <last 6 log lines>)`; a log line `[shotreview] error: …` becomes the detail by itself. Job `canceled`/`cancel-requested` or 404 when this executor didn't ask for it → throw `.remoteCancelled`.
  - `terminate()` on its handle: during pack → terminate helper; after submit → `setStatus(cancel-requested, reason: "Stopped in Shot Review")`, one last copy pass, tidy. `detach()`: stop polling, touch nothing on the PC.
  - Re-attach: `request.job.remoteJobId != nil` → skip pack and submit, go straight to the poll loop with the stored attempt; 404 → `.remoteCancelled`.
  - Pack helper fails with a line `[shotreview] error: Can't reach…` → throw `.uploadInterrupted`. `missingFiles` non-empty → `onNotice("<n> files are missing on this Mac: <first two names>…")`.
  - Film with `renderWithUserAddons` → `factory_startup: false` and `onNotice("Uses your add-ons: the render PC needs the same ones.")`.
  - Tidy: `deleteJob(remoteJobId)`, then submit `shotreview-cleanup` (`priority: 80`, same metadata) for the attempt folder; tidy errors are logged, never thrown. The cleanup job itself is deleted on the next tidy or status check once `completed`.
  - Extras sent with every job: `render_shot.py` → `_shotreview/render_shot.py`; a temp `config.json` (the `RenderExecutionConfig` plus `expectBlender` from `ProcessRunner`'s Blender version probe, see `SetupChecks`) → `_shotreview/config.json`.

- [ ] **Step 1: Failing tests** with `FakeFlamenco` (scripted statuses), `FakePacker`, a temp folder as the share: `freshFinalPacksSubmitsCopiesAndTidies`, `progressCountsFramesThatReachedTheMac`, `halfWrittenFrameIsNotCopiedUntilStable`, `resumeRequestsOnlyMissingFrames` (frames arg `"3,5-6"` style), `nothingMissingSkipsThePC`, `reattachSkipsPackAndSubmit`, `remoteCancelElsewhereThrowsRemoteCancelled`, `completedRemoteJobWithMissingFramesFails`, `uploadFailureIsResumable`, `hungShareListingDoesNotBlockQueueAndShowsReconnecting`, `terminateCancelsRemoteJob`, `detachLeavesRemoteJobAlone`, `remoteJobCarriesMissingFilesNotice`, `scriptErrorLineBecomesTheFailureReason`, `tidyNeverTouchesForeignJobs`; and for the checker one test per state in the order above plus `busyBlocksPreviewsNotFinals`.
- [ ] **Step 2–4: Fail, implement, pass**, full suite twice.
- [ ] **Step 5: Commit.**

### Task 8: Hub, MCP and status wiring

**Files:** Modify `Hub/HubService.swift`, `Hub/HubClient.swift`, `MCP/HubTransport.swift`, `MCP/MCPToolDispatcher.swift`, `MCP/MCPTypes.swift` (tool descriptions), `App/Sources/ShotReview/App/ShotReviewApp.swift` (where `HubService` is built); Test `RenderPCHubTests.swift`, extend `Tools/test_mcp.py`

**Interfaces:**
- Consumes: Tasks 4–7.
- Produces: `HubService.init(… remoteExecutor: (any RenderExecutor)? = nil, renderPCChecker: RenderPCChecker? = nil …)`; `queueFinals(filmId:shotIdentifiers:all:renderOn: RenderTarget? = nil)`; `moveJobToThisMac(id:)`; `renderPCStatus(refresh: Bool) async -> RenderPCStatus?` (cached 30 s); `HubStatusResponse.renderPC: RenderPCStatus?`; HTTP routes mirroring the existing job routes for `move-to-this-mac` and `render-pc/status`; `HubClient` methods for both.
- Behaviour pinned: `enqueueBatch` sets each job's `target` from `renderOn ?? (kind == .preview ? settings.previewTarget : settings.finalTarget)`. The app builds the real `FlamencoRenderExecutor`; the `shotreview-mcp` in-process hub (no app running) passes none. MCP: no input changes; `shot_preview`/`shot_render`/`shot_job` results already carry `renderedOn`, `stage`, `notice` through `RenderJob`; `shot_status` includes `renderPC`; tool descriptions gain one sentence each ("Jobs may run on the render PC; `renderedOn` says where.").

- [ ] **Step 1: Failing tests:** `finalsGetRenderPCTargetFromSettings`, `renderOnOverridesSetting`, `previewsStayOnThisMacByDefault`, `statusIncludesRenderPC`, `moveJobRouteRequeuesOnThisMac`, `videoFilmsStillRefuseRenders`; in `test_mcp.py`: `shot_status` has a `renderPC` key, a queued job has `renderedOn`.
- [ ] **Step 2–4: Fail, implement, pass**, full Swift suite twice, `python3 Tools/test_mcp.py`.
- [ ] **Step 5: Commit.**

### Task 9: What Duvan sees

**Files:** Modify `Views/SettingsView.swift`, `Views/RendersView.swift`, `Views/RenderFinalSheetView.swift`, `App/AppViewModel.swift`, `App/ShotReviewApp.swift`; Test `RenderPCViewModelTests.swift` (if the view model is testable in the existing suite, else cover in Task 10's live check)

**Interfaces:** Consumes Task 8's hub methods. Produces `AppViewModel.renderPCStatus: RenderPCStatus?`, `refreshRenderPCStatus()`, `moveJobToThisMac(_:)`, and the Render Final sheet's `onConfirm` gains `renderOn: RenderTarget`.

- [ ] **Step 1: Load `app-brand`, then `swiftui-pro`.** Read the existing Settings sections and Renders cards and reuse their components and tokens; add no new colours or radii.
- [ ] **Step 2: Settings section "Render On"** between Render Priority and Storage, exactly the layout in spec §8: two segmented pickers (This Mac / Render PC), a status row (coloured dot + `status.detail` + **Check Again**), Address and Frames share fields (commit on Return / focus loss; a rejected address shows the hub's message inline and keeps the old value), footer "If the render PC can't be reached, the job renders on this Mac and tells you." `needsSetup` adds **Show Setup File** (reveals `Install Shot Review Jobs.cmd` in Finder); `shareNotConnected` adds **Connect** (opens `shareURL`). Status refreshes when Settings opens and on Check Again, never on a timer.
- [ ] **Step 3: Renders list.** A "Render PC" capsule tag beside `RenderKindPill` for `.renderPC` jobs; `job.stage` replaces the ETA text while set; `job.notice` as the caption line; **Render on this Mac instead** button on active/queued/failed PC jobs (confirmation not needed: nothing is lost). VoiceOver labels include the machine.
- [ ] **Step 4: Render Final sheet.** "Render on" picker pre-set from `settings.finalTarget`, caption "Fast EEVEE finals are usually quicker on this Mac. Cycles finals are quicker on the render PC." Disabled with the status detail when the PC isn't ready.
- [ ] **Step 5: Run `icons8:ux-writing` over every new string; run `icons8:ui-polish` on the three screens.** Build, launch with a scratch `SHOTREVIEW_DATA_DIR`, screenshot Settings and Renders in light and dark, compare corners and spacing with the neighbouring sections.
- [ ] **Step 6: Full suite twice. Commit.**

### Task 10: Bundle, docs, and the live run

**Files:** Modify `Tools/build_app.sh` (copy `pack_for_render_pc.py`, the BAT wheel, and `Tools/render-pc/Install Shot Review Jobs.cmd` + `.ps1` + both `.js` into `Resources/Scripts/`), `AppPaths.scriptURL` lookups if a subfolder is needed, `README.md`, `SPEC.md` (§9 rendering, §2 "Render on the second Mac" note), `Skill/` copy of the shot-review skill, `Tools/test_e2e.py`

- [ ] **Step 1: Bundle** and extend `test_e2e.py` to assert the built app contains the new scripts and wheel.
- [ ] **Step 2: Docs and skill** (one short section each; guardrail text: "never more than one final per machine, and only when Duvan asks"; mention `renderedOn`, `stage`, `notice`, `renderPC`).
- [ ] **Step 3: Live run, scratch data dir, TestFilm** (a copy of the TestFilm folder in the scratchpad so `TestFilm.blend` is never modified): preview on the PC; final on the PC while a preview runs on the Mac (both progress at once); pause then resume the final (only missing frames requested); quit the scratch app mid-render and relaunch (re-attaches); turn Tailscale off for 30 s mid-render ("Reconnecting…", then continues) — **ask Duvan before toggling Tailscale**; stop the PC's worker being reachable by pointing Address at a dead port (falls back with notice). After each: `D:` folder gone from the share, no leftover `shot-review` jobs on the Manager.
- [ ] **Step 4: Compare** one final frame rendered on the PC with the same frame rendered locally (view both; note any difference).
- [ ] **Step 5: Gates:** Swift suite twice, `python3 Tools/test_e2e.py`, `python3 -I Tools/test_render_pc.py`, `./Tools/build_app.sh --release`.
- [ ] **Step 6: Commit.** Then tell Duvan what's ready and ask before: installing the new build to `/Applications`, a real Gift Ad final on the PC, and running the finish checklist.

---

## Appendix A: Flamenco 3.9.3 facts (verified from source at tag v3.9.3 and against the live Manager)

- Base `http://render-pc:8080`. No auth. JSON unless noted.
- `GET /api/v3/version` → `{version}`. `GET /api/v3/worker-mgt/workers` → `{workers:[{id,name,status}]}` (`awake`). `GET /api/v3/jobs/types` → `{job_types:[{name,label,settings:[{key,type,default}]}]}`. `GET /api/v3/configuration` → `{shamanEnabled, storageLocation}`. `GET /api/v3/jobs` → `{jobs:[…]}`.
- Shaman: `POST /api/v3/shaman/checkout/requirements` `{files:[{sha,size,path}]}` → only files needing action, `status` `unknown` | `uploading`. `POST /api/v3/shaman/files/{sha256}/{size}` raw body; 2xx ok, 208 already stored, 425 retry later, 417 mismatch. `POST /api/v3/shaman/checkout/create` `{files, checkoutPath}` → `{checkoutPath}` (may have a `-xxxx` suffix; always use the returned one). `path` may contain `/` subfolders.
- `POST /api/v3/jobs` required: `name, type, priority, submitter_platform`; optional `settings, metadata (string→string), storage.shaman_checkout_id`. Undeclared settings keys pass through; defaults are **not** applied by the Manager. `POST /api/v3/jobs/check` dry-runs (204 / 400 with the script's message).
- `GET /api/v3/jobs/{id}` (404 when deleted), `GET /api/v3/jobs/{id}/tasks` → `{tasks:[{id,name,status,steps_completed,steps_total}]}`, `GET /api/v3/tasks/{id}/logtail` → text, last 2048 bytes, lines look like `pid=123 > Fra:12 …`; 204 when empty. The log reaches the Manager in chunks (10 KB or 30 s).
- `POST /api/v3/jobs/{id}/setstatus` `{status, reason}` (`cancel-requested`). `DELETE /api/v3/jobs/{id}` → 204, also removes the job's Shaman checkout.
- Job statuses: `active, canceled, completed, failed, paused, pause-requested, queued, cancel-requested, requeueing, under-construction`. Task statuses: `active, canceled, completed, failed, queued, soft-failed, paused`.
- Job scripts: `scripts/` next to `flamenco-manager.exe`; the folder must exist at Manager start, files are re-read on every request. Type name = file name with `_` → `-`. Globals: `author.Task(name, type)`, `author.Command(name, params, totalStepCount)`, `task.addCommand`, `job.addTask`, `frameCount(range)`, `path.join`, `process.platform`, `print`. `job.settings.<key>`.
- Worker commands: `blender-render {exe, exeArgs, argsBefore[], blendfile, args[]}` → argv `exe + split(exeArgs) + argsBefore + [blendfile] + args`; `exec {exe, args[]}`. Variables `{blender}`, `{blenderArgs}` (`-b -y`), `{jobs}` (`D:\Flamenco\jobs`) are expanded in every string parameter.
- Working reference for upload + `simple-blender-render`: `Tools/render-pc/flamenco_submit_example.py` (present in the working tree, not committed here).
