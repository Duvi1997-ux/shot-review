# Final Video Review Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Open the finished film video Claude exports (`.mp4`/`.mov`) in Shot Review, draw notes on its real frames, and send them to Claude with each note's source `.blend`/scene/camera/frame worked out from a frame map Claude provides.

**Architecture:** A video is a `Film` with `kind: .video`. Its frame map (`VideoMap`) is tiled into ordinary `Shot`s (one per segment, plus "Unmapped" fillers for gaps), so the notes, channel, send/wait, notes panel and shot strip keep working unchanged. For a video, `Shot.frameStart/frameEnd` and `Note.blendFrame` hold **video frames** (1-based); the real Blender source is resolved through the map and stored on the note as `videoSources`. The player plays the one video file; note images are exact frame grabs from it.

**Tech Stack:** Swift 6.2 / SwiftUI, macOS 26, AVFoundation, SwiftPM tests (`App/Tests/ShotReviewCoreTests`), Python harnesses (`Tools/test_mcp.py`, `Tools/test_bridge.py`), Blender bridge add-on (Python, stdlib only).

**Spec:** `docs/superpowers/specs/2026-11-23-final-video-review-design.md` (approved by Duvan 2026-11-23). Read it first; this plan argues from it.

## Global Constraints

- Work on a new branch `feature/final-video-review` (Duvan's rule: never commit on `main`). Commit steps below run only once Duvan has OK'd commits for this build; otherwise skip them and leave changes uncommitted. Leave `TestFilm/TestFilm.blend` (already modified) out of every commit.
- No new dependencies. Swift 6 strict concurrency as the package already uses.
- Video frames are **1-based** everywhere in the map, notes and payloads. `blendFrame = blendStart + (videoFrame − videoStart)`.
- Exact rational rates: a video whose `minFrameDuration` is 1001/24000 is `fps 24, fpsBase 1.001`; never round to 23.976 floats.
- Accepted video extensions: `mp4`, `mov`, `m4v`.
- Sidecar name: `<video stem>.shotmap.json` next to the video. Shot Review writes it only when Claude passed `map` inline; a differing existing sidecar is moved to the Trash first (never deleted, never silently overwritten).
- Per-video data folder: `<video folder>/.shotreview/<video file name with extension>/` (e.g. `.shotreview/Voltik_test_v1.mp4/`) so it never collides with a `.blend` of the same stem. `.blend` films keep `.shotreview/<stem>/`.
- `shot_open` refuses a map only for: invalid JSON, no segments, a segment with `videoStart > videoEnd`, a source with empty `blend`. Everything else opens with warnings and "mapping unverified".
- Claude never opens/switches Duvan's Blender file. `blender_look` with a `source` works only via a connected bridge that already has that `.blend` open; no fallback render.
- Hidden (not greyed) for videos: Preview/Final switch, re-render, Render Final, mark changed, shot detection. Hub calls for those on a video throw `HubServiceError.validationError("This is a video. Ask Claude to export a new version instead of rendering it in Shot Review.")`.
- Bridge bumps to **1.3.0** (`blender_manifest.toml`, `BRIDGE_VERSION`, `ShotReviewInfo.bridgeVersion`).
- UI work follows Duvan's rules: load the `app-brand` skill before any view change (16 pt continuous corners, capsule glass buttons, red destructive); `/icons8` only if a new icon is needed (prefer SF Symbols already in use).
- Full suite stays green: `python3 Tools/test_e2e.py`.

## Review Focus

1. **Frame rates other than 23.976** (25, 29.97 = 30000/1001, 60) — frame count, stepping and timecode must stay exact. Pinned in Task 2 (`testProbeReadsRationalRates`) and Task 4 (`testTimecodeAt30000Over1001`).
2. **Video on an unmounted or moved drive** (WORK DRIVE not plugged in) — the library keeps the item and shows it as missing instead of dropping it or crashing. Pinned in Task 3 (`testMissingVideoStaysInLibrary`).
3. **Notes on unmapped frames** (a gap, or a plain video) — note has no sources, payload says `unmapped`, Claude isn't pointed at a random file. Pinned in Task 4 (`testNoteOnGapHasNoSources`).
4. **Unreadable sidecar on drag-in** (half-written or hand-edited JSON) — opens as plain video with a warning, never refuses. Pinned in Task 3 (`testUnreadableSidecarOpensPlain`).
5. **`previous` pointing at itself or forming a loop** — ignored with a warning, no infinite carry-over. Pinned in Task 5 (`testPreviousPointingToSelfIsIgnored`).

---

### Task 1: Frame map model, validation and source resolution

**Files:**
- Create: `App/Sources/ShotReviewCore/Video/VideoMap.swift`
- Create: `App/Sources/ShotReviewCore/Video/VideoSourceResolver.swift`
- Test: `App/Tests/ShotReviewCoreTests/VideoMapTests.swift`

**Interfaces:**
- Produces:
  - `public struct VideoMap: Codable, Equatable, Hashable, Sendable { var version: Int; var video: String?; var previous: String?; var segments: [VideoMapSegment] }`
  - `public struct VideoMapSegment: Codable, Equatable, Hashable, Sendable { var name: String; var videoStart: Int; var videoEnd: Int; var sources: [VideoMapSource] }`
  - `public struct VideoMapSource: Codable, Equatable, Hashable, Sendable { var label: String?; var blend: String; var scene: String?; var camera: String?; var blendStart: Int; var region: [Double]? }` (region = `[x, y, w, h]`, normalized, top-left origin — same as `NormalizedPoint` in `DrawingCanvasView`)
  - `public enum VideoMapError: Error, Equatable { case invalidJSON(String), noSegments, segmentRangeInverted(String), sourceMissingBlend(String) }`
  - `public struct VideoMapWarning: Codable, Equatable, Hashable, Sendable { var code: String; var message: String }` — codes: `overlap`, `pastEnd`, `gap`, `relativeBlend`, `missingBlend`, `multiSourceWithoutRegion`, `frameCountMismatch`, `unreadableSidecar`, `previousIgnored`
  - `public enum VideoMapValidator { static func parse(_ data: Data) throws(VideoMapError) -> VideoMap; static func validate(_ map: VideoMap, videoFrameCount: Int, fileExists: (String) -> Bool) throws(VideoMapError) -> (map: VideoMap, warnings: [VideoMapWarning]) }` (returned map has segments sorted by `videoStart`)
  - `public struct VideoNoteSource: Codable, Equatable, Hashable, Sendable { var segment: String; var label: String?; var blend: String; var scene: String?; var camera: String?; var blendFrame: Int }`
  - `public enum VideoSourceResolver { static func sources(in map: VideoMap, videoFrame: Int, drawing: [DrawingShape]) -> [VideoNoteSource]; static func tiledShots(map: VideoMap?, videoFrameCount: Int, existing: [Shot]) -> [Shot]; static func videoFrame(for source: VideoNoteSource, in map: VideoMap) -> Int? }`

- [ ] **Step 1: Write the failing tests** (use the Voltik example from the spec as a fixture `voltikMap`: ONER 1–539 → `ONER_final.blend` blendStart 1; "S4 split" 540–700 with S4L region `[0,0,0.5,1]` and S4R region `[0.5,0,0.5,1]`, both blendStart 540; "End card" 701–836 → `S5_endcard.blend` blendStart 1)

```swift
func testValidVoltikMapHasNoWarnings()          // validate(voltikMap, videoFrameCount: 836, fileExists: { _ in true }) → warnings == []
func testUnsortedSegmentsAreSorted()            // shuffled input → result segments' names == ["ONER","S4 split","End card"]
func testHardErrorsRefuse()                     // parse("{"), segments [], videoStart 10 > videoEnd 5, blend "" → each throws the matching VideoMapError
func testSoftProblemsWarn()                     // overlap 500–560 vs 540–700 → "overlap"; videoEnd 900 with 836 frames → "pastEnd";
                                                // gap 540 missing → "gap"; blend "ONER.blend" → "relativeBlend";
                                                // fileExists false → "missingBlend"; two sources, no region → "multiSourceWithoutRegion";
                                                // last videoEnd 800 with 836 frames → "frameCountMismatch"
func testSourceForSingleSegment()               // sources(voltikMap, videoFrame: 412, drawing: []) == [ONER_final.blend, blendFrame 412]
func testEndCardFrameOffset()                   // videoFrame 701 → S5_endcard.blend blendFrame 1; 836 → 136
func testSplitPicksRegionByDrawingCentre()      // pin at (0.25, 0.5) on frame 600 → only S4L, blendFrame 600; box (0.6,0.2)-(0.9,0.8) → only S4R
func testSplitDrawingAcrossRegionsListsBoth()   // arrow from (0.2,0.5) to (0.8,0.5) → [S4L, S4R]
func testSplitTextOnlyListsBoth()               // drawing [] on frame 600 → [S4L, S4R]
func testTiledShotsFillGaps()                   // map ONER 1–539 + End card 701–836, 836 frames → shots: ONER 1–539, "Unmapped" 540–700, End card 701–836
func testTiledShotsPlainVideo()                 // map nil, 836 frames → one shot "Video" 1–836
func testTiledShotsKeepIdsByName()              // existing shot named "ONER" keeps its UUID after re-tiling
func testVideoFrameForSourceInNewMap()          // source ONER_final.blend f 600 in a v2 map where ONER covers video 1–700 → 600; blend not in map → nil
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --package-path App --disable-sandbox --filter VideoMapTests`
Expected: FAIL (types not defined).

- [ ] **Step 3: Implement `VideoMap.swift` and `VideoSourceResolver.swift`**

Drawing centre per shape: pin → its point; other kinds → centre of the bounding box of its points. If every shape's centre falls in the same source's region, return that source; otherwise (spans regions, no drawing, or no regions) return all sources of the segment. Tiled shots: `Shot(name:, order:, blendFile: <first source blend or "">, scene: <first source scene or "">, camera:, frameStart: videoStart, frameEnd: videoEnd, previewRev: nil, finalRev: nil, dirtyPreview: false, dirtyFinal: false)`; overlapping segments are clipped so shots tile `1…videoFrameCount` with no overlap (later segment starts after the earlier one ends). `videoFrame(for:in:)` matches on `blend` (standardized path) plus `camera` when both sides have one.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --package-path App --disable-sandbox --filter VideoMapTests`
Expected: PASS (13 tests).

- [ ] **Step 5: Commit** — `git add App/Sources/ShotReviewCore/Video App/Tests/ShotReviewCoreTests/VideoMapTests.swift && git commit -m "Video review: frame map model, validation and source resolution"`

---

### Task 2: Video probe and exact frame grab

**Files:**
- Create: `App/Sources/ShotReviewCore/Video/VideoProbe.swift`
- Test: `App/Tests/ShotReviewCoreTests/VideoProbeTests.swift`

**Interfaces:**
- Consumes: `VideoEncoder` (existing) to make test movies from generated PNGs.
- Produces:
  - `public struct VideoInfo: Codable, Equatable, Hashable, Sendable { var frameCount: Int; var fps: Int; var fpsBase: Double; var width: Int; var height: Int; var fileSize: Int64; var modifiedAt: Date }`
  - `public enum VideoProbe { static func probe(_ url: URL) async throws -> VideoInfo; static func frameImage(_ url: URL, videoFrame: Int, info: VideoInfo) async throws -> CGImage; static func isVideoPath(_ path: String) -> Bool }`

- [ ] **Step 1: Write the failing tests** — build tiny H.264 movies in a temp dir with `VideoEncoder` from solid-colour PNGs (frame n has red = n × 20).

```swift
func testProbeReadsRationalRates()   // 10 frames at 24000/1001 → fps 24, fpsBase 1.001, frameCount 10;
                                     // 25/1 → 25, 1.0; 30000/1001 → 30, 1.001; 60/1 → 60, 1.0
func testFrameImageIsExactFrame()    // 10-frame movie: frameImage(videoFrame: 7) centre pixel red ≈ 140 (±8 for H.264)
func testFrameImageOutOfRangeThrows()// videoFrame 0 and 11 throw
func testIsVideoPath()               // ".mp4", ".MOV", ".m4v" true; ".blend", ".png" false
```

- [ ] **Step 2: Run** `swift test --package-path App --disable-sandbox --filter VideoProbeTests` — Expected: FAIL.

- [ ] **Step 3: Implement `VideoProbe`** — `AVURLAsset` video track `minFrameDuration` (fall back to `1/nominalFrameRate`); `fps = round(timescale / value)`, `fpsBase = (fps × value) / timescale` rounded to 4 places; `frameCount = Int((duration / frameDuration).rounded())`. `frameImage` uses `AVAssetImageGenerator` with zero tolerance before/after and `appliesPreferredTrackTransform = true`, time = `(videoFrame − 1) × frameDuration` plus half a frame to land inside the frame.

- [ ] **Step 4: Run** the same filter — Expected: PASS (4 tests).

- [ ] **Step 5: Commit** — `git commit -m "Video review: probe rate/frames and grab exact frames"`

---

### Task 3: Video library items — model, storage and `openVideo`

**Files:**
- Modify: `App/Sources/ShotReviewCore/Models/FilmModels.swift` (Film: add `kind`, `video`; decode old files as `.blend`)
- Modify: `App/Sources/ShotReviewCore/Storage/AppPaths.swift:61-68` (`filmDataDir` uses the full file name for video paths)
- Modify: `App/Sources/ShotReviewCore/Hub/HubService.swift` (`openFilm(at:)` routes videos; new `openVideo`; guards on render/detect calls; library load keeps missing videos)
- Test: `App/Tests/ShotReviewCoreTests/VideoLibraryTests.swift`

**Interfaces:**
- Consumes: Task 1 `VideoMapValidator`, `VideoSourceResolver.tiledShots`; Task 2 `VideoProbe`.
- Produces:
  - `public enum FilmKind: String, Codable, Sendable { case blend, video }`
  - `public struct VideoItemInfo: Codable, Equatable, Hashable, Sendable { var info: VideoInfo; var map: VideoMap?; var warnings: [VideoMapWarning]; var previousFilmId: UUID?; var changedSinceNotes: Bool; var missing: Bool }` + `var mappingVerified: Bool { map != nil && warnings.isEmpty }`
  - `Film.kind: FilmKind` (default `.blend`), `Film.video: VideoItemInfo?`, `Film.isVideo: Bool`. For `.video`, `Film.mainBlendPath` holds the video's absolute path (doc-comment it); `fps/fpsBase/resolution` come from `VideoInfo`.
  - `public struct OpenVideoResult: Codable, Sendable { let film: Film; let warnings: [VideoMapWarning] }`
  - `HubService.openVideo(at path: String, map: VideoMap?, focusUI: Bool = true) async throws -> OpenVideoResult`
  - `AppPaths.sidecarMapURL(forVideoPath:) -> URL`

- [ ] **Step 1: Write the failing tests** (use a `HubService` with temp app-support paths as the existing hub tests do, and a 10-frame test movie from Task 2's helper)

```swift
func testOpenVideoWithInlineMapWritesSidecar()     // openVideo(map: m) → film.kind == .video, shots tile 1…10, sidecar exists and decodes == m
func testOpenVideoReadsSidecarWhenNoInlineMap()    // sidecar present, map nil → film.video.map == sidecar
func testInlineMapReplacesDifferentSidecar()       // differing sidecar → old one is in Trash (FileManager.trashItem used; assert original path now holds new map)
func testUnreadableSidecarOpensPlain()             // sidecar "{" → opens, one shot "Video", warnings contains "unreadableSidecar"
func testHardMapErrorRefusesInlineMap()            // inline map with no segments → throws, nothing written, film not added
func testVideoDataDirIncludesExtension()           // filmDataDir(".../Voltik_test_v1.mp4") ends with ".shotreview/Voltik_test_v1.mp4"; ".../X.blend" still ends ".shotreview/X"
func testOpenFilmRoutesVideos()                    // openFilm(at: "<movie>.mp4") returns a .video film
func testRenderCallsRefuseVideos()                 // queuePreviews / queueFinals / assembleFinalFilm / redetectShots on a video throw validationError with the Global Constraints message
func testReopenAfterFileChangedFlagsIt()           // reopen after rewriting the movie with 12 frames → video.changedSinceNotes == true, notes untouched
func testMissingVideoStaysInLibrary()              // delete the movie, reload hub state → film still listed, video.missing == true; openVideo on it throws invalid path
func testOldFilmJSONDecodesAsBlend()               // film.json without "kind" decodes with kind == .blend
```

- [ ] **Step 2: Run** `swift test --package-path App --disable-sandbox --filter VideoLibraryTests` — Expected: FAIL.

- [ ] **Step 3: Implement.** `openVideo`: probe → choose map (inline wins; else sidecar; unreadable sidecar → plain + warning) → validate (hard errors throw before writing anything) → write sidecar if inline (trash a differing one) → tile shots keeping ids by name → store `info`; on reopen compare `fileSize`, `modifiedAt`, `frameCount` with stored and set `changedSinceNotes` → persist + `upsertFilmInMemoryAndLibrary` → broadcast like `openFilm`. Map changes on an existing item: call Task 4's `remapNotesAfterMapChange` (stub it to no-op here; Task 4 fills it). Library load: a video whose file is gone stays with `missing = true`.

- [ ] **Step 4: Run** the filter, then the whole suite `swift test --package-path App --disable-sandbox` — Expected: all PASS (existing 79 + new).

- [ ] **Step 5: Commit** — `git commit -m "Video review: video library items, sidecar map and openVideo"`

---

### Task 4: Notes on videos — sources, frame images, payload to Claude

**Files:**
- Modify: `App/Sources/ShotReviewCore/Models/NoteModels.swift` (Note: `videoSources`, `mapNotice`, `shownOnFilmId`, `shownOnVideoFrame`)
- Modify: `App/Sources/ShotReviewCore/Hub/HubService.swift` (`createNote`/`updateNote` resolve sources for video films; `remapNotesAfterMapChange`; build video context on delivery)
- Modify: `App/Sources/ShotReviewCore/Hub/HubNoteDTOs.swift` (`WaitResponse.videoContext`)
- Modify: `App/Sources/ShotReviewCore/Rendering/NoteImageCompositor.swift:540` (`loadBaseFrame`: video films grab from the video)
- Modify: `App/Sources/ShotReviewCore/Models/NoteMessageFormatter.swift` (video wording)
- Create: `App/Sources/ShotReviewCore/Video/VideoTimecode.swift`
- Test: `App/Tests/ShotReviewCoreTests/VideoNotesTests.swift`

**Interfaces:**
- Consumes: Task 1 `VideoSourceResolver.sources`, Task 2 `VideoProbe.frameImage`, Task 3 `Film.video`.
- Produces:
  - `Note.videoSources: [VideoNoteSource]?`, `Note.mapNotice: String?`, `Note.shownOnFilmId: UUID?`, `Note.shownOnVideoFrame: Int?` (all optional → old notes decode)
  - `public enum VideoTimecode { static func string(videoFrame: Int, fps: Int) -> String }` → `"HH:MM:SS:FF"`, non-drop, frame 1 = `00:00:00:00`
  - `public struct VideoNoteContext: Codable, Equatable, Sendable { let videoPath: String; let videoFrame: Int; let timecode: String; let segment: String; let sources: [VideoNoteSource]; let unmapped: Bool; let mappingVerified: Bool; let mapNotice: String?; let videoChanged: Bool }`
  - `WaitResponse.videoContext: [String: VideoNoteContext]?` (keyed by note id string; nil for `.blend` films) — also returned by `shot_notes`
  - `HubService.remapNotesAfterMapChange(filmIndex: Int, oldMap: VideoMap?, newMap: VideoMap?)`

- [ ] **Step 1: Write the failing tests**

```swift
func testTimecodeAt24000Over1001()     // string(videoFrame: 1, fps: 24) == "00:00:00:00"; 412 → "00:00:17:03"; 836 → "00:00:34:19"
func testTimecodeAt30000Over1001()     // fps 30: 1801 → "00:01:00:00"
func testCreateNoteStoresSources()     // Voltik map film, note at video frame 412 → videoSources == [ONER_final.blend f 412]
func testRedrawingDraftRecomputesSources() // split frame 600, drawing moved from left to right half → sources S4L → S4R
func testNoteOnGapHasNoSources()       // note inside "Unmapped" shot → videoSources == [], context.unmapped == true
func testMapChangeRemapsDraftsOnly()   // new map shifts ONER by +10: draft re-mapped silently (f 422); sent note keeps f 412 and
                                       // mapNotice == "Map changed — source is now ONER_final.blend f 422"
func testWaitPayloadCarriesVideoContext() // send a video note → wait response videoContext[id] has videoPath, videoFrame 412, timecode, mappingVerified true
func testVideoNoteImageIsVideoFrame()  // composited image for a note at frame 7 of the colour test movie has the frame-7 colour under the drawing
func testCopyAsMessageForVideo()       // NoteMessageFormatter → first line "Open <video path> in Shot Review and address these notes:",
                                       // note line "- ONER · video f 412 (ONER_final.blend f 412): \"…\""
```

- [ ] **Step 2: Run** `swift test --package-path App --disable-sandbox --filter VideoNotesTests` — Expected: FAIL.

- [ ] **Step 3: Implement.** For video films `Note.blendFrame` and `filmFrame` are the video frame the UI already passes (shots start at `videoStart`, so the timeline's `blendFrame` equals the video frame). Sources are resolved in `createNote` and in `updateNote` when the drawing changes and the note is still unsent. `mapNotice` wording is exact: `"Map changed — source is now <blend file name> f <frame>"` (or `"Map changed — this frame is no longer mapped"`). The base frame for a note shown on a newer version (`shownOnFilmId` set) is grabbed from that film's video at `shownOnVideoFrame`.

- [ ] **Step 4: Run** the filter and the whole suite — Expected: all PASS.

- [ ] **Step 5: Commit** — `git commit -m "Video review: note sources, exact frame images and Claude payload"`

---

### Task 5: Versions — carried-over notes and before/after

**Files:**
- Create: `App/Sources/ShotReviewCore/Video/VideoVersions.swift`
- Modify: `App/Sources/ShotReviewCore/Hub/HubService.swift` (link `previous` in `openVideo`; `carriedNotes(for:)`; reopen-on-newer sets `shownOnFilmId/shownOnVideoFrame`; `sendNotes` on a newer version also sends carried notes awaiting send)
- Test: `App/Tests/ShotReviewCoreTests/VideoVersionsTests.swift`

**Interfaces:**
- Consumes: Task 1 `VideoSourceResolver.videoFrame(for:in:)`, Task 3 `VideoItemInfo.previousFilmId`, Task 4 note fields.
- Produces:
  - `public struct CarriedNote: Equatable, Sendable { let note: Note; let ownerFilmId: UUID; let displayVideoFrame: Int; let fromLabel: String }` (`fromLabel` e.g. `"v1"`: trailing `_v<N>` of the owner's file stem, else the owner's name)
  - `HubService.carriedNotes(for filmId: UUID) -> [CarriedNote]` — previous version's notes whose status is `fixed`, `sent`, `working`, `question` or `reopened` (not approved / wontfix / noted / draft)
  - `public enum VideoVersions { static func groups(_ films: [Film]) -> [[Film]]; static func displayName(_ group: [Film]) -> String }` → `"Voltik_test · v1, v2"`
  - `public enum VideoFixComparison { static func images(note: Note, owner: Film, shownOn: Film?) async throws -> (before: CGImage, after: CGImage?) }`

- [ ] **Step 1: Write the failing tests**

```swift
func testPreviousLinksVersions()                // open v1, then v2 with map.previous "../test_v1/Voltik_test_v1.mp4" → v2.video.previousFilmId == v1.id
func testCarriedNotesUseMatchingFrame()         // v1 fixed note at ONER f 600; v2 map ONER covers video 1–700 shifted by +5 → displayVideoFrame 605
func testCarriedNotesFallBackToSameVideoFrame() // source blend absent from v2 map → displayVideoFrame == note.blendFrame (clamped to v2 frameCount)
func testApprovedNotesAreNotCarried()           // approved / wontfix / noted / draft v1 notes are absent
func testReopenOnNewerVersionRecordsFrame()     // reopen carried note from v2 → same note id, status .reopened, shownOnFilmId == v2.id, shownOnVideoFrame 605
func testSendOnNewerVersionIncludesCarried()    // sendNotes(v2) delivers the reopened v1 note; its image is v2's frame 605
func testPreviousPointingToSelfIsIgnored()      // map.previous == own path → previousFilmId nil, warning "previousIgnored"; a v1↔v2 loop is also refused
func testGroupsAndDisplayName()                 // v1 + v2 linked → one group, "Voltik_test · v1, v2"; an unlinked video stays alone
func testFixComparisonBeforeOnly()              // note on v1 with no newer version → after == nil
```

- [ ] **Step 2: Run** `swift test --package-path App --disable-sandbox --filter VideoVersionsTests` — Expected: FAIL.

- [ ] **Step 3: Implement.** `previous` resolves relative to the video's folder; link only to a video film already in the library or with data on disk (open it quietly if it has `.shotreview` data); otherwise add warning `previousIgnored`. Walk the chain with a visited set to refuse loops.

- [ ] **Step 4: Run** the filter and the whole suite — Expected: all PASS.

- [ ] **Step 5: Commit** — `git commit -m "Video review: versions, carried-over notes and before/after"`

---

### Task 6: MCP tools and the bridge look by source

**Files:**
- Modify: `App/Sources/ShotReviewCore/MCP/MCPToolDispatcher.swift` (`shot_open` schema/handler, `blender_look` schema/handler, `shot_preview`/`shot_render` errors for videos)
- Modify: `App/Sources/ShotReviewCore/MCP/HubTransport.swift` (`openFilm(path:map:)`, `bridgeLook` with source)
- Modify: `App/Sources/ShotReviewCore/Hub/HubService.swift` (HTTP route body for open; `bridgeLook(source:)`; `resolveBridge` for a video film; `bridgeExec` with a video note id picks the note's source blend)
- Modify: `App/Sources/ShotReviewCore/Models/BridgeModels.swift` (`BridgeLookRequest.shot` optional + `source: VideoNoteSource?`)
- Modify: `App/Sources/ShotReviewCore/Blender/BridgeClient.swift` (`look(... scene:)`)
- Modify: `BlenderAddon/shot_review_bridge/__init__.py` (`_handle_look` accepts `scene`; `BRIDGE_VERSION = "1.3.0"`), `BlenderAddon/shot_review_bridge/blender_manifest.toml` (`version = "1.3.0"`), `ShotReviewInfo.bridgeVersion`
- Test: `App/Tests/ShotReviewCoreTests/VideoMCPTests.swift`, `Tools/test_mcp.py`, `Tools/test_bridge.py`

**Interfaces:**
- Consumes: Task 3 `openVideo`/`OpenVideoResult`, Task 4 `VideoNoteContext`, Task 1 `VideoMap`.
- Produces:
  - `HubTransport.openFilm(path: String, map: VideoMap?) async throws -> OpenVideoResult` replaces `openFilm(path:)` (for a `.blend`, `warnings` is `[]`); the hub's open HTTP route takes `{ path, map? }` and returns `OpenVideoResult`.
  - `shot_open` inputs: `path` (required; `.blend` or video), `map` (object, optional, the sidecar JSON shape). For a video it returns `{ filmId, kind: "video", segments, warnings, mappingVerified }` and queues nothing. Description adds: "For an exported film video, pass the video path and the frame map; set map.previous to the previous version's video."
  - `blender_look` inputs: `shot` **or** `source` (`{ blend, scene?, camera?, frame }`), plus `width`. With `source`: only a bridge with that `.blend` open; otherwise error text exactly `"<file name> isn't open in Blender. Ask Duvan to open it, then look again."`
  - Bridge `/look` payload: optional `scene` — set the window's scene for the look and restore it in `finally`, alongside the existing frame/camera restore.
  - `resolveBridge(forFilmIdentifier:)` on a video film throws `validationError("This is a video. Pass the note's source .blend path as 'film'.")`.

- [ ] **Step 1: Write the failing tests**
  - Swift `VideoMCPTests`: `testShotOpenVideoPayload` (kind "video", 3 segments, `mappingVerified` true, no preview jobs), `testShotOpenRefusesBadMap` (error result, `isError` true), `testBlenderLookSourceWithoutBridgeErrors` (exact error text above), `testShotRenderOnVideoErrors` (Global Constraints message), `testExecWithVideoNoteTargetsSourceBlend` (fake bridge list with `ONER_final.blend` open → that bridge is chosen).
  - `Tools/test_mcp.py`: new case calling `shot_open` with a generated movie + inline map over stdio; asserts `"kind": "video"` and that the sidecar file now exists.
  - `Tools/test_bridge.py`: `/look` with `scene` set to a second scene of the background test file → image written, active scene restored afterwards; manifest version `1.3.0`.

- [ ] **Step 2: Run** `swift test --package-path App --disable-sandbox --filter VideoMCPTests`, `python3 Tools/test_mcp.py`, `python3 Tools/test_bridge.py` — Expected: new cases FAIL.

- [ ] **Step 3: Implement** the interfaces above. Rebuild the add-on zip with `BlenderAddon/build_zip.sh`.

- [ ] **Step 4: Run** the three commands again — Expected: all PASS.

- [ ] **Step 5: Commit** — `git commit -m "Video review: shot_open for videos, blender_look by source, bridge 1.3.0"`

---

### Task 7: App UI for videos

Load the `app-brand` skill before editing views.

**Files:**
- Modify: `App/Sources/ShotReview/App/AppViewModel.swift:621-675, 930-940, 1039` (open panel, drop and relink accept `mp4/mov/m4v`; opening a video calls the hub's open with no map so the sidecar is used)
- Modify: `App/Sources/ShotReviewCore/Rendering/VideoEncoder.swift` (`buildComposition` for `.video`: insert the whole file's video track at zero; timeline from the tiled shots)
- Modify: `App/Sources/ShotReview/Views/PlayerController.swift` (signature includes video path + `modifiedAt`)
- Modify: `App/Sources/ShotReview/App/ShotReviewApp.swift` (hide Preview/Final picker and Render Final for videos; sidebar groups versions via `VideoVersions`)
- Modify: `App/Sources/ShotReview/Views/PlayerAndCanvasView.swift` (frame readout; banners)
- Modify: `App/Sources/ShotReview/Views/ShotStripView.swift` (no render states / context menu render items for videos; thumbnails grabbed from the video)
- Modify: `App/Sources/ShotReview/Views/NotesPanelView.swift` (carried notes labelled "from v1"; `mapNotice` line; Check Fixes for carried fixed notes)
- Modify: `App/Sources/ShotReview/Views/CheckFixesView.swift` (accept `VideoFixComparison` images)
- Test: `App/Tests/ShotReviewCoreTests/VideoPlaybackTests.swift`

**Interfaces:**
- Consumes: Tasks 3–5 (`Film.isVideo`, `VideoItemInfo`, `carriedNotes(for:)`, `VideoVersions`, `VideoFixComparison`, `VideoTimecode`).
- Produces: UI only, plus `VideoEncoder.buildComposition` handling `.video`.

Exact copy (from the spec, via `ux-writing` tone):
- Frame readout, mapped: `f 412 · 00:00:17:03 · ONER_final.blend f 412`; split with both sources: `… · ONER_final.blend f 600 (S4L / S4R)`; unmapped: `f 560 · 00:00:23:07 · not mapped`
- Banner, map warnings: `Mapping unverified — <first warning message>. Notes still send, marked unverified.`
- Banner, file changed: `This video changed since the notes were made.`
- Banner, missing: `Can't find this video. Connect its drive or point Shot Review to it.` with a **Locate…** button (relink).

- [ ] **Step 1: Write the failing test** `testVideoCompositionMapsFramesToTime` — `buildComposition` for a 10-frame 24000/1001 video film → timeline `totalFrames == 10`, `time(forFilmFrame: 6) == CMTime(value: 6006, timescale: 24000)`, `hasAnyRenderedMovie == true`.

- [ ] **Step 2: Run** `swift test --package-path App --disable-sandbox --filter VideoPlaybackTests` — Expected: FAIL.

- [ ] **Step 3: Implement** the composition, then the view changes above.

- [ ] **Step 4: Verify.** Run the filter (PASS); `./Tools/build_app.sh` then launch `build/Shot Review.app`, open a generated test movie with a map, and check: frame step lands on exact frames, readout text, banners, hidden render controls, drawing a note, and the version group in the sidebar. Screenshot the window next to a system window and compare corners (Duvan's rule).

- [ ] **Step 5: Commit** — `git commit -m "Video review: open, play and annotate videos in the app"`

---

### Task 8: Skill, docs, full verification and live check

**Files:**
- Modify: `Skill/shot-review/SKILL.md` (new section "Reviewing an exported film"; then copy to `~/.claude/skills/shot-review/SKILL.md`)
- Modify: `README.md` (video review in "How the Loop Works", shortcuts unchanged, `shot_open` inputs), `SPEC.md` §19 (move "review exported video" out of Phase 2 if listed; add a short section pointing at the design doc)

Skill section must say: whenever you export a film for Duvan, write `<video stem>.shotmap.json` (format in the design doc) next to the video, call `shot_open` with the video path and the map (`previous` set for a new version), then `shot_wait`; always export a new versioned name (`_v2`, …), never over an old file; for a video note, use `blender_look` with the note's `source` and pass the source `.blend` path as `film` to `blender_scene`/`blender_exec`/`blender_save`; if that file isn't open in Blender, ask Duvan to open it — never open it yourself; to fix a wrong map, call `shot_open` again with the corrected inline map.

- [ ] **Step 1: Write the docs and skill section above; copy the skill to `~/.claude/skills/shot-review/SKILL.md`.**

- [ ] **Step 2: Full suite** — `./Tools/build_app.sh --release && python3 Tools/test_e2e.py` — Expected: all steps green (Swift tests, MCP harness, bridge harness, codesign).

- [ ] **Step 3: Install** — quit Shot Review, copy `build/Shot Review.app` to `/Applications`, install the 1.3.0 add-on; ask Duvan to save and restart Blender.

- [ ] **Step 4: Live check with Duvan's real video** (ask Duvan first: this writes `Voltik_test_v1.shotmap.json` next to his video on WORK DRIVE). From a fresh Claude chat: `shot_status` shows `bridgeVersion: "1.3.0"`; `shot_open` with `/Volumes/WORK DRIVE/Voltik 252 AD/renders/final/test_v1/Voltik_test_v1.mp4` and the map from the design doc's table (ONER 1–539, split 540–700 with regions, end card 701–836) → 3 segments, `mappingVerified` true; Duvan draws one note on each segment (one on each side of the split) and sends; the `shot_wait` payload shows the right `.blend` + frame per note and the image is the real video frame; `blender_look` with a note's `source` works when that file is open in Blender and gives the "isn't open" message when it isn't.

- [ ] **Step 5: Commit** — `git commit -m "Video review: skill, docs and verification"`; then offer Duvan the `~/.claude` sync (`bash ~/.claude/setup/sync.sh`) because the installed skill changed.
