import AppKit
import AVFoundation
import ShotReviewCore
import SwiftUI

// MARK: - AVPlayerLayer NSViewRepresentable

struct PlayerLayerHostView: NSViewRepresentable {
    let player: AVPlayer
    let onVideoRectChanged: (CGRect) -> Void

    func makeNSView(context: Context) -> PlayerHostNSView {
        let view = PlayerHostNSView()
        view.player = player
        view.onVideoRectChanged = onVideoRectChanged
        return view
    }

    func updateNSView(_ nsView: PlayerHostNSView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
        nsView.onVideoRectChanged = onVideoRectChanged
        nsView.reportVideoRect()
    }
}

final class PlayerHostNSView: NSView {
    private let playerLayer = AVPlayerLayer()
    private var videoRectObservation: NSKeyValueObservation?
    private var lastReportedRect: CGRect = .zero

    var onVideoRectChanged: ((CGRect) -> Void)?

    var player: AVPlayer? {
        get { playerLayer.player }
        set {
            playerLayer.player = newValue
            reportVideoRect()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        let rootLayer = CALayer()
        rootLayer.backgroundColor = NSColor(hex: 0x050507, alpha: 1).cgColor
        self.layer = rootLayer

        playerLayer.videoGravity = .resizeAspect
        playerLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        rootLayer.addSublayer(playerLayer)

        videoRectObservation = playerLayer.observe(\.videoRect, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.reportVideoRect()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
        reportVideoRect()
    }

    func reportVideoRect() {
        let raw = playerLayer.videoRect
        let normalized: CGRect
        if raw.isEmpty || raw.width <= 0 || raw.height <= 0 {
            normalized = .zero
        } else if playerLayer.isGeometryFlipped {
            normalized = raw
        } else {
            // Convert bottom-left CoreAnimation rect to SwiftUI top-left coordinates.
            normalized = CGRect(
                x: raw.origin.x,
                y: bounds.height - raw.origin.y - raw.height,
                width: raw.width,
                height: raw.height
            )
        }

        if normalized != lastReportedRect {
            lastReportedRect = normalized
            onVideoRectChanged?(normalized)
        }
    }
}

// MARK: - Player & Canvas Container

struct PlayerAndCanvasView: View {
    let film: Film
    @Bindable var playerController: PlayerController
    let activeJobForFilm: RenderJob?
    let waitingOnFinalDescription: String?
    let onPauseFinal: () -> Void
    let onRenderPreviews: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: Brand.Space.s12) {
            if let waitingText = waitingOnFinalDescription {
                WaitingOnFinalBanner(
                    message: waitingText,
                    onPauseFinal: onPauseFinal
                )
                .transition(.opacity)
            }

            // Video viewport (16pt continuous container, ready for M3 drawing canvas overlay)
            ZStack {
                Color(nsColor: NSColor(hex: 0x050507, alpha: 1))

                if playerController.hasPlayableVideo {
                    PlayerLayerHostView(player: playerController.player) { rect in
                        playerController.displayedVideoRect = rect
                    }
                    .accessibilityLabel("Film playback viewport")

                    // Overlay slot aligned to exact displayed video bounds (M3 drawing canvas attaches here)
                    if !playerController.displayedVideoRect.isEmpty {
                        Color.clear
                            .frame(
                                width: playerController.displayedVideoRect.width,
                                height: playerController.displayedVideoRect.height
                            )
                            .allowsHitTesting(false)
                    }
                } else {
                    PlayerEmptyViewport(
                        activeJob: activeJobForFilm,
                        hasShots: !film.enabledShots.isEmpty,
                        onRenderPreviews: onRenderPreviews
                    )
                }

                if playerController.isLoadingComposition {
                    ProgressView()
                        .controlSize(.regular)
                        .padding(Brand.Space.s12)
                        .background(BrandChrome.badgeShape().fill(Brand.Colors.surface.opacity(0.85)))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 280, maxHeight: .infinity)
            .clipShape(BrandChrome.panelShape())
            .overlay(
                BrandChrome.panelShape()
                    .strokeBorder(Brand.Colors.line, lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                if playerController.hasPlayableVideo {
                    playerController.togglePlayPause()
                }
            }

            // Transport bar + Interactive timeline scrubber
            VStack(spacing: Brand.Space.s8) {
                TransportBarView(
                    film: film,
                    playerController: playerController
                )

                TimelineScrubberView(
                    timeline: playerController.timeline,
                    currentFilmFrame: playerController.currentFilmFrame,
                    onSeek: { frame in
                        playerController.pause()
                        playerController.seek(toFilmFrame: frame)
                    }
                )
            }
            .padding(.horizontal, Brand.Space.s16)
            .padding(.vertical, Brand.Space.s12)
            .brandPanel()
        }
        .animation(BrandMotion.panel(reduceMotion: reduceMotion), value: waitingOnFinalDescription != nil)
    }
}

// MARK: - Waiting On Final Banner

private struct WaitingOnFinalBanner: View {
    let message: String
    let onPauseFinal: () -> Void

    var body: some View {
        HStack(spacing: Brand.Space.s12) {
            Image(systemName: "clock.badge.exclamationmark")
                .foregroundStyle(Brand.Colors.accent)
            Text(message)
                .font(.callout)
                .foregroundStyle(Brand.Colors.text)
                .lineLimit(2)
            Spacer()
            Button("Pause final", action: onPauseFinal)
                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                .controlSize(.small)
        }
        .padding(.horizontal, Brand.Space.s16)
        .padding(.vertical, Brand.Space.s8)
        .brandPanel(fill: Brand.Colors.raised)
    }
}

// MARK: - Player Empty / Rendering Overlay

private struct PlayerEmptyViewport: View {
    let activeJob: RenderJob?
    let hasShots: Bool
    let onRenderPreviews: () -> Void

    var body: some View {
        VStack(spacing: Brand.Space.s12) {
            if let activeJob, activeJob.status == .running {
                ProgressView(value: activeJob.progress)
                    .progressViewStyle(.linear)
                    .tint(Brand.Colors.accent)
                    .frame(width: 240)

                Text("Rendering preview of \(activeJob.shotName)…")
                    .font(.body.weight(.medium))
                    .foregroundStyle(Brand.Colors.text)

                HStack(spacing: Brand.Space.s8) {
                    Text("\(activeJob.completedFrames) / \(activeJob.totalFrames) frames")
                        .font(Brand.Font.mono(12))
                        .foregroundStyle(Brand.Colors.text2)
                    if let eta = activeJob.etaSeconds {
                        Text("· \(BlenderProgressParser.formatETACompact(eta))")
                            .font(Brand.Font.mono(12))
                            .foregroundStyle(Brand.Colors.text2)
                    }
                }
            } else if hasShots {
                Image(systemName: "play.rectangle")
                    .font(.system(size: 36, weight: .regular))
                    .foregroundStyle(Brand.Colors.text3)
                    .accessibilityHidden(true)

                Text("No preview rendered yet.")
                    .font(.body)
                    .foregroundStyle(Brand.Colors.text2)

                Button("Render Previews", action: onRenderPreviews)
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
            } else {
                Image(systemName: "film")
                    .font(.system(size: 36, weight: .regular))
                    .foregroundStyle(Brand.Colors.text3)
                    .accessibilityHidden(true)
                Text("Enable at least one shot to play.")
                    .font(.body)
                    .foregroundStyle(Brand.Colors.text2)
            }
        }
        .padding(Brand.Space.s24)
    }
}

// MARK: - Transport Bar

private struct TransportBarView: View {
    let film: Film
    let playerController: PlayerController

    var body: some View {
        HStack(spacing: Brand.Space.s12) {
            // Playback controls
            HStack(spacing: Brand.Space.s4) {
                Button {
                    playerController.jumpToPreviousShot()
                } label: {
                    Image(systemName: "backward.end.fill")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(BrandCircleIconButtonStyle(size: 28))
                .disabled(playerController.totalFrames == 0)
                .help("Previous shot (↑)")
                .accessibilityLabel("Previous shot")

                Button {
                    playerController.stepFrames(-1)
                } label: {
                    Image(systemName: "backward.frame.fill")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(BrandCircleIconButtonStyle(size: 28))
                .disabled(playerController.totalFrames == 0)
                .help("Step back 1 frame (←, Shift+← for 10)")
                .accessibilityLabel("Step back one frame")

                Button {
                    playerController.togglePlayPause()
                } label: {
                    Image(systemName: playerController.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(BrandCircleIconButtonStyle(size: 32))
                .disabled(!playerController.hasPlayableVideo)
                .help(playerController.isPlaying ? "Pause (Space)" : "Play (Space)")
                .accessibilityLabel(playerController.isPlaying ? "Pause" : "Play")

                Button {
                    playerController.stepFrames(1)
                } label: {
                    Image(systemName: "forward.frame.fill")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(BrandCircleIconButtonStyle(size: 28))
                .disabled(playerController.totalFrames == 0)
                .help("Step forward 1 frame (→, Shift+→ for 10)")
                .accessibilityLabel("Step forward one frame")

                Button {
                    playerController.jumpToNextShot()
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(BrandCircleIconButtonStyle(size: 28))
                .disabled(playerController.totalFrames == 0)
                .help("Next shot (↓)")
                .accessibilityLabel("Next shot")
            }

            Divider()
                .frame(height: 18)
                .overlay(Brand.Colors.line)

            // Timecode + Shot/Blender Frame Badge
            HStack(spacing: Brand.Space.s8) {
                Text(playerController.timecodeText)
                    .font(Brand.Font.mono(13, weight: .medium))
                    .foregroundStyle(Brand.Colors.text)
                    .accessibilityLabel("Timecode \(playerController.timecodeText)")

                Text(playerController.shotFrameBadgeText)
                    .font(Brand.Font.mono(12, weight: .medium))
                    .foregroundStyle(Brand.Colors.accent)
                    .padding(.horizontal, Brand.Space.s8)
                    .padding(.vertical, 3)
                    .brandBadge(fill: Brand.Colors.accentSoft)
            }

            Spacer()

            // Rational FPS & Resolution readout
            HStack(spacing: Brand.Space.s8) {
                Text(film.frameRate.displayLabel)
                    .font(Brand.Font.mono(11))
                    .foregroundStyle(Brand.Colors.text2)
                Text("·")
                    .foregroundStyle(Brand.Colors.text3)
                Text(film.resolution.displayLabel)
                    .font(Brand.Font.mono(11))
                    .foregroundStyle(Brand.Colors.text2)
            }
        }
    }
}

// MARK: - Interactive Timeline Scrubber

struct TimelineScrubberView: View {
    let timeline: ShotTimelineMap
    let currentFilmFrame: Int
    let onSeek: (Int) -> Void

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let total = max(1, timeline.totalFrames)
            let playheadFraction = total > 1
                ? CGFloat(currentFilmFrame) / CGFloat(total - 1)
                : 0
            let playheadX = min(width - 1, max(1, playheadFraction * width))

            ZStack(alignment: .leading) {
                // Shot boundary segments
                HStack(spacing: 1) {
                    ForEach(timeline.entries, id: \.shotId) { entry in
                        let segFraction = CGFloat(entry.filmFrameCount) / CGFloat(total)
                        let segWidth = max(2, segFraction * width - 1)
                        let isCurrent = currentFilmFrame >= entry.filmFrameStart && currentFilmFrame <= entry.filmFrameEnd

                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(
                                    entry.hasRenderedMovie
                                        ? (isCurrent ? Brand.Colors.accentSoft : Brand.Colors.raised)
                                        : Brand.Colors.bg.opacity(0.6)
                                )

                            if segWidth >= 34 {
                                Text(entry.shotName)
                                    .font(Brand.Font.mono(10, weight: isCurrent ? .semibold : .regular))
                                    .foregroundStyle(isCurrent ? Brand.Colors.text : Brand.Colors.text2)
                                    .lineLimit(1)
                                    .padding(.horizontal, 6)
                            }
                        }
                        .frame(width: segWidth, height: 26)
                    }
                }
                .clipShape(BrandChrome.badgeShape())
                .overlay(
                    BrandChrome.badgeShape()
                        .strokeBorder(Brand.Colors.line, lineWidth: 1)
                )

                // Playhead indicator
                Rectangle()
                    .fill(Brand.Colors.accent)
                    .frame(width: 2, height: 30)
                    .offset(x: playheadX - 1)
                    .allowsHitTesting(false)

                Circle()
                    .fill(Brand.Colors.accent)
                    .frame(width: 8, height: 8)
                    .offset(x: playheadX - 4, y: -13)
                    .allowsHitTesting(false)
            }
            .frame(height: 30)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard timeline.totalFrames > 0 else { return }
                        let clampedX = min(width, max(0, value.location.x))
                        let ratio = clampedX / width
                        let targetFrame = timeline.totalFrames > 1
                            ? Int((ratio * CGFloat(timeline.totalFrames - 1)).rounded())
                            : 0
                        onSeek(targetFrame)
                    }
            )
            .accessibilityLabel("Timeline scrubber")
            .accessibilityValue("Frame \(currentFilmFrame + 1) of \(timeline.totalFrames)")
        }
        .frame(height: 30)
    }
}
