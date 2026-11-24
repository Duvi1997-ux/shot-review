import Foundation

// Voice notes: Duvan talks while the film plays, and each phrase becomes a draft note pinned to
// the frames he was watching. This file is the part with no microphone in it:
//
//   audio time of a word ──AudioClockMap──▶ clock time ──PlayheadLog──▶ film frame on screen
//   words ──VoicePhraseAccumulator──▶ phrases (split on a pause) ──VoiceNotePlacer──▶ shot, frame, range
//
// "Clock time" is any steady clock in seconds (the app uses the Mac's uptime clock); the playhead
// samples and the words only have to be on the same one.

/// The timing rules of voice notes.
public enum VoiceNoteTiming {
    /// Silence that ends a phrase. Each phrase becomes one note.
    public static let phraseGap: TimeInterval = 1.0
    /// How much earlier than the first word a note is pinned, to make up for reaction time
    /// (Duvan sees something, then starts talking). Changed in Settings.
    public static let defaultReactionDelay: TimeInterval = 0.5
    /// What Settings allows for the reaction delay.
    public static let reactionDelayRange: ClosedRange<TimeInterval> = 0...2
    /// How far behind the recognizer may run: silence only ends a phrase once this much extra
    /// time has passed, so a word that is still on its way doesn't land in a note of its own.
    /// Apple's recognizer reports a word 0.9–1.35 s after it began (measured), in steps of
    /// about a second. A guess has no time of its own, so it is also dated this much before the
    /// audio the recognizer had reached: the earliest he can have started saying it.
    public static let recognitionLag: TimeInterval = 1.5
    /// After Pause, listening goes on until a pause in speech (so a sentence can be finished),
    /// but never longer than this.
    public static let pauseTailLimit: TimeInterval = 8

    /// Whether listening can stop after Pause. `lastHeardAt` is when the recognizer last
    /// reported something new. It stops once a word begun just before Pause would have been
    /// reported (`recognitionLag`) and nothing new has come for a phrase gap on top of that,
    /// or at `pauseTailLimit` whatever is being said.
    public static func pauseTailIsOver(now: TimeInterval, pausedAt: TimeInterval, lastHeardAt: TimeInterval) -> Bool {
        if now - pausedAt >= pauseTailLimit { return true }
        return now - pausedAt >= recognitionLag && now - lastHeardAt >= phraseGap + recognitionLag
    }

    /// The stored setting made safe: the default when missing or not a number, else kept in range.
    public static func clampedReactionDelay(_ value: TimeInterval?) -> TimeInterval {
        guard let value, value.isFinite else { return defaultReactionDelay }
        return min(reactionDelayRange.upperBound, max(reactionDelayRange.lowerBound, value))
    }
}

// MARK: - Words & Phrases

/// One word (or token) from the recognizer, with when it was said in clock time.
public struct SpokenWord: Equatable, Sendable {
    public var text: String
    public var start: TimeInterval
    public var end: TimeInterval

    public init(text: String, start: TimeInterval, end: TimeInterval) {
        self.text = text
        self.start = start
        self.end = max(start, end)
    }
}

/// Words said without a pause between them: one note.
public struct SpokenPhrase: Equatable, Sendable {
    public var text: String
    public var start: TimeInterval
    public var end: TimeInterval

    public init(text: String, start: TimeInterval, end: TimeInterval) {
        self.text = text
        self.start = start
        self.end = end
    }
}

public enum VoicePhraseSplitter {
    /// Splits words into phrases wherever the silence between two words is `gap` or longer.
    /// Words that are only whitespace are dropped; a phrase with no text left is dropped too.
    public static func phrases(from words: [SpokenWord], gap: TimeInterval) -> [SpokenPhrase] {
        let spoken = words
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.start < $1.start }
        var groups: [[SpokenWord]] = []
        for word in spoken {
            if let last = groups.last?.last, word.start - last.end < gap {
                groups[groups.count - 1].append(word)
            } else {
                groups.append([word])
            }
        }
        return groups.compactMap { group in
            guard let first = group.first else { return nil }
            let text = joinedText(group)
            guard !text.isEmpty else { return nil }
            return SpokenPhrase(text: text, start: first.start, end: group.map(\.end).max() ?? first.end)
        }
    }

    /// Puts words back into a sentence. The recognizer's own spacing is kept when it sends some
    /// (" the", "."); words that come bare get one space between them.
    static func joinedText(_ words: [SpokenWord]) -> String {
        var text = ""
        for word in words {
            let piece = word.text
            guard let first = piece.unicodeScalars.first else { continue }
            let pieceBringsItsOwnGap = CharacterSet.whitespacesAndNewlines.contains(first)
                || closingPunctuation.contains(first)
            let textEndsWithGap = text.unicodeScalars.last.map(CharacterSet.whitespacesAndNewlines.contains) ?? true
            if !pieceBringsItsOwnGap && !textEndsWithGap {
                text += " "
            }
            text += piece
        }
        return text
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// Punctuation that sticks to the word before it.
    private static let closingPunctuation = CharacterSet(charactersIn: ".,!?;:)]}…%")
}

/// Collects the recognizer's words as they come in and hands over each phrase once it is over.
///
/// The recognizer sends guesses for the newest stretch of audio and replaces them with final
/// words later. A phrase is over when final words follow it after a pause, when guessed words
/// start after a pause, or when it has been silent long enough (`gap` + `lag`).
public struct VoicePhraseAccumulator: Sendable {
    public let gap: TimeInterval
    public let lag: TimeInterval
    /// Final words not handed over yet, in time order.
    private var finalWords: [SpokenWord] = []
    /// The recognizer's current guesses for audio that isn't final yet, in time order.
    private var guessedWords: [SpokenWord] = []

    public init(gap: TimeInterval = VoiceNoteTiming.phraseGap, lag: TimeInterval = VoiceNoteTiming.recognitionLag) {
        self.gap = gap
        self.lag = lag
    }

    /// Takes in one result from the recognizer: the words it heard between `rangeStart` and
    /// `rangeEnd`. A final result replaces every guess up to its end; a guess replaces the
    /// guesses from its start on.
    public mutating func ingest(words: [SpokenWord], rangeStart: TimeInterval, rangeEnd: TimeInterval, isFinal: Bool) {
        let tolerance = 0.000_5
        if isFinal {
            guessedWords.removeAll { $0.start < rangeEnd - tolerance }
            finalWords.append(contentsOf: words)
            finalWords.sort { $0.start < $1.start }
        } else {
            guessedWords.removeAll { $0.start >= rangeStart - tolerance }
            guessedWords.append(contentsOf: words)
            guessedWords.sort { $0.start < $1.start }
        }
    }

    /// When the last word heard so far ended (final or guessed).
    public var lastWordEnd: TimeInterval? {
        (finalWords + guessedWords).map(\.end).max()
    }

    /// Phrases still being said or waiting for their end: what the live markers show.
    public var pendingPhrases: [SpokenPhrase] {
        VoicePhraseSplitter.phrases(from: finalWords + guessedWords, gap: gap)
    }

    /// Removes and returns the phrases that can't grow any more. `now` is the current clock time.
    public mutating func takeFinishedPhrases(now: TimeInterval) -> [SpokenPhrase] {
        var groups = Self.groups(of: finalWords, gap: gap)
        guard let last = groups.last, let lastEnd = last.map(\.end).max() else { return [] }

        let lastIsFinished: Bool
        if let nextGuess = guessedWords.first {
            lastIsFinished = nextGuess.start - lastEnd >= gap
        } else {
            lastIsFinished = now - lastEnd >= gap + lag
        }
        if !lastIsFinished {
            groups.removeLast()
        }
        let finished = groups.flatMap { $0 }
        guard !finished.isEmpty else { return [] }
        finalWords.removeFirst(finished.count)
        return VoicePhraseSplitter.phrases(from: finished, gap: gap)
    }

    /// Listening stopped: removes and returns everything heard. Guesses still left count only when
    /// `keepingGuesses` is true (the recognizer was cut off before its last final words). After it
    /// has finished properly, a guess with no final words is one it took back (a cough, a noise).
    public mutating func flush(keepingGuesses: Bool = true) -> [SpokenPhrase] {
        if !keepingGuesses {
            guessedWords.removeAll()
        }
        let phrases = pendingPhrases
        finalWords.removeAll()
        guessedWords.removeAll()
        return phrases
    }

    /// Words in time order, cut wherever the silence is `gap` or longer (blank words included,
    /// so the count matches `finalWords`).
    private static func groups(of words: [SpokenWord], gap: TimeInterval) -> [[SpokenWord]] {
        var groups: [[SpokenWord]] = []
        for word in words {
            if let last = groups.last?.last, word.start - last.end < gap {
                groups[groups.count - 1].append(word)
            } else {
                groups.append([word])
            }
        }
        return groups
    }
}

// MARK: - Audio Clock

/// Turns the recognizer's audio time (seconds of audio it was given) into clock time.
///
/// The first audio buffer ties the two together. If buffers go missing later (the Mac was busy,
/// the microphone changed), audio time falls behind the clock; a buffer that arrives more than
/// `driftTolerance` off starts a new stretch, so words after the hole still map correctly.
public struct AudioClockMap: Equatable, Sendable {
    public static let driftTolerance: TimeInterval = 0.05

    private struct Anchor: Equatable, Sendable {
        var audioStart: TimeInterval
        var clockStart: TimeInterval
    }

    private var anchors: [Anchor] = []

    public init() {}

    /// Number of stretches of unbroken audio so far.
    public var anchorCount: Int { anchors.count }

    /// Call for every captured buffer: where it starts in audio time and when it was recorded.
    public mutating func noteBuffer(audioStart: TimeInterval, clockStart: TimeInterval) {
        guard let last = anchors.last else {
            anchors.append(Anchor(audioStart: audioStart, clockStart: clockStart))
            return
        }
        let expected = last.clockStart + (audioStart - last.audioStart)
        if abs(clockStart - expected) > Self.driftTolerance, audioStart > last.audioStart {
            anchors.append(Anchor(audioStart: audioStart, clockStart: clockStart))
        }
    }

    /// The clock time at which `audioTime` was recorded; nil before any audio arrived.
    public func clockTime(forAudioTime audioTime: TimeInterval) -> TimeInterval? {
        guard let first = anchors.first else { return nil }
        let anchor = anchors.last { $0.audioStart <= audioTime } ?? first
        return anchor.clockStart + (audioTime - anchor.audioStart)
    }
}

// MARK: - Playhead Log

/// Which film frame was on screen when, while listening. A frame counts as on screen from its
/// sample until the next one, so pauses need no samples and a jump is just the next sample.
public struct PlayheadLog: Equatable, Sendable {
    public struct Sample: Equatable, Sendable {
        public var time: TimeInterval
        public var filmFrame: Int
    }

    public private(set) var samples: [Sample] = []

    /// Absorbs rounding when a time is worked out two ways (`start + 0.5` vs. a sample's own time).
    private static let timeTolerance: TimeInterval = 0.000_001

    public init() {}

    /// Records that `filmFrame` is on screen at `time`. A repeat of the frame already on screen
    /// and a sample older than the last one are ignored.
    public mutating func record(filmFrame: Int, at time: TimeInterval) {
        if let last = samples.last {
            guard time >= last.time, filmFrame != last.filmFrame else { return }
        }
        samples.append(Sample(time: time, filmFrame: filmFrame))
    }

    /// The frame on screen at `time`. Before the first sample the first frame counts; nil when
    /// nothing was recorded.
    public func filmFrame(at time: TimeInterval) -> Int? {
        guard let first = samples.first else { return nil }
        guard let index = lastIndex(atOrBefore: time) else { return first.filmFrame }
        return samples[index].filmFrame
    }

    /// The frames shown from `start` through `end`, in order: the one on screen at `start`, then
    /// every change up to `end`.
    public func frames(from start: TimeInterval, through end: TimeInterval) -> [Int] {
        guard !samples.isEmpty, end + Self.timeTolerance >= start else { return [] }
        let firstIndex = lastIndex(atOrBefore: start) ?? 0
        guard let lastIndex = lastIndex(atOrBefore: end) else { return [samples[0].filmFrame] }
        return samples[firstIndex...max(firstIndex, lastIndex)].map(\.filmFrame)
    }

    /// Drops samples older than `time`, keeping the one that says which frame is on screen at `time`.
    public mutating func removeSamples(before time: TimeInterval) {
        guard let index = lastIndex(atOrBefore: time), index > 0 else { return }
        samples.removeFirst(index)
    }

    /// Index of the last sample taken at or before `time` (binary search); nil when all are later.
    private func lastIndex(atOrBefore time: TimeInterval) -> Int? {
        var low = 0
        var high = samples.count
        while low < high {
            let mid = (low + high) / 2
            if samples[mid].time <= time + Self.timeTolerance {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low > 0 ? low - 1 : nil
    }
}

// MARK: - Placement

/// Where a spoken phrase goes: the shot, the frame the note is pinned on, and the frame he
/// stopped talking on (nil when that is the same frame).
public struct VoiceNotePlacement: Equatable, Sendable {
    public var shotId: UUID
    /// The note's frame in the shot's own numbering (Blender frame, or video frame on a video).
    public var blendFrame: Int
    public var filmFrame: Int
    /// Last frame of the note's range, in the same numbering as `blendFrame`.
    public var rangeEnd: Int?

    public init(shotId: UUID, blendFrame: Int, filmFrame: Int, rangeEnd: Int?) {
        self.shotId = shotId
        self.blendFrame = blendFrame
        self.filmFrame = filmFrame
        self.rangeEnd = rangeEnd
    }
}

public enum VoiceNotePlacer {
    /// Places a phrase said from `phraseStart` to `phraseEnd` (clock time).
    ///
    /// - The note belongs to the shot on screen when he started talking.
    /// - It is pinned `reactionDelay` earlier, following the playhead back through plain playback
    ///   (or frame steps) only: never across a jump, and never before the start of the shot.
    /// - Its range ends on the last frame he reached by plain playback while talking: a pause
    ///   ends it on the paused frame, a jump or a scrub back ends it where he was, and playing
    ///   on into the next shot ends it on the shot's last frame.
    public static func placement(
        phraseStart: TimeInterval,
        phraseEnd: TimeInterval,
        log: PlayheadLog,
        timeline: ShotTimelineMap,
        reactionDelay: TimeInterval
    ) -> VoiceNotePlacement? {
        guard let startFrame = log.filmFrame(at: phraseStart),
              let startLocation = timeline.location(forFilmFrame: startFrame),
              let entry = timeline.entry(forShotId: startLocation.shotId)
        else { return nil }

        let step = jumpThreshold(for: timeline)

        // Walk back from the first word through unbroken playback, at most `reactionDelay` long.
        var pinned = startLocation.filmFrame
        let delay = max(0, reactionDelay)
        if delay > 0 {
            let before = log.frames(from: phraseStart - delay, through: phraseStart)
            for frame in before.dropLast().reversed() {
                guard frame <= pinned, pinned - frame <= step, frame >= entry.filmFrameStart else { break }
                pinned = frame
            }
        }

        // Walk forward from the first word through unbroken playback, inside the shot.
        var last = startLocation.filmFrame
        for frame in log.frames(from: phraseStart, through: max(phraseStart, phraseEnd)).dropFirst() {
            guard frame >= last, frame - last <= step else { break }
            if frame > entry.filmFrameEnd {
                last = entry.filmFrameEnd
                break
            }
            last = frame
        }

        guard let pinnedLocation = timeline.location(forFilmFrame: pinned) else { return nil }
        let endBlendFrame = timeline.location(forFilmFrame: last)?.blendFrame
        return VoiceNotePlacement(
            shotId: entry.shotId,
            blendFrame: pinnedLocation.blendFrame,
            filmFrame: pinnedLocation.filmFrame,
            rangeEnd: endBlendFrame.flatMap { $0 > pinnedLocation.blendFrame ? $0 : nil }
        )
    }

    /// A change of more than this many frames between two samples is a jump, not playback
    /// (a quarter of a second, so a short stutter still counts as playback).
    static func jumpThreshold(for timeline: ShotTimelineMap) -> Int {
        max(2, Int((timeline.frameRate.framesPerSecond / 4).rounded()))
    }
}
