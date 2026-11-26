import Foundation
@testable import ShotReviewCore
import Testing

// Voice notes: Duvan talks while the film plays; each phrase becomes a draft note pinned to the
// frames he was watching. These tests cover the parts with no microphone in them: the log of which
// frame was on screen when, the audio clock, splitting words into phrases, and placing a phrase.

// MARK: - Fixtures

/// Shot A is Blender frames 1–100 (film frames 0–99); shot B is 101–200 (film frames 100–199).
private func twoShotTimeline() -> (timeline: ShotTimelineMap, a: Shot, b: Shot) {
    let a = Shot(name: "A", order: 0, blendFile: "F.blend", scene: "Scene", frameStart: 1, frameEnd: 100)
    let b = Shot(name: "B", order: 1, blendFile: "F.blend", scene: "Scene", frameStart: 101, frameEnd: 200)
    return (ShotTimelineMap(shots: [a, b], frameRate: .film24), a, b)
}

/// A log of plain playback at 24 fps: film frame `first` is on screen at `startTime`.
private func playbackLog(from first: Int, through last: Int, startTime: TimeInterval) -> PlayheadLog {
    var log = PlayheadLog()
    for frame in first...last {
        log.record(filmFrame: frame, at: startTime + Double(frame - first) / 24.0)
    }
    return log
}

private func word(_ text: String, _ start: TimeInterval, _ end: TimeInterval) -> SpokenWord {
    SpokenWord(text: text, start: start, end: end)
}

// MARK: - Playhead Log

@Suite("Voice notes: playhead log")
struct PlayheadLogTests {
    @Test("A frame stays on screen until the next sample")
    func frameIsHeldUntilNextSample() {
        var log = PlayheadLog()
        log.record(filmFrame: 10, at: 1.0)
        log.record(filmFrame: 11, at: 1.5)
        #expect(log.filmFrame(at: 1.0) == 10)
        #expect(log.filmFrame(at: 1.49) == 10)
        #expect(log.filmFrame(at: 1.5) == 11)
        #expect(log.filmFrame(at: 99) == 11)
    }

    @Test("Before the first sample, the first frame counts; an empty log has no frame")
    func edges() {
        #expect(PlayheadLog().filmFrame(at: 5) == nil)
        var log = PlayheadLog()
        log.record(filmFrame: 42, at: 3.0)
        #expect(log.filmFrame(at: 1.0) == 42)
    }

    @Test("Repeats of the same frame and samples that go back in time are not stored")
    func ignoresRepeatsAndOldSamples() {
        var log = PlayheadLog()
        log.record(filmFrame: 5, at: 1.0)
        log.record(filmFrame: 5, at: 1.1)
        log.record(filmFrame: 6, at: 0.5)
        log.record(filmFrame: 7, at: 1.2)
        #expect(log.samples.map(\.filmFrame) == [5, 7])
    }

    @Test("The frames shown during a stretch of time, in order")
    func framesInAStretch() {
        let log = playbackLog(from: 0, through: 48, startTime: 10)
        // From 11.0 (frame 24) through 11.25 (frame 30).
        #expect(log.frames(from: 11.0, through: 11.25) == [24, 25, 26, 27, 28, 29, 30])
        #expect(PlayheadLog().frames(from: 0, through: 1).isEmpty)
    }

    @Test("Old samples can be dropped without losing the frame that is still on screen")
    func trimKeepsCurrentFrame() {
        var log = playbackLog(from: 0, through: 48, startTime: 10)
        log.removeSamples(before: 11.0)
        #expect(log.filmFrame(at: 11.0) == 24)
        #expect(log.samples.first?.filmFrame == 24)
    }
}

// MARK: - Audio Clock

@Suite("Voice notes: audio clock")
struct AudioClockMapTests {
    @Test("Audio time maps to the clock through the first buffer")
    func steadyCapture() {
        var map = AudioClockMap()
        #expect(map.clockTime(forAudioTime: 1) == nil)
        map.noteBuffer(audioStart: 0, clockStart: 100)
        map.noteBuffer(audioStart: 0.1, clockStart: 100.1)
        map.noteBuffer(audioStart: 0.2, clockStart: 100.21)
        #expect(map.anchorCount == 1)
        #expect(map.clockTime(forAudioTime: 2.0) == 102.0)
    }

    @Test("A hole in the audio (dropped buffers) starts a new stretch")
    func gapInCapture() throws {
        var map = AudioClockMap()
        map.noteBuffer(audioStart: 0, clockStart: 100)
        // Two seconds of audio never arrived: audio time 5 is clock time 107, not 105.
        map.noteBuffer(audioStart: 5.0, clockStart: 107.0)
        #expect(map.anchorCount == 2)
        #expect(map.clockTime(forAudioTime: 4.0) == 104.0)
        let after = try #require(map.clockTime(forAudioTime: 5.5))
        #expect(abs(after - 107.5) < 0.000_001)
    }
}

// MARK: - Phrases

@Suite("Voice notes: phrases")
struct VoicePhraseTests {
    @Test("A pause of a second starts a new phrase")
    func splitsOnPause() {
        let words = [
            word("Make", 0.0, 0.3), word("it", 0.35, 0.5), word("brighter", 0.55, 1.0),
            word("Slow", 2.1, 2.4), word("down", 2.45, 2.8),
        ]
        let phrases = VoicePhraseSplitter.phrases(from: words, gap: VoiceNoteTiming.phraseGap)
        #expect(phrases.map(\.text) == ["Make it brighter", "Slow down"])
        #expect(phrases[0].start == 0.0)
        #expect(phrases[0].end == 1.0)
        #expect(phrases[1].start == 2.1)
        #expect(phrases[1].end == 2.8)
    }

    @Test("A shorter pause keeps the phrase together")
    func keepsShortPauses() {
        let words = [word("too", 0, 0.2), word("dark", 1.1, 1.4)]
        #expect(VoicePhraseSplitter.phrases(from: words, gap: 1.0).map(\.text) == ["too dark"])
    }

    @Test("Words keep the recognizer's own spacing and punctuation")
    func joinsText() {
        let spaced = [word("Make", 0, 0.1), word(" the", 0.1, 0.2), word(" logo", 0.2, 0.3), word(" bigger", 0.3, 0.4), word(".", 0.4, 0.4)]
        #expect(VoicePhraseSplitter.phrases(from: spaced, gap: 1.0).map(\.text) == ["Make the logo bigger."])
        let bare = [word("wait,", 0, 0.1), word("go", 0.1, 0.2), word("back", 0.2, 0.3)]
        #expect(VoicePhraseSplitter.phrases(from: bare, gap: 1.0).map(\.text) == ["wait, go back"])
        let blank = [word("  ", 0, 0.1), word("ok", 0.1, 0.2), word("", 0.2, 0.3)]
        #expect(VoicePhraseSplitter.phrases(from: blank, gap: 1.0).map(\.text) == ["ok"])
    }

    @Test("A phrase is handed over once newer words show it has ended")
    func finishedByLaterWords() {
        var buffer = VoicePhraseAccumulator()
        buffer.ingest(words: [word("too", 0, 0.3), word("dark", 0.35, 0.8)], rangeStart: 0, rangeEnd: 0.8, isFinal: true)
        #expect(buffer.takeFinishedPhrases(now: 1.0).isEmpty)
        buffer.ingest(words: [word("next", 2.5, 2.9)], rangeStart: 2.5, rangeEnd: 2.9, isFinal: true)
        #expect(buffer.takeFinishedPhrases(now: 3.0).map(\.text) == ["too dark"])
        // Handed over once only; the newer words are still waiting.
        #expect(buffer.takeFinishedPhrases(now: 3.0).isEmpty)
        #expect(buffer.pendingPhrases.map(\.text) == ["next"])
    }

    @Test("Silence ends a phrase, after allowing for the recognizer running behind")
    func finishedBySilence() {
        var buffer = VoicePhraseAccumulator()
        buffer.ingest(words: [word("too", 0, 0.3), word("dark", 0.35, 0.8)], rangeStart: 0, rangeEnd: 0.8, isFinal: true)
        let needed = 0.8 + VoiceNoteTiming.phraseGap + VoiceNoteTiming.recognitionLag
        #expect(buffer.takeFinishedPhrases(now: needed - 0.1).isEmpty)
        #expect(buffer.takeFinishedPhrases(now: needed).map(\.text) == ["too dark"])
        #expect(buffer.pendingPhrases.isEmpty)
    }

    @Test("A phrase waits while words that are not final yet may still belong to it")
    func waitsForUnfinishedWords() {
        var buffer = VoicePhraseAccumulator()
        buffer.ingest(words: [word("too", 0, 0.3)], rangeStart: 0, rangeEnd: 0.3, isFinal: true)
        buffer.ingest(words: [word("dark", 0.4, 0.8)], rangeStart: 0.3, rangeEnd: 0.8, isFinal: false)
        #expect(buffer.takeFinishedPhrases(now: 60).isEmpty)
        #expect(buffer.pendingPhrases.map(\.text) == ["too dark"])
        // Unfinished words that start after a pause don't hold the phrase back.
        var later = VoicePhraseAccumulator()
        later.ingest(words: [word("too", 0, 0.3)], rangeStart: 0, rangeEnd: 0.3, isFinal: true)
        later.ingest(words: [word("next", 1.5, 1.8)], rangeStart: 1.5, rangeEnd: 1.8, isFinal: false)
        #expect(later.takeFinishedPhrases(now: 1.9).map(\.text) == ["too"])
    }

    @Test("A newer guess replaces the older one; final words replace guesses")
    func replacesGuesses() {
        var buffer = VoicePhraseAccumulator()
        buffer.ingest(words: [word("to", 0, 0.3)], rangeStart: 0, rangeEnd: 0.3, isFinal: false)
        buffer.ingest(words: [word("too", 0, 0.3), word("dart", 0.35, 0.8)], rangeStart: 0, rangeEnd: 0.8, isFinal: false)
        #expect(buffer.pendingPhrases.map(\.text) == ["too dart"])
        buffer.ingest(words: [word("too", 0, 0.3), word("dark", 0.35, 0.8)], rangeStart: 0, rangeEnd: 0.8, isFinal: true)
        #expect(buffer.pendingPhrases.map(\.text) == ["too dark"])
        #expect(buffer.lastWordEnd == 0.8)
    }

    @Test("Stopping hands over everything heard, final or not")
    func flush() {
        var buffer = VoicePhraseAccumulator()
        buffer.ingest(words: [word("too", 0, 0.3)], rangeStart: 0, rangeEnd: 0.3, isFinal: true)
        buffer.ingest(words: [word("dark", 0.4, 0.8)], rangeStart: 0.3, rangeEnd: 0.8, isFinal: false)
        buffer.ingest(words: [word("later", 3.0, 3.4)], rangeStart: 3.0, rangeEnd: 3.4, isFinal: false)
        #expect(buffer.flush().map(\.text) == ["too dark", "later"])
        #expect(buffer.pendingPhrases.isEmpty)
        #expect(buffer.flush().isEmpty)
    }
}

// MARK: - Placement

@Suite("Voice notes: placing a phrase on the film")
struct VoiceNotePlacementTests {
    @Test("Pinned half a second before the first word, with a range to where he stopped")
    func pinnedEarlierWithRange() throws {
        let (timeline, a, _) = twoShotTimeline()
        let log = playbackLog(from: 0, through: 99, startTime: 10)
        // Speaks from 12.0 (film frame 48) to 13.0 (film frame 72).
        let placement = try #require(VoiceNotePlacer.placement(
            phraseStart: 12.0, phraseEnd: 13.0, log: log, timeline: timeline, reactionDelay: 0.5
        ))
        #expect(placement.shotId == a.id)
        #expect(placement.filmFrame == 36)
        #expect(placement.blendFrame == 37)
        #expect(placement.rangeEnd == 73)
    }

    @Test("No reaction delay pins the note on the frame of the first word")
    func zeroDelay() throws {
        let (timeline, _, _) = twoShotTimeline()
        let log = playbackLog(from: 0, through: 99, startTime: 10)
        let placement = try #require(VoiceNotePlacer.placement(
            phraseStart: 12.0, phraseEnd: 13.0, log: log, timeline: timeline, reactionDelay: 0
        ))
        #expect(placement.filmFrame == 48)
    }

    @Test("The earlier pin never leaves the shot he was watching")
    func clampedAtShotStart() throws {
        let (timeline, _, b) = twoShotTimeline()
        let log = playbackLog(from: 0, through: 199, startTime: 10)
        // Film frame 104 is 4 frames into shot B; half a second earlier is still shot A.
        let start = 10 + 104.0 / 24.0
        let placement = try #require(VoiceNotePlacer.placement(
            phraseStart: start, phraseEnd: start + 0.5, log: log, timeline: timeline, reactionDelay: 0.5
        ))
        #expect(placement.shotId == b.id)
        #expect(placement.filmFrame == 100)
        #expect(placement.blendFrame == 101)
        #expect(placement.rangeEnd == 101 + 4 + 12)
    }

    @Test("A phrase that runs into the next shot stays in the shot where it started")
    func rangeClampedAtShotEnd() throws {
        let (timeline, a, _) = twoShotTimeline()
        let log = playbackLog(from: 0, through: 199, startTime: 10)
        let start = 10 + 90.0 / 24.0
        let end = 10 + 110.0 / 24.0
        let placement = try #require(VoiceNotePlacer.placement(
            phraseStart: start, phraseEnd: end, log: log, timeline: timeline, reactionDelay: 0
        ))
        #expect(placement.shotId == a.id)
        #expect(placement.blendFrame == 91)
        #expect(placement.rangeEnd == 100)
    }

    @Test("Talking over a paused frame gives a note on that frame, with no range")
    func pausedFrame() throws {
        let (timeline, _, _) = twoShotTimeline()
        // Plays to film frame 50 and stays there.
        let log = playbackLog(from: 0, through: 50, startTime: 10)
        let placement = try #require(VoiceNotePlacer.placement(
            phraseStart: 20, phraseEnd: 22, log: log, timeline: timeline, reactionDelay: 0.5
        ))
        #expect(placement.filmFrame == 50)
        #expect(placement.rangeEnd == nil)
    }

    @Test("Pausing mid-sentence ends the range on the paused frame")
    func pausedMidSentence() throws {
        let (timeline, _, _) = twoShotTimeline()
        let log = playbackLog(from: 0, through: 60, startTime: 10)
        // Starts at film frame 48, pauses on frame 60 (12.5) and keeps talking until 15.
        let placement = try #require(VoiceNotePlacer.placement(
            phraseStart: 12.0, phraseEnd: 15.0, log: log, timeline: timeline, reactionDelay: 0
        ))
        #expect(placement.filmFrame == 48)
        #expect(placement.rangeEnd == 61)
    }

    @Test("A jump just before speaking: the pin doesn't reach back across the jump")
    func jumpBeforeSpeaking() throws {
        let (timeline, a, _) = twoShotTimeline()
        // Plays 100…120, then jumps back to frame 30 at 15.0 and plays on.
        var log = playbackLog(from: 100, through: 120, startTime: 14.0)
        for frame in 30...60 {
            log.record(filmFrame: frame, at: 15.0 + Double(frame - 30) / 24.0)
        }
        // Speaks 0.25 s after the jump (film frame 36).
        let placement = try #require(VoiceNotePlacer.placement(
            phraseStart: 15.25, phraseEnd: 15.75, log: log, timeline: timeline, reactionDelay: 0.5
        ))
        #expect(placement.shotId == a.id)
        #expect(placement.filmFrame == 30)
        #expect(placement.rangeEnd == 30 + 1 + 18)
    }

    @Test("A jump mid-sentence ends the range where he was before the jump")
    func jumpMidSentence() throws {
        let (timeline, _, _) = twoShotTimeline()
        // Plays 20…32, then jumps to frame 80 and plays on.
        var log = playbackLog(from: 20, through: 32, startTime: 10)
        for frame in 80...95 {
            log.record(filmFrame: frame, at: 10.6 + Double(frame - 80) / 24.0)
        }
        let placement = try #require(VoiceNotePlacer.placement(
            phraseStart: 10.0, phraseEnd: 11.0, log: log, timeline: timeline, reactionDelay: 0
        ))
        #expect(placement.filmFrame == 20)
        #expect(placement.rangeEnd == 33)
    }

    @Test("Scrubbing back mid-sentence keeps the note where he started")
    func scrubBackMidSentence() throws {
        let (timeline, _, _) = twoShotTimeline()
        var log = playbackLog(from: 40, through: 52, startTime: 10)
        log.record(filmFrame: 10, at: 10.6)
        let placement = try #require(VoiceNotePlacer.placement(
            phraseStart: 10.0, phraseEnd: 11.0, log: log, timeline: timeline, reactionDelay: 0
        ))
        #expect(placement.filmFrame == 40)
        #expect(placement.rangeEnd == 53)
    }

    @Test("Nothing can be placed without a frame on screen or without shots")
    func nothingToPlaceOn() {
        let (timeline, _, _) = twoShotTimeline()
        #expect(VoiceNotePlacer.placement(
            phraseStart: 1, phraseEnd: 2, log: PlayheadLog(), timeline: timeline, reactionDelay: 0.5
        ) == nil)
        let empty = ShotTimelineMap(shots: [], frameRate: .film24)
        #expect(VoiceNotePlacer.placement(
            phraseStart: 1, phraseEnd: 2, log: playbackLog(from: 0, through: 10, startTime: 0),
            timeline: empty, reactionDelay: 0.5
        ) == nil)
    }

    @Test("The reaction delay setting stays between 0 and 2 seconds")
    func reactionDelayIsClamped() {
        #expect(VoiceNoteTiming.clampedReactionDelay(nil) == VoiceNoteTiming.defaultReactionDelay)
        #expect(VoiceNoteTiming.clampedReactionDelay(-1) == 0)
        #expect(VoiceNoteTiming.clampedReactionDelay(9) == 2)
        #expect(VoiceNoteTiming.clampedReactionDelay(0.3) == 0.3)
        #expect(VoiceNoteTiming.clampedReactionDelay(.nan) == VoiceNoteTiming.defaultReactionDelay)
    }
}

// MARK: - Hub: the voice mark and the reaction delay setting

private struct VoiceStubDetector: ShotDetecting {
    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo {
        DetectedFilmInfo(
            blendFile: blendPath,
            fps: 24,
            fpsBase: 1,
            resolutionWidth: 1920,
            resolutionHeight: 1080,
            strategy: "camera_markers",
            shots: [
                DetectedShot(name: "sh010", scene: "Scene", camera: "Cam_sh010", frameStart: 1, frameEnd: 48),
            ]
        )
    }
}

private func voiceHub(root: URL) async -> HubService {
    let hub = HubService(
        paths: AppPaths(appSupportDir: root.appendingPathComponent("AppSupport", isDirectory: true)),
        detector: VoiceStubDetector(),
        portRange: 0...0,
        trashItem: { try FileManager.default.removeItem(at: $0) }
    )
    await hub.loadStateWithoutHTTP(startRenderProcessing: false)
    return hub
}

private func voiceTempRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("shotreview-voice-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("Films"), withIntermediateDirectories: true)
    return root
}

@Suite("Voice notes: hub")
struct VoiceNotesHubTests {
    @Test("A voice note is an ordinary draft with a voice mark that survives a restart")
    func voiceMarkIsStored() async throws {
        let root = try voiceTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let blend = root.appendingPathComponent("Films/Voice.blend")
        try Data("BLEND".utf8).write(to: blend)

        let hub = await voiceHub(root: root)
        let film = try await hub.openFilm(at: blend.path, focusUI: false)
        let shot = try #require(film.shots.first)

        let spoken = try await hub.createNote(
            filmId: film.id, shotId: shot.id, blendFrame: 10, filmFrame: 9, rangeEnd: 22,
            text: "make the logo bigger", madeByVoice: true
        )
        let typed = try await hub.createNote(
            filmId: film.id, shotId: shot.id, blendFrame: 30, filmFrame: 29, text: "typed"
        )
        #expect(spoken.isVoiceNote)
        #expect(spoken.status == .draft)
        #expect(spoken.rangeEnd == 22)
        #expect(spoken.isAwaitingSend)
        #expect(spoken.canBeEdited)
        #expect(typed.madeByVoice == nil)

        // Editing the words keeps the mark; the note is still Duvan's own draft.
        let edited = try await hub.updateNote(
            filmId: film.id, noteId: spoken.id, request: UpdateNoteRequest(text: "make the logo a bit bigger")
        )
        #expect(edited.isVoiceNote)
        #expect(edited.text == "make the logo a bit bigger")

        let reloaded = await voiceHub(root: root)
        let notes = await reloaded.getNotes(filmId: film.id)
        let stored = try #require(notes.first { $0.id == spoken.id })
        #expect(stored.isVoiceNote)
        #expect(stored.imported != true)
        #expect(notes.first { $0.id == typed.id }?.isVoiceNote == false)
    }

    @Test("Notes saved before voice notes existed still load, without the mark")
    func oldNotesDecode() throws {
        let json = """
            {"id":"\(UUID().uuidString)","shotId":"\(UUID().uuidString)","blendFrame":5,"filmFrame":4,
             "text":"old","drawing":[],"status":"draft","madeOnRev":1,"replies":[],"createdAt":0}
            """
        let note = try JSONDecoder().decode(Note.self, from: Data(json.utf8))
        #expect(note.madeByVoice == nil)
        #expect(!note.isVoiceNote)
        // A note without the mark is written without it, so older builds read the same file.
        let encoded = String(decoding: try JSONEncoder().encode(note), as: UTF8.self)
        #expect(!encoded.contains("madeByVoice"))
    }

    @Test("The reaction delay defaults to half a second, is saved, and stays between 0 and 2 seconds")
    func reactionDelaySetting() async throws {
        let root = try voiceTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        // A settings file from before voice notes: everything else is kept.
        let old = #"{"blenderPath":"/tmp/Blender","defaultPreviewSettings":\#(String(decoding: try JSONEncoder().encode(PreviewSettings()), as: UTF8.self)),"previewPriority":"normal","finalPriority":"background"}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(old.utf8))
        #expect(decoded.blenderPath == "/tmp/Blender")
        #expect(decoded.voiceReactionDelay == nil)
        #expect(decoded.voiceNoteReactionDelay == VoiceNoteTiming.defaultReactionDelay)

        let hub = await voiceHub(root: root)
        #expect(await hub.getSettings().voiceNoteReactionDelay == 0.5)
        let updated = try await hub.updateSettings(PatchSettingsRequest(voiceReactionDelay: 0.8))
        #expect(updated.voiceNoteReactionDelay == 0.8)
        let tooLong = try await hub.updateSettings(PatchSettingsRequest(voiceReactionDelay: 30))
        #expect(tooLong.voiceNoteReactionDelay == 2)
        // Another setting changing leaves it alone.
        let other = try await hub.updateSettings(PatchSettingsRequest(previewPriority: .background))
        #expect(other.voiceNoteReactionDelay == 2)

        let reloaded = await voiceHub(root: root)
        #expect(await reloaded.getSettings().voiceNoteReactionDelay == 2)
    }
}

// MARK: - The Recognizer As It Really Behaves

/// Apple's recognizer, measured: a guess about every second with no time per word (it covers the
/// audio from the end of the last final words on), then final words with a time each about a
/// second after the sentence. The first guess comes 0.9–1.35 s after he starts talking.
@Suite("Voice notes: timing against the real recognizer")
struct VoiceRecognizerTimingTests {
    @Test("A guess dated later than the start of its stretch is still replaced by the next guess and by final words")
    func datedGuessesAreReplaced() {
        var buffer = VoicePhraseAccumulator()
        buffer.ingest(words: [word("too", 0, 0.3), word("dark.", 0.35, 0.8)], rangeStart: 0, rangeEnd: 0.9, isFinal: true)
        // He talks again at 3.4; the guess covers 0.9–4.1 and is dated 2.6 (the lag before 4.1).
        buffer.ingest(words: [word(" M", 2.6, 4.1)], rangeStart: 0.9, rangeEnd: 4.1, isFinal: false)
        buffer.ingest(words: [word(" Move the", 2.6, 5.0)], rangeStart: 0.9, rangeEnd: 5.0, isFinal: false)
        #expect(buffer.pendingPhrases.map(\.text) == ["too dark.", "Move the"])
        // The first phrase is over: the guess starts more than a phrase gap after it.
        #expect(buffer.takeFinishedPhrases(now: 5.0).map(\.text) == ["too dark."])

        buffer.ingest(
            words: [word(" Move", 3.4, 3.8), word(" the", 3.8, 3.9), word(" camera.", 3.9, 4.6)],
            rangeStart: 3.4, rangeEnd: 4.7, isFinal: true
        )
        #expect(buffer.pendingPhrases == [SpokenPhrase(text: "Move the camera.", start: 3.4, end: 4.6)])
    }

    @Test("Talking on within a second of a sentence keeps one note, however late the guess for it comes")
    func lateGuessDoesNotSplit() {
        var buffer = VoicePhraseAccumulator()
        buffer.ingest(words: [word("too", 0, 0.3), word("dark,", 0.35, 0.8)], rangeStart: 0, rangeEnd: 0.9, isFinal: true)
        // He went on at 1.7 (0.9 s later); the recognizer says so at 3.05, its slowest.
        let guessArrives = 1.7 + 1.35
        #expect(buffer.takeFinishedPhrases(now: guessArrives - 0.01).isEmpty)
        buffer.ingest(words: [word(" and", guessArrives - VoiceNoteTiming.recognitionLag, guessArrives)], rangeStart: 0.9, rangeEnd: guessArrives, isFinal: false)
        #expect(buffer.takeFinishedPhrases(now: 60).isEmpty)
        buffer.ingest(words: [word(" and", 1.7, 1.9), word(" flat.", 1.9, 2.4)], rangeStart: 1.7, rangeEnd: 2.5, isFinal: true)
        #expect(buffer.flush().map(\.text) == ["too dark, and flat."])
    }

    @Test("A guess the recognizer took back makes no note; one it was cut off on still does")
    func leftoverGuessAtTheEnd() {
        func heard() -> VoicePhraseAccumulator {
            var buffer = VoicePhraseAccumulator()
            buffer.ingest(words: [word("So", 7.8, 8.0), word(" look.", 8.0, 9.7)], rangeStart: 7.8, rangeEnd: 9.72, isFinal: true)
            // A noise after Pause that the recognizer first took for a word.
            buffer.ingest(words: [word(" like", 11.3, 12.8)], rangeStart: 9.72, rangeEnd: 12.8, isFinal: false)
            return buffer
        }
        var finished = heard()
        #expect(finished.flush(keepingGuesses: false).map(\.text) == ["So look."])
        #expect(finished.pendingPhrases.isEmpty)
        var cutOff = heard()
        #expect(cutOff.flush(keepingGuesses: true).map(\.text) == ["So look.", "like"])
    }

    @Test("After Pause in silence, listening stops once a word begun just before Pause would have shown up")
    func pauseTailInSilence() {
        let lag = VoiceNoteTiming.recognitionLag
        #expect(!VoiceNoteTiming.pauseTailIsOver(now: 100 + lag - 0.1, pausedAt: 100, lastHeardAt: 60))
        #expect(VoiceNoteTiming.pauseTailIsOver(now: 100 + lag, pausedAt: 100, lastHeardAt: 60))
    }

    @Test("After Pause mid-sentence, listening goes on while words keep coming, up to the limit")
    func pauseTailWhileTalking() {
        let quiet = VoiceNoteTiming.phraseGap + VoiceNoteTiming.recognitionLag
        // Still talking: the recognizer reported something a second ago.
        #expect(!VoiceNoteTiming.pauseTailIsOver(now: 105, pausedAt: 100, lastHeardAt: 104))
        // The last report is a phrase gap and the recognizer's lag old: he has stopped.
        #expect(!VoiceNoteTiming.pauseTailIsOver(now: 104 + quiet - 0.1, pausedAt: 100, lastHeardAt: 104))
        #expect(VoiceNoteTiming.pauseTailIsOver(now: 104 + quiet, pausedAt: 100, lastHeardAt: 104))
        // He never stops: the limit ends it.
        let limit = VoiceNoteTiming.pauseTailLimit
        #expect(!VoiceNoteTiming.pauseTailIsOver(now: 100 + limit - 0.1, pausedAt: 100, lastHeardAt: 100 + limit - 0.2))
        #expect(VoiceNoteTiming.pauseTailIsOver(now: 100 + limit, pausedAt: 100, lastHeardAt: 100 + limit - 0.1))
    }
}
