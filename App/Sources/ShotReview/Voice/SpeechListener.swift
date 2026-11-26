@preconcurrency import AVFoundation
import CoreMedia
import Foundation
import os
import QuartzCore
import ShotReviewCore
import Speech

// The microphone and speech-to-text half of voice notes. Everything here runs on the Mac: Apple's
// on-device `SpeechAnalyzer`, no network recognition. The timing rules live in ShotReviewCore
// (`VoiceNoteSync.swift`); this file only captures audio, feeds the recognizer and reports the
// words it hears with the time each one was said.

/// Timings and counts only, never what was said. Watch it with
/// `log stream --level debug --predicate 'subsystem == "com.duvanprieto.shotreview"'`.
private let voiceLog = Logger(subsystem: "com.duvanprieto.shotreview", category: "voice")

/// A recording played to the recognizer in place of the microphone, for testing voice notes
/// without talking: start the app with `SHOTREVIEW_VOICE_TEST_AUDIO` set to an audio file. Each
/// listening session plays it from its start, in real time, and then hears silence. No
/// microphone is opened and no permission is asked for.
enum VoiceTestAudio {
    static let url: URL? = {
        guard let path = ProcessInfo.processInfo.environment["SHOTREVIEW_VOICE_TEST_AUDIO"], !path.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: path)
    }()
}

/// Words from one recognizer result, with times on the Mac's uptime clock (`CACurrentMediaTime`).
struct HeardWords: Sendable {
    var words: [SpokenWord]
    var rangeStart: TimeInterval
    var rangeEnd: TimeInterval
    var isFinal: Bool
}

enum SpeechListenerEvent: Sendable {
    case heard(HeardWords)
    /// Listening broke off (the microphone went away, the recognizer failed).
    case failed(String)
}

/// Why voice notes can't start. The text is what Duvan reads, so it says what to do next.
enum VoiceNotesProblem: LocalizedError, Equatable {
    case microphoneDenied
    case noMicrophone
    case languageNotSupported(String)
    case modelNotReady(String)
    case audioFailed(String)

    var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            "Shot Review isn't allowed to use the microphone. Allow it in System Settings > Privacy & Security > Microphone, then turn voice notes on again."
        case .noMicrophone:
            "No microphone was found. Connect one or pick an input in System Settings > Sound, then turn voice notes on again."
        case .languageNotSupported(let language):
            "On-device speech recognition isn't available for \(language) on this Mac."
        case .modelNotReady(let detail):
            "The speech model for voice notes couldn't be made ready. \(detail)"
        case .audioFailed(let detail):
            "The microphone couldn't be started. \(detail)"
        }
    }
}

// MARK: - Permissions

enum VoicePermissions {
    /// Asks for the microphone the first time; throws when it is off. Speech recognition needs
    /// no permission of its own: Apple's on-device recognizer (`SpeechAnalyzer`) runs without one.
    static func request() async throws(VoiceNotesProblem) {
        guard VoiceTestAudio.url == nil else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw .microphoneDenied }
        default:
            throw .microphoneDenied
        }
    }
}

// MARK: - Audio Feeder

/// Receives microphone buffers on the audio thread, converts them to the recognizer's format and
/// hands them on. It also keeps the map from the recognizer's audio time to the uptime clock.
private final class AudioFeeder: @unchecked Sendable {
    private let outputFormat: AVAudioFormat
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let lock = NSLock()
    /// Guarded by `lock`: the microphone's format can change in the middle of a session.
    private var converter: AVAudioConverter?
    /// Guarded by `lock`.
    private var clockMap = AudioClockMap()
    /// Frames handed to the recognizer so far. Guarded by `lock`.
    private var framesFed: Int64 = 0
    /// When the microphone's level was last written to the log. Guarded by `lock`.
    private var levelLoggedAt: TimeInterval = 0

    init(outputFormat: AVAudioFormat, continuation: AsyncStream<AnalyzerInput>.Continuation) {
        self.outputFormat = outputFormat
        self.continuation = continuation
    }

    /// Says what the buffers that follow look like: the microphone's format, and its new one
    /// after the microphone changed. False when that format can't be converted.
    func setInput(format: AVAudioFormat) -> Bool {
        guard let converter = AVAudioConverter(from: format, to: outputFormat) else { return false }
        lock.lock()
        self.converter = converter
        lock.unlock()
        return true
    }

    /// The tap block is made here, outside any actor, because the audio engine calls it on its
    /// own thread.
    func tapBlock() -> AVAudioNodeTapBlock {
        { [self] buffer, when in
            let recordedAt = when.isHostTimeValid
                ? AVAudioTime.seconds(forHostTime: when.hostTime)
                : CACurrentMediaTime() - Double(buffer.frameLength) / buffer.format.sampleRate
            feed(buffer, recordedAt: recordedAt)
        }
    }

    /// Hands one buffer to the recognizer. `clockStart` is when its first sample was recorded.
    func feed(_ buffer: AVAudioPCMBuffer, recordedAt clockStart: TimeInterval) {
        guard buffer.frameLength > 0 else { return }
        lock.lock()
        let converter = self.converter
        lock.unlock()
        // A buffer in another format is one from before the microphone changed.
        guard let converter, converter.inputFormat == buffer.format,
              let converted = convert(buffer, with: converter)
        else { return }

        lock.lock()
        let isFirst = framesFed == 0
        let logsLevel = isFirst || clockStart - levelLoggedAt >= 2
        if logsLevel {
            levelLoggedAt = clockStart
        }
        clockMap.noteBuffer(audioStart: Double(framesFed) / outputFormat.sampleRate, clockStart: clockStart)
        framesFed += Int64(converted.frameLength)
        lock.unlock()
        continuation.yield(AnalyzerInput(buffer: converted))

        if isFirst {
            voiceLog.info("first audio: \(buffer.format.sampleRate, privacy: .public) Hz, \(buffer.frameLength, privacy: .public) frames")
        }
        if logsLevel {
            voiceLog.debug("audio level \(Self.level(of: buffer), privacy: .public) dB")
        }
    }

    /// Loudness of a buffer in dB (0 is full scale), for the log: tells a silent or muted
    /// microphone from one that hears something.
    private static func level(of buffer: AVAudioPCMBuffer) -> Int {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) {
            sum += samples[index] * samples[index]
        }
        let rms = (sum / Float(buffer.frameLength)).squareRoot()
        return Int((20 * log10(max(rms, 0.000_01))).rounded())
    }

    private func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }

        // The converter asks for input until it has enough; this buffer is all there is right now.
        let handedOver = HandedOverFlag()
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            if handedOver.value {
                inputStatus.pointee = .noDataNow
                return nil
            }
            handedOver.value = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, conversionError == nil, output.frameLength > 0 else { return nil }
        return output
    }

    /// The uptime-clock time at which `audioTime` (seconds of audio the recognizer was given) was recorded.
    func clockTime(forAudioTime audioTime: TimeInterval) -> TimeInterval? {
        lock.withLock { clockMap.clockTime(forAudioTime: audioTime) }
    }

    func finish() {
        continuation.finish()
    }

    /// Plays a recording as if it were the microphone (`VoiceTestAudio`): in real time, then
    /// silence until the task is cancelled.
    func play(_ url: URL) async {
        guard let file = try? AVAudioFile(forReading: url), setInput(format: file.processingFormat) else {
            voiceLog.error("test audio can't be read: \(url.path, privacy: .public)")
            return
        }
        let format = file.processingFormat
        let chunk = AVAudioFrameCount(format.sampleRate / 10)
        let startedAt = CACurrentMediaTime()
        var played: TimeInterval = 0
        while !Task.isCancelled {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return }
            if file.framePosition < file.length {
                try? file.read(into: buffer, frameCount: chunk)
            }
            if buffer.frameLength == 0 {
                buffer.frameLength = chunk
                for channel in 0..<Int(format.channelCount) {
                    buffer.floatChannelData?[channel].update(repeating: 0, count: Int(chunk))
                }
            }
            let chunkStart = played
            played += Double(buffer.frameLength) / format.sampleRate
            // A microphone hands a buffer over once its last sample has been recorded.
            let wait = startedAt + played - CACurrentMediaTime()
            if wait > 0 {
                try? await Task.sleep(for: .seconds(wait))
            }
            guard !Task.isCancelled else { return }
            feed(buffer, recordedAt: startedAt + chunkStart)
        }
    }

    private final class HandedOverFlag {
        var value = false
    }
}

// MARK: - Listener

/// One microphone and one recognizer. `start` begins listening and returns the words as they are
/// heard; `stop` ends it and waits for the last words. Calls must not overlap: the voice note
/// controller runs them one after another.
actor SpeechListener {
    private enum Recognizer {
        case speech(SpeechTranscriber)
        case dictation(DictationTranscriber)

        var module: any SpeechModule {
            switch self {
            case .speech(let transcriber): transcriber
            case .dictation(let transcriber): transcriber
            }
        }

        /// The longest this recognizer takes to show a first guess after he starts talking
        /// (measured on an M-series Mac: 0.9–1.35 s for the transcriber, 0.2–0.6 s for dictation).
        var guessDelay: TimeInterval {
            switch self {
            case .speech: VoiceNoteTiming.recognitionLag
            case .dictation: 0.6
            }
        }
    }

    private static let analyzerOptions = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering)
    /// How long `stop` waits for the recognizer's last words before giving up on them.
    private static let finalizeTimeout: Duration = .seconds(4)
    /// The microphone may change this often in one session (a Bluetooth headset switching to its
    /// microphone mode counts once or twice) before listening gives up.
    private static let maxMicrophoneRestarts = 5

    /// Made new for every time the microphone is opened: an engine that outlives a change of
    /// input device keeps the old device's format, and a tap in a stale format crashes.
    private var engine: AVAudioEngine?
    private var configurationObserver: NSObjectProtocol?
    private var microphoneRestarts = 0
    private var testPlayback: Task<Void, Never>?
    private var analyzer: SpeechAnalyzer?
    private var feeder: AudioFeeder?
    private var resultsTask: Task<Void, Never>?
    private var eventContinuation: AsyncStream<SpeechListenerEvent>.Continuation?
    private var isRunning = false
    private var finalizeTimedOut = false

    /// The language voice notes listen for: the Mac's first preferred language.
    static var preferredLocale: Locale {
        Locale(identifier: Locale.preferredLanguages.first ?? "en-US")
    }

    /// Downloads the speech model if it is missing and loads it, so the first Play doesn't wait.
    func prepare(locale: Locale) async throws(VoiceNotesProblem) {
        let recognizer = try await Self.makeRecognizer(for: locale)
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [recognizer.module]) {
                voiceLog.info("downloading the speech model")
                try await request.downloadAndInstall()
            }
            let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [recognizer.module])
            let warmUp = SpeechAnalyzer(modules: [recognizer.module], options: Self.analyzerOptions)
            try await warmUp.prepareToAnalyze(in: format)
            await warmUp.cancelAndFinishNow()
        } catch {
            voiceLog.error("speech model not ready: \(error.localizedDescription, privacy: .public)")
            throw .modelNotReady(error.localizedDescription)
        }
    }

    /// Opens the microphone and starts recognizing. The stream ends when listening has stopped
    /// and every word has been reported.
    func start(locale: Locale) async throws(VoiceNotesProblem) -> AsyncStream<SpeechListenerEvent> {
        if isRunning {
            await stop()
        }
        let recognizer = try await Self.makeRecognizer(for: locale)
        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [recognizer.module]) else {
            throw .modelNotReady("No audio format is available for it.")
        }

        let (inputs, inputContinuation) = AsyncStream<AnalyzerInput>.makeStream()
        let (events, eventContinuation) = AsyncStream<SpeechListenerEvent>.makeStream()
        let feeder = AudioFeeder(outputFormat: analyzerFormat, continuation: inputContinuation)
        let analyzer = SpeechAnalyzer(modules: [recognizer.module], options: Self.analyzerOptions)

        // Results are read from the start so none is missed; the microphone opens before the
        // recognizer is running, and its first buffers wait in the stream.
        let resultsTask = Task.detached(priority: .userInitiated) {
            await Self.pumpResults(of: recognizer, feeder: feeder, into: eventContinuation)
        }

        microphoneRestarts = 0
        if let testAudio = VoiceTestAudio.url {
            voiceLog.info("listening to test audio instead of the microphone")
            testPlayback = Task.detached(priority: .userInitiated) {
                await feeder.play(testAudio)
            }
        } else {
            do throws(VoiceNotesProblem) {
                try openMicrophone(into: feeder)
            } catch {
                feeder.finish()
                resultsTask.cancel()
                eventContinuation.finish()
                throw error
            }
        }

        do {
            try await analyzer.start(inputSequence: inputs)
        } catch {
            voiceLog.error("recognizer didn't start: \(error.localizedDescription, privacy: .public)")
            closeMicrophone()
            feeder.finish()
            resultsTask.cancel()
            eventContinuation.finish()
            throw .modelNotReady(error.localizedDescription)
        }

        self.analyzer = analyzer
        self.feeder = feeder
        self.resultsTask = resultsTask
        self.eventContinuation = eventContinuation
        isRunning = true
        return events
    }

    /// Closes the microphone, lets the recognizer finish the audio it has, and ends the stream
    /// once its last words are out. False when the recognizer had to be cut off before it was
    /// done: its last guesses then never got their final words.
    @discardableResult
    func stop() async -> Bool {
        guard isRunning else { return true }
        isRunning = false
        closeMicrophone()
        feeder?.finish()

        finalizeTimedOut = false
        if let analyzer {
            let watchdog = Task {
                try? await Task.sleep(for: Self.finalizeTimeout)
                guard !Task.isCancelled else { return }
                voiceLog.error("the recognizer's last words took too long; giving up on them")
                finalizeTimedOut = true
                await analyzer.cancelAndFinishNow()
            }
            do {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            } catch {
                finalizeTimedOut = true
            }
            watchdog.cancel()
        }
        await resultsTask?.value
        voiceLog.info("listening stopped")

        eventContinuation?.finish()
        analyzer = nil
        feeder = nil
        resultsTask = nil
        eventContinuation = nil
        return !finalizeTimedOut
    }

    // MARK: Microphone

    private func openMicrophone(into feeder: AudioFeeder) throws(VoiceNotesProblem) {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw .noMicrophone
        }
        guard feeder.setInput(format: inputFormat) else {
            throw .audioFailed("Its audio format isn't supported.")
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat, block: feeder.tapBlock())
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            voiceLog.error("microphone didn't start: \(error.localizedDescription, privacy: .public)")
            throw .audioFailed(error.localizedDescription)
        }
        voiceLog.info("microphone open: \(inputFormat.sampleRate, privacy: .public) Hz, \(inputFormat.channelCount, privacy: .public) ch")

        // The input device or its format changed (headphones connected, a Bluetooth headset
        // switching to its microphone mode): the engine has stopped itself.
        let engineId = ObjectIdentifier(engine)
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            Task { await self?.microphoneChanged(engineId) }
        }
        self.engine = engine
    }

    private func closeMicrophone() {
        testPlayback?.cancel()
        testPlayback = nil
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        configurationObserver = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
    }

    /// Opens the microphone again after it changed and carries on in the same session; the
    /// audio clock map takes care of the hole. Listening only fails when that doesn't work.
    private func microphoneChanged(_ engineId: ObjectIdentifier) async {
        guard isRunning, let feeder, let engine, ObjectIdentifier(engine) == engineId else { return }
        closeMicrophone()
        microphoneRestarts += 1
        voiceLog.info("microphone changed; opening it again (\(self.microphoneRestarts, privacy: .public))")

        var problem = VoiceNotesProblem.noMicrophone
        if microphoneRestarts <= Self.maxMicrophoneRestarts {
            // A new device can take a moment before it reports its format.
            for attempt in 0..<4 {
                if attempt > 0 {
                    try? await Task.sleep(for: .milliseconds(300))
                    guard isRunning, self.feeder === feeder, self.engine == nil else { return }
                }
                do throws(VoiceNotesProblem) {
                    try openMicrophone(into: feeder)
                    return
                } catch {
                    problem = error
                }
            }
        }
        voiceLog.error("microphone couldn't be opened again")
        let reason = problem == .noMicrophone ? "" : " \(problem.localizedDescription)"
        eventContinuation?.yield(.failed(
            "The microphone changed and couldn't be opened again, so listening stopped.\(reason) Press Play to listen again."
        ))
    }

    // MARK: Recognizer

    /// Apple's newer transcriber when it has the language, else the dictation one (more languages);
    /// English when the Mac's language has neither.
    private static func makeRecognizer(for locale: Locale) async throws(VoiceNotesProblem) -> Recognizer {
        for candidate in [locale, Locale(identifier: "en-US")] {
            if SpeechTranscriber.isAvailable, let supported = await SpeechTranscriber.supportedLocale(equivalentTo: candidate) {
                // `.fastResults`: guesses about every second and final words about a second
                // after a sentence. Without it the recognizer works in 4-second pieces and
                // everything arrives 2–4 s late.
                return .speech(SpeechTranscriber(
                    locale: supported,
                    transcriptionOptions: [],
                    reportingOptions: [.volatileResults, .fastResults],
                    attributeOptions: [.audioTimeRange]
                ))
            }
            if let supported = await DictationTranscriber.supportedLocale(equivalentTo: candidate) {
                // `.frequentFinalization`: without it, final words (the only ones with a time
                // each) come once, when listening stops.
                return .dictation(DictationTranscriber(
                    locale: supported,
                    contentHints: [],
                    transcriptionOptions: [.punctuation],
                    reportingOptions: [.volatileResults, .frequentFinalization],
                    attributeOptions: [.audioTimeRange]
                ))
            }
        }
        let name = Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
        throw .languageNotSupported(name)
    }

    private static func pumpResults(
        of recognizer: Recognizer,
        feeder: AudioFeeder,
        into events: AsyncStream<SpeechListenerEvent>.Continuation
    ) async {
        var guesses = GuessDating(delay: recognizer.guessDelay)
        func report(text: AttributedString, range: CMTimeRange, isFinal: Bool) {
            guard let heard = heardWords(text: text, range: range, isFinal: isFinal, feeder: feeder, guesses: &guesses) else {
                return
            }
            voiceLog.debug("\(isFinal ? "final" : "guess", privacy: .public): \(heard.words.count, privacy: .public) piece(s), audio \(range.start.seconds, privacy: .public)–\(range.end.seconds, privacy: .public) s")
            events.yield(.heard(heard))
        }
        do {
            switch recognizer {
            case .speech(let transcriber):
                for try await result in transcriber.results {
                    report(text: result.text, range: result.range, isFinal: result.isFinal)
                }
            case .dictation(let transcriber):
                for try await result in transcriber.results {
                    report(text: result.text, range: result.range, isFinal: result.isFinal)
                }
            }
        } catch is CancellationError {
            // Stopped on purpose.
        } catch {
            voiceLog.error("recognizer failed: \(error.localizedDescription, privacy: .public)")
            events.yield(.failed("Speech recognition stopped: \(error.localizedDescription)"))
        }
    }

    /// Works out when the words of a guess were said. The recognizer gives a guess no time per
    /// word, only the stretch of audio it covers, and that stretch begins where the last final
    /// words ended: after a silence, long before he spoke. So the first time a stretch has words
    /// in it, he is taken to have started `delay` before the audio the recognizer had reached:
    /// the earliest he can have, so a guess never looks like a new phrase when it may not be one.
    /// Final words replace the guess with their real times.
    private struct GuessDating {
        let delay: TimeInterval
        private var stretchStart: TimeInterval?
        private var spokenFrom: TimeInterval = 0

        init(delay: TimeInterval) {
            self.delay = delay
        }

        /// Audio time at which the words of the guess covering `start`…`end` began.
        mutating func spokenStart(ofStretchFrom start: TimeInterval, to end: TimeInterval) -> TimeInterval {
            if let stretchStart, abs(stretchStart - start) < 0.01 {
                return spokenFrom
            }
            stretchStart = start
            spokenFrom = min(end, max(start, end - delay))
            return spokenFrom
        }
    }

    /// Turns a result into words with times on the uptime clock. A final result has a time for
    /// each word; a piece the recognizer gave none takes the end of the word before it, and when
    /// none has a time the whole result is one word. A guess is always one piece (`GuessDating`).
    private static func heardWords(
        text: AttributedString,
        range: CMTimeRange,
        isFinal: Bool,
        feeder: AudioFeeder,
        guesses: inout GuessDating
    ) -> HeardWords? {
        guard range.start.isNumeric, range.end.isNumeric,
              let rangeStart = feeder.clockTime(forAudioTime: range.start.seconds),
              let rangeEnd = feeder.clockTime(forAudioTime: range.end.seconds)
        else { return nil }
        let whole = String(text.characters)

        guard isFinal else {
            guard !whole.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return HeardWords(words: [], rangeStart: rangeStart, rangeEnd: rangeEnd, isFinal: false)
            }
            let spokenFrom = guesses.spokenStart(ofStretchFrom: range.start.seconds, to: range.end.seconds)
            let start = feeder.clockTime(forAudioTime: spokenFrom) ?? rangeStart
            return HeardWords(
                words: [SpokenWord(text: whole, start: start, end: rangeEnd)],
                rangeStart: rangeStart, rangeEnd: rangeEnd, isFinal: false
            )
        }

        var words: [SpokenWord] = []
        var anyTimed = false
        for run in text.runs {
            let piece = String(text[run.range].characters)
            guard !piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if let timeRange = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self],
               timeRange.start.isNumeric, timeRange.end.isNumeric,
               let start = feeder.clockTime(forAudioTime: timeRange.start.seconds),
               let end = feeder.clockTime(forAudioTime: timeRange.end.seconds) {
                anyTimed = true
                words.append(SpokenWord(text: piece, start: start, end: end))
            } else {
                let previousEnd = words.last?.end ?? rangeStart
                words.append(SpokenWord(text: piece, start: previousEnd, end: previousEnd))
            }
        }
        if !anyTimed, !words.isEmpty {
            words = [SpokenWord(text: whole, start: rangeStart, end: rangeEnd)]
        }
        return HeardWords(words: words, rangeStart: rangeStart, rangeEnd: rangeEnd, isFinal: true)
    }
}
