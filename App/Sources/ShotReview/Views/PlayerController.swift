import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import Observation
import ShotReviewCore

@MainActor
@Observable
final class PlayerController {
    let player = AVPlayer()

    private(set) var filmId: UUID?
    private(set) var timeline: ShotTimelineMap = ShotTimelineMap(shots: [], frameRate: .ntsc23976) {
        didSet { updateCurrentShotId() }
    }
    private(set) var isLoadingComposition: Bool = false
    private(set) var compositionError: String?

    var playbackMode: PlaybackMode = .preview
    private(set) var currentFilmFrame: Int = 0 {
        didSet {
            updateCurrentShotId()
            // While playing, the periodic observer reports the frame on screen (see there).
            if !isPlaying {
                onFrameShown?(currentFilmFrame)
            }
        }
    }
    /// The shot under the playhead. Stored (not derived from `currentFilmFrame`) and only written
    /// when it changes, so views that only care about the shot don't redraw on every frame (P1).
    private(set) var currentShotId: UUID?
    private(set) var isPlaying: Bool = false {
        didSet {
            if isPlaying != oldValue {
                onPlayingChanged?(isPlaying)
            }
        }
    }
    /// Voice notes follow playback: called when playback starts or stops.
    @ObservationIgnored var onPlayingChanged: ((Bool) -> Void)?
    /// Called with each film frame that comes on screen: every frame while playing, and the frame
    /// the playhead lands on after a pause, step, scrub or jump. Voice notes log it.
    @ObservationIgnored var onFrameShown: ((Int) -> Void)?
    /// Exact displayed video rect inside the `PlayerLayerHostView` bounds (ready for M3 drawing overlay).
    var displayedVideoRect: CGRect = .zero

    private var timeObserverToken: Any?
    private var endOfPlaybackObserver: NSObjectProtocol?
    private var loadGeneration: Int = 0
    private var lastLoadedSignature: String?

    init() {
        player.actionAtItemEnd = .pause
        installObservers()
    }

    private func installObservers() {
        let interval = CMTime(value: 1, timescale: 60)
        timeObserverToken = player.addPeriodicTimeObserver(
            forInterval: interval,
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.player.rate > 0 {
                    if !self.isPlaying {
                        self.isPlaying = true
                    }
                    let frame = self.timeline.filmFrame(forTime: time)
                    if frame != self.currentFilmFrame {
                        self.currentFilmFrame = frame
                    }
                    self.onFrameShown?(self.timeline.displayedFilmFrame(forTime: time))
                } else if self.isPlaying {
                    self.isPlaying = false
                }
            }
        }

        endOfPlaybackObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let postedObjectID = (notification.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self,
                      let postedObjectID,
                      let currentItem = self.player.currentItem,
                      ObjectIdentifier(currentItem) == postedObjectID
                else {
                    return
                }
                self.isPlaying = false
                if self.timeline.totalFrames > 0 {
                    self.currentFilmFrame = self.timeline.totalFrames - 1
                }
            }
        }
    }

    // MARK: - Derived Properties

    var totalFrames: Int {
        timeline.totalFrames
    }

    var hasPlayableVideo: Bool {
        timeline.hasAnyRenderedMovie
    }

    var currentLocation: FilmFrameLocation? {
        timeline.location(forFilmFrame: currentFilmFrame)
    }

    private func updateCurrentShotId() {
        let shotId = timeline.location(forFilmFrame: currentFilmFrame)?.shotId
        if shotId != currentShotId {
            currentShotId = shotId
        }
    }

    /// The film frame that is on screen right now: read from the player's own clock while playing
    /// (the periodic observer can be a frame behind), else the frame the playhead is parked on.
    var displayedFilmFrameNow: Int {
        guard player.rate > 0, player.currentItem != nil, totalFrames > 0 else { return currentFilmFrame }
        return timeline.displayedFilmFrame(forTime: player.currentTime())
    }

    var timecodeText: String {
        timeline.frameRate.smpteTimecode(forFrameIndex: currentFilmFrame)
    }

    /// The 1-based video frame under the playhead (a video's film frame n is its frame n + 1).
    var currentVideoFrame: Int {
        currentFilmFrame + 1
    }

    var shotFrameBadgeText: String {
        guard let loc = currentLocation else {
            return "—"
        }
        return "\(loc.shotName) · f \(loc.blendFrame)"
    }

    /// The badge read out loud: "Shot ONER, frame 412".
    var shotFrameBadgeAccessibilityText: String {
        guard let loc = currentLocation else {
            return "No shot under the playhead"
        }
        return "Shot \(loc.shotName), frame \(loc.blendFrame)"
    }

    // MARK: - Loading & Reloading

    func sync(film: Film, mode: PlaybackMode? = nil) {
        let effectiveMode = mode ?? playbackMode
        if let mode {
            playbackMode = mode
        }

        let signature = Self.compositionSignature(film: film, mode: effectiveMode)
        if signature == lastLoadedSignature {
            return
        }

        let isSameFilm = (filmId == film.id)
        let targetFrame = isSameFilm ? currentFilmFrame : 0

        filmId = film.id
        lastLoadedSignature = signature
        loadGeneration += 1
        let generation = loadGeneration

        isLoadingComposition = true
        compositionError = nil

        // Update timeline immediately so scrubber & shot strip reflect changes without waiting.
        let immediateTimeline = ShotTimelineMap(shots: film.shots, frameRate: film.frameRate) { shot in
            VideoEncoder.resolveShotMovie(for: film, shot: shot, mode: effectiveMode)
        }
        timeline = immediateTimeline
        if immediateTimeline.totalFrames > 0 {
            currentFilmFrame = max(0, min(immediateTimeline.totalFrames - 1, targetFrame))
        } else {
            currentFilmFrame = 0
        }

        if !immediateTimeline.hasAnyRenderedMovie {
            player.pause()
            player.replaceCurrentItem(with: nil)
            isPlaying = false
            isLoadingComposition = false
            return
        }

        Task { [weak self] in
            do {
                let (composition, builtTimeline) = try await VideoEncoder.buildComposition(
                    for: film,
                    mode: effectiveMode
                )
                guard let self, self.loadGeneration == generation else { return }

                let wasPlaying = self.isPlaying && isSameFilm
                // Duvan may have scrubbed or stepped while the movie was being built (B13): keep
                // the frame he is on now, not the one from before the rebuild.
                let frameNow = isSameFilm ? self.currentFilmFrame : targetFrame
                self.player.pause()
                self.timeline = builtTimeline
                let clampedFrame = builtTimeline.totalFrames > 0
                    ? max(0, min(builtTimeline.totalFrames - 1, frameNow))
                    : 0
                self.currentFilmFrame = clampedFrame

                let item = AVPlayerItem(asset: composition)
                item.seekingWaitsForVideoCompositionRendering = true
                self.player.replaceCurrentItem(with: item)
                self.isLoadingComposition = false

                let targetTime = builtTimeline.time(forFilmFrame: clampedFrame)
                self.player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.loadGeneration == generation else { return }
                        if wasPlaying {
                            self.player.play()
                            self.isPlaying = true
                        }
                    }
                }
            } catch {
                guard let self, self.loadGeneration == generation else { return }
                self.isLoadingComposition = false
                self.compositionError = error.localizedDescription
            }
        }
    }

    func reset() {
        loadGeneration += 1
        lastLoadedSignature = nil
        filmId = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        timeline = ShotTimelineMap(shots: [], frameRate: .ntsc23976)
        currentFilmFrame = 0
        isPlaying = false
        isLoadingComposition = false
        compositionError = nil
    }

    // MARK: - Transport Controls

    func togglePlayPause() {
        guard hasPlayableVideo, totalFrames > 0 else { return }
        if isPlaying || player.rate > 0 {
            pause()
        } else {
            if currentFilmFrame >= totalFrames - 1 {
                seek(toFilmFrame: 0)
            }
            player.play()
            isPlaying = true
        }
    }

    /// Stops playback on the frame that is on screen (B10): the periodic observer can be up to a
    /// frame behind, so the frame is read from the player's own clock and the player is parked
    /// exactly on it. A note made right after pausing then lands on the frame Duvan sees.
    func pause() {
        let wasPlaying = isPlaying || player.rate > 0
        player.pause()
        isPlaying = false
        guard wasPlaying, player.currentItem != nil, totalFrames > 0 else { return }
        seek(toFilmFrame: timeline.displayedFilmFrame(forTime: player.currentTime()))
    }

    func seek(toFilmFrame frame: Int) {
        guard totalFrames > 0 else { return }
        let clamped = max(0, min(totalFrames - 1, frame))
        currentFilmFrame = clamped
        guard player.currentItem != nil else { return }
        let targetTime = timeline.time(forFilmFrame: clamped)
        player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stepFrames(_ delta: Int) {
        guard totalFrames > 0 else { return }
        pause()
        seek(toFilmFrame: currentFilmFrame + delta)
    }

    func jumpToPreviousShot() {
        guard totalFrames > 0 else { return }
        pause()
        seek(toFilmFrame: timeline.previousShotStartFrame(before: currentFilmFrame))
    }

    func jumpToNextShot() {
        guard totalFrames > 0 else { return }
        pause()
        seek(toFilmFrame: timeline.nextShotStartFrame(after: currentFilmFrame))
    }

    func jumpToShot(_ shotId: UUID) {
        guard let entry = timeline.entry(forShotId: shotId) else { return }
        pause()
        seek(toFilmFrame: entry.filmFrameStart)
    }

    private static func compositionSignature(film: Film, mode: PlaybackMode) -> String {
        let shotParts = film.enabledShots.map { shot in
            let resolved = VideoEncoder.resolveShotMovie(for: film, shot: shot, mode: mode)
            return "\(shot.id.uuidString):\(shot.frameStart)-\(shot.frameEnd):p\(shot.previewRev ?? -1):f\(shot.finalRev ?? -1):\(resolved.url?.path ?? "none")"
        }
        // A video rebuilds when its file moves, changes or comes back (modified date and size).
        let videoPart = film.video.map { item in
            "|video:\(film.mainBlendPath):\(item.info.modifiedAt.timeIntervalSince1970):\(item.info.fileSize):\(item.info.frameCount)"
        } ?? ""
        return "\(film.id.uuidString)|\(mode.rawValue)|\(film.fps)/\(film.fpsBase)|\(shotParts.joined(separator: ","))\(videoPart)"
    }
}
