import Foundation
import Observation
import QuartzCore
import ShotReviewCore

/// Voice notes while playing: with the mic button on, Play also starts listening and Pause stops
/// it. What Duvan says is split into phrases, and each phrase is handed over as a note pinned to
/// the frames he was watching (`onPhrase`); the view model saves it as an ordinary draft.
///
/// The rules (which frame, where a phrase ends) are in ShotReviewCore's `VoiceNoteSync.swift`;
/// the microphone and recognizer are in `SpeechListener`. This class only connects them to the
/// player: it keeps the log of which frame was on screen when, and runs one listening session
/// from Play until the end of the sentence after Pause.
@MainActor
@Observable
final class VoiceNoteController {
    enum Phase: Equatable {
        /// The mic button is off.
        case off
        /// Asking for permission or loading the speech model.
        case preparing
        /// On, waiting for Play.
        case ready
        /// The film is playing and the microphone is open.
        case listening
        /// Paused: still listening until Duvan stops talking, so a sentence can be finished.
        case finishing
    }

    private(set) var phase: Phase = .off
    /// What is being said right now, shown over the picture.
    private(set) var liveCaption: String?
    /// Film frames of the phrases still being said: provisional markers on the timeline.
    private(set) var liveMarkerFilmFrames: [Int] = []

    var isOn: Bool { phase != .off }
    var isHearing: Bool { phase == .listening || phase == .finishing }

    /// The reaction delay from Settings, read when a phrase is placed.
    @ObservationIgnored var reactionDelay: () -> TimeInterval = { VoiceNoteTiming.defaultReactionDelay }
    /// A phrase is over: where it goes, what was said, and on which film.
    @ObservationIgnored var onPhrase: ((VoiceNotePlacement, String, UUID) -> Void)?
    /// Voice notes had to stop or couldn't start; the text says why and what to do.
    @ObservationIgnored var onProblem: ((String) -> Void)?

    /// One stretch of listening, from Play until the end of the sentence after Pause.
    private final class Session {
        let filmId: UUID
        var timeline: ShotTimelineMap
        var log = PlayheadLog()
        var words = VoicePhraseAccumulator()
        /// When Pause was pressed; nil while playing.
        var pausedAt: TimeInterval?
        /// The last time a new word was heard.
        var lastHeardAt: TimeInterval
        var eventsTask: Task<Void, Never>?
        var ticker: Task<Void, Never>?

        init(filmId: UUID, timeline: ShotTimelineMap, startedAt: TimeInterval) {
            self.filmId = filmId
            self.timeline = timeline
            self.lastHeardAt = startedAt
        }
    }

    @ObservationIgnored private let player: PlayerController
    @ObservationIgnored private let listener = SpeechListener()
    @ObservationIgnored private var session: Session?
    /// Calls to the listener run one after another (it must never start while it is stopping).
    @ObservationIgnored private var listenerQueue: Task<Void, Never>?
    /// Counts turn-ons, so a slow permission prompt from an earlier one can't switch things on later.
    @ObservationIgnored private var turnOnCount = 0

    /// How often silence and the end of the sentence after Pause are checked.
    private static let tickInterval: Duration = .milliseconds(200)
    /// Playhead samples older than this (and older than any word still waiting) are dropped.
    private static let logKeepSeconds: TimeInterval = 30

    init(player: PlayerController) {
        self.player = player
        player.onPlayingChanged = { [weak self] isPlaying in
            self?.playbackChanged(isPlaying: isPlaying)
        }
        player.onFrameShown = { [weak self] filmFrame in
            self?.session?.log.record(filmFrame: filmFrame, at: CACurrentMediaTime())
        }
    }

    // MARK: - On / Off

    func toggle() {
        if isOn {
            turnOff()
        } else {
            turnOn()
        }
    }

    func turnOn() {
        guard phase == .off else { return }
        phase = .preparing
        turnOnCount += 1
        let attempt = turnOnCount
        let locale = SpeechListener.preferredLocale
        enqueue { [weak self, listener] in
            do {
                try await VoicePermissions.request()
                try await listener.prepare(locale: locale)
            } catch {
                guard let self, self.turnOnCount == attempt, self.phase == .preparing else { return }
                self.phase = .off
                self.onProblem?(error.localizedDescription)
                return
            }
            guard let self, self.turnOnCount == attempt, self.phase == .preparing else { return }
            self.phase = .ready
            if self.player.isPlaying {
                self.startListening()
            }
        }
    }

    func turnOff() {
        guard phase != .off else { return }
        phase = .off
        if let session {
            end(session)
        }
    }

    /// Another film was selected (or the film went away): what was said belongs to the old one.
    func filmChanged() {
        if let session, session.filmId != player.filmId {
            end(session)
        }
    }

    // MARK: - Following Playback

    private func playbackChanged(isPlaying: Bool) {
        switch (phase, isPlaying) {
        case (.ready, true):
            startListening()
        case (.finishing, true):
            // Play again before the sentence ended: carry on in the same session.
            session?.pausedAt = nil
            phase = .listening
        case (.listening, false):
            session?.pausedAt = CACurrentMediaTime()
            phase = .finishing
        default:
            break
        }
    }

    private func startListening() {
        guard phase == .ready, session == nil, let filmId = player.filmId, player.totalFrames > 0 else { return }
        let now = CACurrentMediaTime()
        let session = Session(filmId: filmId, timeline: player.timeline, startedAt: now)
        session.log.record(filmFrame: player.displayedFilmFrameNow, at: now)
        self.session = session
        phase = .listening

        let locale = SpeechListener.preferredLocale
        enqueue { [weak self, listener] in
            guard let self, self.session === session else { return }
            do {
                let events = try await listener.start(locale: locale)
                session.eventsTask = Task { [weak self] in
                    for await event in events {
                        self?.handle(event, in: session)
                    }
                }
            } catch {
                self.onProblem?(error.localizedDescription)
                self.phase = .off
                self.end(session)
            }
        }
        session.ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.tickInterval)
                guard !Task.isCancelled else { return }
                self?.tick(session)
            }
        }
    }

    // MARK: - Words In, Notes Out

    private func handle(_ event: SpeechListenerEvent, in session: Session) {
        switch event {
        case .heard(let heard):
            let now = CACurrentMediaTime()
            let endBefore = session.words.lastWordEnd
            session.words.ingest(
                words: heard.words, rangeStart: heard.rangeStart, rangeEnd: heard.rangeEnd, isFinal: heard.isFinal
            )
            if let endNow = session.words.lastWordEnd, endNow > (endBefore ?? -.infinity) {
                session.lastHeardAt = now
            }
            deliver(session.words.takeFinishedPhrases(now: now), from: session)
            refreshLive(for: session)
        case .failed(let message):
            guard self.session === session else { return }
            onProblem?(message)
            end(session)
        }
    }

    private func tick(_ session: Session) {
        guard self.session === session else { return }
        let now = CACurrentMediaTime()
        if player.filmId == session.filmId {
            session.timeline = player.timeline
        }
        deliver(session.words.takeFinishedPhrases(now: now), from: session)
        refreshLive(for: session)

        // Keep only the stretch of the log a word still waiting could need.
        let earliestWaiting = session.words.pendingPhrases.first?.start ?? now
        session.log.removeSamples(
            before: min(earliestWaiting - VoiceNoteTiming.reactionDelayRange.upperBound, now) - Self.logKeepSeconds
        )

        // After Pause: stop once he has stopped talking, or after the limit.
        if phase == .finishing, let pausedAt = session.pausedAt,
           VoiceNoteTiming.pauseTailIsOver(now: now, pausedAt: pausedAt, lastHeardAt: session.lastHeardAt) {
            end(session)
        }
    }

    private func deliver(_ phrases: [SpokenPhrase], from session: Session) {
        for phrase in phrases {
            guard let placement = placement(for: phrase, in: session) else { continue }
            onPhrase?(placement, phrase.text, session.filmId)
        }
    }

    private func placement(for phrase: SpokenPhrase, in session: Session) -> VoiceNotePlacement? {
        VoiceNotePlacer.placement(
            phraseStart: phrase.start,
            phraseEnd: phrase.end,
            log: session.log,
            timeline: session.timeline,
            reactionDelay: reactionDelay()
        )
    }

    private func refreshLive(for session: Session) {
        guard self.session === session else { return }
        let pending = session.words.pendingPhrases
        let caption = pending.last?.text
        if caption != liveCaption {
            liveCaption = caption
        }
        let frames = pending.compactMap { placement(for: $0, in: session)?.filmFrame }
        if frames != liveMarkerFilmFrames {
            liveMarkerFilmFrames = frames
        }
    }

    // MARK: - Ending a Session

    /// Closes the microphone and, once the recognizer's last words are in, turns everything
    /// heard into notes. A new session can start right away; it waits its turn for the microphone.
    private func end(_ session: Session) {
        guard self.session === session else { return }
        self.session = nil
        session.ticker?.cancel()
        if phase != .off {
            phase = .ready
        }
        enqueue { [weak self, listener] in
            let recognizerFinished = await listener.stop()
            await session.eventsTask?.value
            guard let self else { return }
            // A guess left over after the recognizer finished is one it took back: no note for it.
            self.deliver(session.words.flush(keepingGuesses: !recognizerFinished), from: session)
            if self.session == nil {
                self.liveCaption = nil
                self.liveMarkerFilmFrames = []
            }
            // Play was pressed again while the last words were coming in.
            if self.phase == .ready, self.player.isPlaying {
                self.startListening()
            }
        }
    }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = listenerQueue
        listenerQueue = Task {
            await previous?.value
            await operation()
        }
    }
}
