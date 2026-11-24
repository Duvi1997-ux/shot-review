# Session hand-off (2026-11-24, layout fix + voice notes: built, run and tested, report written; commit and install wait for Duvan)

> The earlier hand-off for the video-review feature (final review, install, live check) is still open and is in git:
> `git show 48bac73:HANDOFF.md`. This file covers only the two jobs below.

**Goal:** (1) fix the window reflowing when Duvan switches shots; (2) voice notes: he talks while the film plays and
each phrase becomes a draft note pinned to the frames he was watching. Task brief came from the session
"Shot review bugs and voice sync feature" (`local_faac7fb1-c09b-4332-9ebf-30c2a1fcfed3`); reports go back to it.

**Where the work is:** worktree `.claude/worktrees/strange-goldberg-e434e3`, branch `claude/strange-goldberg-e434e3`.
**Committed on 2026-11-24 15:40 with Duvan's yes**, as one commit on this branch ("Voice notes, a window that keeps
its layout, and a waiting-for-the-drive screen"). Not pushed, not merged (Duvan's rule: never push).

## Important: the base branch changed
Duvan's installed `/Applications/Shot Review.app` (built Nov 24 09:51) comes from `feature/final-video-review`
(tip 48bac73, 25 commits ahead of `main`, 5 not pushed), not from `main`. His library holds only video films (.mp4).
The worktree was cut from `main`, so before changing code I fast-forwarded this branch to
`feature/final-video-review`. Merging this branch brings that feature branch along. Tell Duvan in the report.
(Also noted in the shared notes folder: `01-base-branch-finding.md`.)

## Done
**Job 1 (layout).** Real cause (reproduced in a test, 712 pt vs 436 pt minimum width): on a video film the source badge in
the transport bar (`VideoFrameReadoutView`, `ViewThatFits`) kept `f 540 (S4L nightstand / S4R desk-wall)` at fixed size in
its last fallback, so the player column's minimum width grew on "S4 split", the row overflowed the window on both sides.
- `PlayerAndCanvasView.swift`: readout gets a last fallback that drops file names and truncates in the middle; head text
  no longer `fixedSize`; the .blend film badge (`shotFrameBadgeText`) is one line, middle-truncated, lowest priority,
  with tooltip + accessibility label (`PlayerController.shotFrameBadgeAccessibilityText`).
- New `PlayerColumnLayout.minWidth = 420` + `.playerColumnFrame()` (fixed minimum width, clipped), used in
  `FilmDetailView` (`ShotReviewApp.swift`): no content can widen the column again.
- Sweep: no other horizontally fixed dynamic text found. Added `lineLimit(1)` to the frame-range chip and the Notes
  panel's shot header (middle truncation + tooltip).
- New test target `ShotReviewAppTests` (`App/Tests/ShotReviewAppTests/LayoutWidthTests.swift`, 5 tests) measures
  minimum widths with `NSHostingController`; registered in `App/Package.swift`.

**Job 2 (voice notes).**
- Core, tested (`App/Sources/ShotReviewCore/Voice/VoiceNoteSync.swift`, `App/Tests/ShotReviewCoreTests/VoiceNoteSyncTests.swift`):
  `VoiceNoteTiming` (phraseGap 1.0 s, default reaction delay 0.5 s, range 0–2 s, recognitionLag 0.8 s, pauseTailLimit 8 s),
  `PlayheadLog` (clock time → film frame), `AudioClockMap` (audio time → clock time), `VoicePhraseAccumulator` +
  `VoicePhraseSplitter`, `VoiceNotePlacer` (pin earlier by the reaction delay through unbroken playback only, clamp at shot
  start, range end clamped to the shot, a jump/scrub ends the range).
- Model/hub: `Note.madeByVoice`, `CreateNoteRequest.madeByVoice`, `HubService.createNote(madeByVoice:)`,
  `AppSettings.voiceReactionDelay` (optional, read via `voiceNoteReactionDelay`), `PatchSettingsRequest.voiceReactionDelay`.
- App: `App/Sources/ShotReview/Voice/SpeechListener.swift` (AVAudioEngine tap → `SpeechAnalyzer` with
  `SpeechTranscriber`, falls back to `DictationTranscriber`; permissions; all on-device) and `VoiceNoteController.swift`
  (phases off/preparing/ready/listening/finishing; one session from Play until the end of the sentence after Pause).
  `PlayerController` got `onPlayingChanged`, `onFrameShown`, `displayedFilmFrameNow`.
- UI: mic button after the transport buttons (orange when on, a ring that fades in and out while listening, steady under
  Reduce Motion; `BrandMotion.listeningPulse`), live caption over the picture, provisional mic markers on the timeline,
  voice notes' pins carry a mic, "Voice" badge on note cards, `V` menu shortcut (Notes menu), Settings → Voice Notes
  (reaction delay stepper).
- **Editing a draft** (new, needed for "review, edit, draw on them"; the app had no way to change a draft): pencil button
  on a draft card → `AppViewModel.beginEditingNote` puts text/drawing/range in the composer on the note's frame; Return
  saves through `hub.updateNote`; Esc or the chip's x cancels (`cancelEditingNote`, `playheadChangedShot`).
- Build: `Tools/build_app.sh` adds `NSMicrophoneUsageDescription` + `NSSpeechRecognitionUsageDescription` and signs the
  app with `Tools/ShotReview.entitlements` (audio-input); the helper is signed without entitlements (no more `--deep`).
- Docs: `README.md` (shortcut `V`, "Voice notes while playing"), `Skill/shot-review/SKILL.md` ("Voice notes" section).

**Verified (second session, 2026-11-24 afternoon):** `swift test` (233 core + 5 layout tests), `./Tools/build_app.sh --release`,
`python3 Tools/test_e2e.py`: all green. `build/Shot Review.app` is the current release build.

## Second session: what was checked and changed
**Job 1, checked in an isolated copy** (test film `Layout_test_v1.mp4`, three shots, window 1266 pt wide like Duvan's):
sidebar, player and Notes panel keep the same frames on all three shots (measured through accessibility, exact PID).
Duvan's installed build, on the same shot at the same window size, has the sidebar 62 pt off the window's left edge
and the readout 482 pt wide: the bug, live. At the smallest window (1080 pt) nothing moves between shots either.

**Job 2, run for real.** The speech code had never run; what running it showed, and what changed:
- Apple's recognizer works in 4-second pieces unless `.fastResults` is set: words came 2–4 s late. Now on
  (`SpeechListener.makeRecognizer`): a guess about every second, final words about 1 s after a sentence.
- A guess has no time per word; its range starts where the last final words ended (long before he spoke, after a
  silence). `SpeechListener.GuessDating` dates it `recognitionLag` before the audio the recognizer had reached.
- `VoiceNoteTiming.recognitionLag` 0.8 → 1.5 s (measured: first guess 0.9–1.35 s after he starts talking).
- After Pause the old rule (quiet for 1 s) would have cut him off between two guesses. New rule
  `VoiceNoteTiming.pauseTailIsOver`: 1.5 s after Pause if he says nothing, else 2.5 s after the last new words, 8 s at most.
- The speech-recognition permission is not needed (the recognizer ran without it in a command-line probe and in the
  app): the request, the `speechDenied` error and the Info.plist text are gone. Only the microphone is asked for.
- Microphone: a new `AVAudioEngine` each time it opens; when the input changes mid-session (seen for real: the Sony
  Bluetooth headset switching to its call mode right after opening) it is opened again in the same session instead
  of failing. Up to 5 times a session.
- Dictation fallback (other languages) now asks for `.frequentFinalization`; probed on the command line only.
- Test hook: `SHOTREVIEW_VOICE_TEST_AUDIO=/path/to/speech.aiff` plays a recording to the recognizer in place of the
  microphone (real time, from its start at every Play, then silence; no permission asked). Make one with
  `say -o clip.aiff "First sentence. [[slnc 1500]] Second sentence."`.
- Log: `/usr/bin/log stream --level debug --predicate 'subsystem == "com.duvanprieto.shotreview"'` (category `voice`:
  timings, counts and microphone level, never the words).
- New tests: suite "Voice notes: timing against the real recognizer" in `VoiceNoteSyncTests.swift`.

Run in the copy with a recorded clip (known word times, 23.976 fps): six notes, every pin and range end within a frame
of the expected one; range clamped at the shot's end; pause mid-sentence (range ends on the paused frame, sentence
finished after Pause); jump to another shot mid-sentence (range ends where he was); mic off mid-sentence (what was
said so far becomes a note); frame steps after Pause extend the range; pencil → change text → save keeps frames
and the Voice mark. Run on the real microphone (Sony WH-1000XM5 over Bluetooth): opens, hears, makes a note,
closes about 2 s after Pause; no crash.

**Duvan's own spoken test (14:52):** three notes from two remarks, text and frames right. Two findings:
- A noise after Pause that the recognizer first guessed as "like" and then took back became a note. Fixed:
  `SpeechListener.stop()` says whether the recognizer finished, and `VoicePhraseAccumulator.flush(keepingGuesses:)`
  drops leftover guesses when it did (test "A guess the recognizer took back makes no note").
- The Bluetooth microphone opened 2.3 s after Play (cold), so anything said in that time was not heard.

## Third round (2026-11-24, after the install): Duvan asked for four of the reported items
- **Note field on its own row** (`DrawingAndComposerBarView`): tools on the first row; "Editing" chip, range chip,
  field and save button on the second. Editing a ranged voice note at his window size: field 64 → 306 pt
  (519 pt with no chips). The transport panel is one row (about 36 pt) taller.
- **Window minimum 1080 → 1124**, worked out in `MainWindowLayout` (sidebar at its widest 320 + padding 48 + player
  column 420 + gap 16 + Notes 320). At 1124 with his 295 pt sidebar nothing is cut off on either side.
- **Source badge** (`VideoFrameReadoutView`): when there isn't room for even a short badge it goes (and the dot that
  led into it), instead of an empty pill and a cut timecode.
- **Send button** (`NotesFooterBar`, taken out of `NotesPanelView` so it can be measured): labels are one line, and
  when the full title doesn't fit beside "Check Fixes 14" the row falls back to "Send" / "Send 3".
- **Sidebar subtitle**: one line, tooltip with the whole text.
- **Banners**: already capped on this branch (line limits, no vertical `fixedSize`); the hand-off note was stale. No change.
- Tests: suite "Words keep their room" (note field width while editing and without, footer height) and the window
  minimum in `LayoutWidthTests.swift`. Checked in an isolated copy at 1266 and 1124 pt. All tests and e2e green.
- Installed at 15:05 (see below). Not seen yet with real fixed notes: the shortened Send title.
- If the isolated copy is resized, put its window back to 1266×806 and quit it normally: the window size is
  restored from state shared with the installed app.

## Fourth round (2026-11-24 15:20, third session): "waiting for the drive" at launch (Duvan: "Yes, add it")
Cause of the empty window: `HubService.loadPersistedState()` reads each film's `film.json` beside the film (on the
drive), that read waits on macOS's question, the hub actor is stuck in it, and the app's `hub.start()` never returns;
`films` stays empty and `EmptyLibraryView` said "No films yet".
- `ShotReviewCore/Storage/LibraryVolumes.swift`: drive names from the library's paths alone (`/Volumes/<name>/…`),
  nothing on the drive is touched.
- `ShotReview/App/LibraryStartupNotice.swift`: the wording (one drive: `Waiting for “WORK DRIVE”` + "Your films are on
  this drive. If macOS is asking whether Shot Review can access files on it, click Allow."; several drives; no drive:
  "Loading your films…") and `LibraryStartupView` (drive symbol, title, message, small spinner).
- `AppViewModel`: `isLoadingLibrary` (from launch until the films are loaded, only when `films.json` lists films),
  `libraryStartupNotice` (set after 0.8 s of loading, so a normal launch shows no message; the window is blank for
  that moment in place of a flash of "No films yet"), `showLibraryIsLoading()`.
  `DetailRouterView.libraryPlaceholder` picks the view.
- Test hook: `SHOTREVIEW_TEST_STARTUP_HOLD=<seconds>` (or `viewModel.holdLibraryLoading`) holds the hub's start back.
  A pipe in place of `film.json` does not work for this: `Data(contentsOf:)` refuses it at once.
- Tests: `LibraryVolumesTests.swift` (core), `LibraryStartupTests.swift` (app; includes the held-back launch).
- Verified 15:30–15:35: `swift test` (237 core + 14 app tests), `./Tools/build_app.sh --release`, `python3 Tools/test_e2e.py`
  all green; `build/Shot Review.app` is this build. Seen in an isolated copy (`open -g -n -a build/Shot Review.app
  --env SHOTREVIEW_DATA_DIR=<scratch> --env SHOTREVIEW_TEST_STARTUP_HOLD=25`, `films.json` naming a film on
  `/Volumes/DEMO DRIVE`, a drive that does not exist): the waiting screen, then the film (as missing) once the hold
  ends. Copy closed with `kill -TERM <its pid>`; Duvan's app (35047) untouched. Installed at 15:34 (see "Third install").
  Not seen with the real macOS question: it did not come up on that install.
- Not changed: the hub still starts only after the films load, so Claude can't connect while macOS is asking.
  If Duvan clicks "Don't Allow", the films come up as missing ("Connect its drive…"), which is the wrong hint.

## Third install (2026-11-24 15:34, Duvan: "Yes, install")
The fourth-round build is in `/Applications/Shot Review.app` (PID after launch 37984; binary identical to
`build/Shot Review.app`). The 15:05 build is in the Trash as "Shot Review (layout fixes build, 2026-11-24 15.05).app".
His app was idle before the quit (no draft text, no drawing, no render job, Claude not connected); quit with
`osascript -e 'tell application "/Applications/Shot Review.app" to quit'`.
**macOS did not ask about the drive this time**: "Hub stopped" 20:34:28Z, "Hub started … (pid 37984)" 20:34:34Z, all
five films listed, Voltik_v4_ae_quick open, Send button disabled as before. So "a new build makes macOS ask again"
is not true every time, and the waiting screen has still only been seen in the isolated copy.

## Second install (2026-11-24 15:05), waiting on Duvan's click
With Duvan's yes, the third-round build went to `/Applications/Shot Review.app` (PID after launch: 35047). The build
before it is in the Trash as "Shot Review (first voice notes build, 2026-11-24 14.54).app"; the one from the morning
is there too ("Shot Review (before voice notes, 2026-11-24).app").
**The app came up with an empty library ("No films yet") and no hub** (no `hub.json`, no "Hub started" line in
`~/Library/Application Support/Shot Review/logs/shotreview-2026-11-24.log`). Cause, seen on screen: macOS is asking
**"Shot Review" would like to access files on a removable volume** (all five films are on `/Volumes/WORK DRIVE`), and
the hub's start waits on that answer while it loads the films. `films.json` is intact (5 films). Duvan has to click
**Allow** himself; never click it for him. After that the hub should start and the films appear; if they don't,
quit and reopen the app (ask first).
Do not `ls` folders on `/Volumes/WORK DRIVE` from the shell: it hangs and makes macOS ask the same for Claude.
`stat` on a known file path works.

## Left (next step first)
- [x] **Checked 15:12–15:16 (third session), installed build, PID 35047.** The macOS prompt was answered at 15:10:
      "Hub started on 127.0.0.1:7790 (pid 35047)" at 20:10:45Z, `hub.json` present, all five films listed,
      Voltik_v4_ae_quick open. On "S4 split" (frame 540) and on "ONER" (frame 1) every frame is the same: window
      499,248 1266×806, sidebar 499 wide 295 (on the window's edge), canvas 818 wide 587, Notes 1421 wide 320,
      readout 319 pt with the badge cut in the middle. Tools at y 782, note field on its own row at y 818 (519 pt).
      Footer: "Check Fixes 14" and a one-line "Send" (64×28). Playhead left on ONER frame 1, where it was.
      Peekaboo: `see` needs `capture_engine: classic` in this setup; clicks report "no confirmed outcome" but land.
- [ ] Told Duvan, waiting on his answer: a new build makes macOS ask again for the removable volume, and until it is
      answered the app looks empty instead of saying what it waits for (worth a "waiting for the drive" state).
- [ ] The installed skill (`~/.claude/skills/shot-review/SKILL.md`) still has no "Voice notes" section (checked 15:15).
- [x] Visual check of job 1, voice notes run for real, Duvan's spoken test, isolated copy closed, final report written.
- [x] Installed on 2026-11-24 14:54 with Duvan's yes: `build/Shot Review.app` → `/Applications/Shot Review.app`. The
      build from before is in the Trash as "Shot Review (before voice notes, 2026-11-24).app". Checked on his film
      (Voltik_v4_ae_quick, S4 split, frame 540): sidebar on the window's edge, readout 319 pt (was 482).
- [ ] Tell-him item found after installing: with "Check Fixes 14" showing, the greyed-out "Send to Claude" button
      wraps onto two lines in the Notes panel's footer (not changed by this work).
- [ ] Settings → Install (the Claude skill) so `~/.claude/skills/shot-review` gets the "Voice notes" section, then offer the sync.
- [ ] Not checked by hand (needs the copy in front, which takes Duvan's keyboard and pointer): drawing on a voice
      note while editing it, and delete + ⌘Z keeping the Voice mark (the code path is `AppViewModel` line ~772).
- [ ] Duvan's decisions from the report: the edit field's width, the Bluetooth microphone delay, the window minimum.
- [x] Committed with Duvan's yes (see the top). Later changes: commit only when he asks; never push. Ask before
      quitting or replacing his installed app.

## To tell Duvan (report first, nothing here was fixed silently)
- The base branch change (above).
- Listening goes on after Pause until he stops talking (1.5 s if he says nothing, 8 s at most). The brief said
  "pausing stops both"; this is the first session's reading of "pausing mid-sentence still maps correctly".
- A note appears 2–3 s after he finishes saying it.
- Draft editing (pencil button) is new and works for typed drafts too.
- **The edit field is tiny at his window size**: with a frame range (every voice note has one) the composer row
  holds two chips and the text field shrinks to about 64 pt (8 characters). Hiding the sidebar or a wider window
  fixes it for now. A real fix moves the note field to its own row: a change to the main screen, so not done unasked.
- **Bluetooth headset as microphone**: the Mac's input is his Sony WH-1000XM5. Opening it takes 0.5 s (3 s the first
  time) after Play, so first words can be missed, and the headphones drop to call quality while it listens. The
  MacBook's own microphone or the Comica has no such gap. Options: pick another input in System Settings > Sound;
  or keep the microphone open while the mic button is on; or add a microphone picker to Settings.
- Film sound from speakers would be heard as speech (headphones avoid it).
- Voice notes listen in the Mac's first preferred language (English if unsupported); there is no language picker yet.
- macOS did not ask for the microphone again after a new build (the first session expected it would each time).
- The speech model may be downloaded by macOS the first time (audio never leaves the Mac).
- `Skill/shot-review/SKILL.md` changed in the repo; the installed copy in `~/.claude/skills/shot-review` is updated by
  Settings → Install (then offer the `~/.claude` sync once).
- Smallest window (1080 pt) with the sidebar dragged wider than about 275 pt: the content is up to 44 pt wider than
  the window (10 pt cut on each side at his 295 pt sidebar). It does not change between shots and is older than this
  work. One-line fix: window minimum 1080 → 1124. At that size the source badge also shrinks to an empty pill.
- Not fixed, same family as job 1 but about height: `MissingBlendBannerView` and `ErrorBannerView` use
  `fixedSize(horizontal: false, vertical: true)` and can make the window taller at tiny widths (the old hand-off lists it).
  The sidebar's subtitle text has no line limit and wraps for long subtitles.

## Gotchas
- `TestFilm/TestFilm.blend` must never be committed.
- Never open, revert or quit Duvan's Blender, and never render in it.
- The Hub uses ports 7790–7799; an isolated copy with `SHOTREVIEW_DATA_DIR` takes the next free one and keeps its own
  data, so it doesn't touch his films or notes. Don't approve, reopen or delete his notes.
- `AppSettings.voiceReactionDelay` is optional on purpose: a required key would make old settings files fall back to
  defaults (`FilmStore.loadSettings` swallows decode errors).
- The isolated copy shares the installed app's bundle id: System Events (osascript) resolves "the process with this
  PID" to Duvan's own app. Use Peekaboo with `PID:<pid>` or `AXUIElementCreateApplication(pid)`; put the copy's
  window back to 499,248 1266×806 before quitting (the saved window frame is shared too).
- The test film and data are in the first session's scratchpad (paths under "Launch" in git history of this file:
  `.../3f11f2ac-…/scratchpad/film/Layout_test_v1.mp4`, data dir `.../scratchpad/data`); `/private/tmp` is cleared on reboot.
- Speech API facts were read from the SDK's `Speech.swiftinterface` (macOS 27 SDK; the app targets macOS 26, so
  `AnalyzerInputConverter` and the new `installTap(...error:)` are not used).

## Verify
`./Tools/build_app.sh --release && python3 Tools/test_e2e.py`; quick loops: `swift test --package-path App --disable-sandbox --filter Voice`
and `--filter ShotReviewAppTests`.
