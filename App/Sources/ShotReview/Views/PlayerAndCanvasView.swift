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
        rootLayer.backgroundColor = BrandChrome.videoBackdrop.cgColor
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

// MARK: - Player Column Width

/// The player column (player, transport, composer, shot strip) sits between the sidebar and the
/// Notes panel. Its narrowest width is this fixed number, never something worked out from its
/// content: a long shot name, file name or label then can't make the column ask for more room
/// than the window has, which used to push the Notes panel off the right edge.
enum PlayerColumnLayout {
    /// Wide enough for the widest fixed row (the drawing tools and note field).
    static let minWidth: CGFloat = 420
}

extension View {
    /// Fills the room between the sidebar and the Notes panel. Content that is ever wider than
    /// that room is cut off at the column's edge instead of reflowing the window.
    func playerColumnFrame() -> some View {
        frame(
            minWidth: PlayerColumnLayout.minWidth,
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: .topLeading
        )
        .clipped()
    }
}

// MARK: - Player & Canvas Container

struct PlayerAndCanvasView: View {
    let film: Film
    @Bindable var playerController: PlayerController
    let notes: [Note]
    let selectedNoteId: UUID?
    @Binding var activeTool: DrawingShapeKind
    @Binding var activeColor: DrawingColor
    let draftShapes: [DrawingShape]
    @Binding var draftNoteText: String
    @Binding var draftRangeEnd: Int?
    /// The draft whose text, drawing and range are in the composer to be changed (nil: a new note).
    var editingNote: Note? = nil
    /// Voice notes while playing; nil hides the mic button (layout tests).
    var voiceNotes: VoiceNoteController? = nil
    let noteFieldFocusTrigger: Int
    let activeJobForFilm: RenderJob?
    let waitingOnFinalDescription: String?
    let onPauseFinal: () -> Void
    let onRenderPreviews: () -> Void
    let onAddDraftNote: () -> Void
    let onSelectNote: (Note) -> Void
    let onCommitShape: (DrawingShape) -> Void
    let onUndoShape: () -> Void
    let onClearShapes: () -> Void
    var onCancelEditing: () -> Void = {}
    var onToggleVoiceNotes: () -> Void = {}
    /// The playhead moved to another shot. The default drops the composer's range, which belongs
    /// to one shot.
    var onShotChanged: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isNoteFieldFocused: Bool

    private var notesAtCurrentFrame: [Note] {
        guard let loc = playerController.currentLocation else { return [] }
        // The note being changed is drawn from the composer's shapes, not twice.
        return notes.filter { $0.id != editingNote?.id }.filter { note in
            if note.shotId == loc.shotId {
                if let rangeEnd = note.rangeEnd, rangeEnd >= note.blendFrame {
                    return loc.blendFrame >= note.blendFrame && loc.blendFrame <= rangeEnd
                }
                return note.blendFrame == loc.blendFrame
            }
            return note.filmFrame == playerController.currentFilmFrame
        }
    }

    /// The last Blender frame of the playhead's shot: a frame range can't run past it.
    private var currentShotLastBlendFrame: Int? {
        guard let loc = playerController.currentLocation else { return nil }
        return playerController.timeline.entries.first { $0.shotId == loc.shotId }?.blendFrameEnd
    }

    private var canSubmitNote: Bool {
        playerController.currentLocation != nil &&
        (!draftNoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draftShapes.isEmpty)
    }

    var body: some View {
        VStack(spacing: Brand.Space.s12) {
            if let waitingText = waitingOnFinalDescription {
                WaitingOnFinalBanner(
                    message: waitingText,
                    onPauseFinal: onPauseFinal
                )
                .transition(.opacity)
            }

            // Video viewport + interactive drawing canvas aligned to exact displayed video bounds
            ZStack {
                Color(nsColor: BrandChrome.videoBackdrop)

                if playerController.hasPlayableVideo {
                    PlayerLayerHostView(player: playerController.player) { rect in
                        playerController.displayedVideoRect = rect
                    }
                    .accessibilityLabel("Film playback viewport")

                    if !playerController.displayedVideoRect.isEmpty {
                        let rect = playerController.displayedVideoRect
                        DrawingCanvasView(
                            existingNotesAtFrame: notesAtCurrentFrame,
                            selectedNoteId: selectedNoteId,
                            draftShapes: draftShapes,
                            activeTool: activeTool,
                            activeColor: activeColor,
                            onInteractionStarted: {
                                if playerController.isPlaying {
                                    playerController.pause()
                                }
                            },
                            onCommitShape: onCommitShape
                        )
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                    }
                } else {
                    PlayerEmptyViewport(
                        isVideo: film.isVideo,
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

                // What is being heard right now, so Duvan can see voice notes are picking him up.
                if let caption = voiceNotes?.liveCaption, !caption.isEmpty {
                    VoiceLiveCaption(text: caption)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(Brand.Space.s12)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(BrandMotion.press(reduceMotion: reduceMotion), value: voiceNotes?.liveCaption == nil)
            .frame(maxWidth: .infinity, minHeight: 280, maxHeight: .infinity)
            .clipShape(BrandChrome.panelShape())
            .overlay(
                BrandChrome.panelShape()
                    .strokeBorder(Brand.Colors.line, lineWidth: 1)
            )

            // Transport + Drawing & Note Composer + Interactive Timeline Scrubber
            VStack(spacing: Brand.Space.s8) {
                TransportBarView(
                    film: film,
                    playerController: playerController,
                    voiceNotes: voiceNotes,
                    onToggleVoiceNotes: onToggleVoiceNotes
                )

                Divider()
                    .overlay(Brand.Colors.line)

                DrawingAndComposerBarView(
                    activeTool: $activeTool,
                    activeColor: $activeColor,
                    draftNoteText: $draftNoteText,
                    draftRangeEnd: $draftRangeEnd,
                    currentLocation: playerController.currentLocation,
                    currentShotLastBlendFrame: currentShotLastBlendFrame,
                    editingNote: editingNote,
                    onCancelEditing: onCancelEditing,
                    hasDraftShapes: !draftShapes.isEmpty,
                    canSubmitNote: canSubmitNote,
                    isNoteFieldFocused: $isNoteFieldFocused,
                    onUndoShape: onUndoShape,
                    onClearShapes: onClearShapes,
                    onSubmitNote: {
                        if playerController.isPlaying {
                            playerController.pause()
                        }
                        onAddDraftNote()
                        // Typing is done: give the keyboard back to Space, the arrows and the tools,
                        // right away (the focus change alone reaches the shortcut gate a moment later).
                        isNoteFieldFocused = false
                        NSApp.keyWindow?.makeFirstResponder(nil)
                    }
                )

                TimelineScrubberView(
                    timeline: playerController.timeline,
                    currentFilmFrame: playerController.currentFilmFrame,
                    notes: notes,
                    selectedNoteId: selectedNoteId,
                    draftRangeEnd: draftRangeEnd,
                    liveVoiceFilmFrames: voiceNotes?.liveMarkerFilmFrames ?? [],
                    onSeek: { frame in
                        playerController.pause()
                        playerController.seek(toFilmFrame: frame)
                    },
                    onSelectNote: { note in
                        onSelectNote(note)
                    },
                    onSetRangeEnd: { targetFilmFrame in
                        guard let currentLoc = playerController.currentLocation,
                              let targetLoc = playerController.timeline.location(forFilmFrame: targetFilmFrame),
                              targetLoc.shotId == currentLoc.shotId,
                              targetLoc.blendFrame > currentLoc.blendFrame
                        else {
                            return
                        }
                        draftRangeEnd = targetLoc.blendFrame
                    }
                )
            }
            .padding(.horizontal, Brand.Space.s16)
            .padding(.vertical, Brand.Space.s12)
            .brandPanel()
        }
        .animation(BrandMotion.panel(reduceMotion: reduceMotion), value: waitingOnFinalDescription != nil)
        .onChange(of: noteFieldFocusTrigger) { _, _ in
            playerController.pause()
            isNoteFieldFocused = true
        }
        .onChange(of: playerController.currentShotId) { _, _ in
            // Range end belongs to the current shot; clear if user scrubs to another shot.
            if let onShotChanged {
                onShotChanged()
            } else {
                draftRangeEnd = nil
            }
        }
    }
}

// MARK: - Drawing Tools & Inline Note Composer

private struct DrawingAndComposerBarView: View {
    @Binding var activeTool: DrawingShapeKind
    @Binding var activeColor: DrawingColor
    @Binding var draftNoteText: String
    @Binding var draftRangeEnd: Int?
    let currentLocation: FilmFrameLocation?
    let currentShotLastBlendFrame: Int?
    /// The draft being changed; the composer then saves to it instead of making a new note.
    let editingNote: Note?
    let onCancelEditing: () -> Void
    let hasDraftShapes: Bool
    let canSubmitNote: Bool
    var isNoteFieldFocused: FocusState<Bool>.Binding
    let onUndoShape: () -> Void
    let onClearShapes: () -> Void
    let onSubmitNote: () -> Void

    private static let toolSpecs: [(kind: DrawingShapeKind, symbol: String, title: String, key: String)] = [
        (.pin, "mappin.and.ellipse", "Pin", "1"),
        (.arrow, "arrow.up.right", "Arrow", "2"),
        (.box, "rectangle", "Box", "3"),
        (.ellipse, "oval", "Ellipse", "4"),
        (.pen, "pencil.tip", "Pen", "5"),
    ]

    var body: some View {
        // Two rows: the drawing tools, then the note field with the whole width to itself. On one
        // row, a note with a frame range (every voice note has one) left the field a few letters wide.
        VStack(alignment: .leading, spacing: Brand.Space.s8) {
            HStack(spacing: Brand.Space.s8) {
                // 5 Drawing Tool Buttons (1–5)
                HStack(spacing: Brand.Space.s4) {
                    ForEach(Self.toolSpecs, id: \.kind) { spec in
                        let isSelected = activeTool == spec.kind
                        Button {
                            activeTool = spec.kind
                        } label: {
                            Image(systemName: spec.symbol)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(isSelected ? Brand.Colors.accent : Brand.Colors.text2)
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(isSelected ? Brand.Colors.accentSoft : Brand.Colors.raised))
                                .overlay(
                                    Circle()
                                        .strokeBorder(isSelected ? Brand.Colors.accent : Brand.Colors.line, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("\(spec.title) (\(spec.key))")
                        .accessibilityLabel("\(spec.title) tool")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }

                Divider()
                    .frame(height: 18)
                    .overlay(Brand.Colors.line)

                // 3 Drawing Color Dots (Accent Orange, White, System Red)
                HStack(spacing: 6) {
                    ForEach(DrawingColor.allCases, id: \.self) { color in
                        let isSelected = activeColor == color
                        Button {
                            activeColor = color
                        } label: {
                            Circle()
                                .fill(DrawingCanvasView.swiftUIColor(for: color))
                                .frame(width: 14, height: 14)
                                .padding(3)
                                .overlay(
                                    Circle()
                                        .strokeBorder(isSelected ? Brand.Colors.text : Brand.Colors.line, lineWidth: isSelected ? 1.5 : 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(colorLabel(for: color))
                        .accessibilityLabel("\(colorLabel(for: color)) drawing color")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }

                // Undo & Clear Shapes
                HStack(spacing: Brand.Space.s4) {
                    Button(action: onUndoShape) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(BrandCircleIconButtonStyle(size: 26))
                    .disabled(!hasDraftShapes)
                    .help("Undo last shape (⌘Z)")
                    .accessibilityLabel("Undo last shape")

                    Button(action: onClearShapes) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(BrandCircleIconButtonStyle(size: 26))
                    .disabled(!hasDraftShapes && draftRangeEnd == nil)
                    .help("Clear shapes and range (Esc, undo with ⌘Z)")
                    .accessibilityLabel("Clear drawing")
                }

                Spacer(minLength: 0)
            }

            HStack(spacing: Brand.Space.s8) {
                // While a draft is being changed: which one, and a way out that leaves it as it was.
                if let editingNote {
                    HStack(spacing: Brand.Space.s4) {
                        Image(systemName: editingNote.isVoiceNote ? "mic.fill" : "pencil")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Brand.Colors.accent)
                            .accessibilityHidden(true)
                        Text("Editing f \(editingNote.blendFrame)")
                            .font(Brand.Font.mono(11, weight: .medium))
                            .foregroundStyle(Brand.Colors.accent)
                            .lineLimit(1)
                        Button(action: onCancelEditing) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Brand.Colors.accent)
                        }
                        .buttonStyle(.plain)
                        .help("Stop editing; the note stays as it was (Esc)")
                        .accessibilityLabel("Stop editing the note")
                    }
                    .padding(.horizontal, Brand.Space.s8)
                    .padding(.vertical, Brand.Space.s4)
                    .brandBadge(fill: Brand.Colors.accentSoft)
                    .fixedSize()
                }

                // Optional Frame Range Chip (Shift-click on timeline). A note being changed keeps its own
                // first frame, wherever the playhead is.
                if let loc = currentLocation, let rangeEnd = draftRangeEnd,
                   rangeEnd > (editingNote?.blendFrame ?? loc.blendFrame) {
                    let loc = (blendFrame: editingNote?.blendFrame ?? loc.blendFrame, shotId: loc.shotId)
                    HStack(spacing: Brand.Space.s4) {
                        Text("f \(loc.blendFrame)–\(rangeEnd)")
                            .font(Brand.Font.mono(11, weight: .medium))
                            .foregroundStyle(Brand.Colors.accent)
                            .lineLimit(1)
                            // VoiceOver: adjust the range end one frame at a time (A2).
                            .accessibilityLabel("Frame range end")
                            .accessibilityValue("Frames \(loc.blendFrame) to \(rangeEnd)")
                            .accessibilityAdjustableAction { direction in
                                let upper = currentShotLastBlendFrame ?? Int.max
                                switch direction {
                                case .increment:
                                    draftRangeEnd = min(upper, rangeEnd + 1)
                                case .decrement:
                                    // Stepping below the note's own frame clears the range.
                                    draftRangeEnd = rangeEnd - 1 > loc.blendFrame ? rangeEnd - 1 : nil
                                @unknown default:
                                    break
                                }
                            }
                        Button {
                            draftRangeEnd = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Brand.Colors.accent)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear frame range")
                    }
                    .padding(.horizontal, Brand.Space.s8)
                    .padding(.vertical, Brand.Space.s4)
                    .brandBadge(fill: Brand.Colors.accentSoft)
                    .fixedSize()
                }

                // Inline Note Text Field (Return saves draft immediately)
                TextField(editingNote == nil ? "Note on this frame…" : "Change the note…", text: $draftNoteText)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(Brand.Colors.text)
                    .focused(isNoteFieldFocused)
                    .padding(.horizontal, Brand.Space.s12)
                    .padding(.vertical, BrandChrome.Inset.controlVertical)
                    .brandField()
                    .onSubmit {
                        if canSubmitNote {
                            onSubmitNote()
                        }
                    }
                    // Esc stops typing (the text stays), so the playback keys work again.
                    .onExitCommand {
                        isNoteFieldFocused.wrappedValue = false
                        NSApp.keyWindow?.makeFirstResponder(nil)
                    }
                    .help(
                        editingNote == nil
                            ? "Press Return to save draft note, Esc to stop typing (Shift-click the timeline, or I and O, for a frame range)"
                            : "Press Return to save your changes to the note, Esc to stop typing"
                    )

                Button(action: onSubmitNote) {
                    Image(systemName: editingNote == nil ? "plus" : "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(BrandCircleIconButtonStyle(size: 28))
                .disabled(!canSubmitNote)
                .help(editingNote == nil ? "Add draft note (Return)" : "Save changes to the note (Return)")
                .accessibilityLabel(editingNote == nil ? "Add draft note" : "Save changes to the note")
            }
        }
    }

    private func colorLabel(for color: DrawingColor) -> String {
        switch color {
        case .accent: "Orange"
        case .white: "White"
        case .red: "Red"
        }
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
            Button("Pause Final", action: onPauseFinal)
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
    let isVideo: Bool
    let activeJob: RenderJob?
    let hasShots: Bool
    let onRenderPreviews: () -> Void

    var body: some View {
        VStack(spacing: Brand.Space.s12) {
            if isVideo {
                // Only happens while the file is missing; the banner above has Locate….
                Image(systemName: "play.rectangle")
                    .font(.system(size: 36, weight: .regular))
                    .foregroundStyle(Brand.Colors.text3)
                    .accessibilityHidden(true)
                Text("Nothing to play until Shot Review can find this video.")
                    .font(.body)
                    .foregroundStyle(Brand.Colors.text2)
                    .multilineTextAlignment(.center)
            } else if let activeJob, activeJob.status == .running {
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

                Text("No previews yet. Render them to start watching and leaving notes.")
                    .font(.body)
                    .foregroundStyle(Brand.Colors.text2)
                    .multilineTextAlignment(.center)

                Button("Render Previews", action: onRenderPreviews)
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
            } else {
                Image(systemName: "film")
                    .font(.system(size: 36, weight: .regular))
                    .foregroundStyle(Brand.Colors.text3)
                    .accessibilityHidden(true)
                Text("All shots are turned off. Right-click a shot below and choose Enable Shot to play it.")
                    .font(.body)
                    .foregroundStyle(Brand.Colors.text2)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(Brand.Space.s24)
    }
}

// MARK: - Transport Bar

private struct TransportBarView: View {
    let film: Film
    let playerController: PlayerController
    let voiceNotes: VoiceNoteController?
    let onToggleVoiceNotes: () -> Void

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

                if let voiceNotes {
                    VoiceNotesButton(
                        phase: voiceNotes.phase,
                        isEnabled: playerController.hasPlayableVideo || voiceNotes.isOn,
                        action: onToggleVoiceNotes
                    )
                    .padding(.leading, Brand.Space.s4)
                }
            }

            Divider()
                .frame(height: 18)
                .overlay(Brand.Colors.line)

            if film.isVideo {
                // The readout wins over the rate and size on the right when space is short.
                VideoFrameReadoutView(film: film, videoFrame: playerController.currentVideoFrame)
                    .layoutPriority(1)
            } else {
                // Timecode + Shot/Blender Frame Badge. Like the video readout, it wins over the rate and
                // size on the right when space is short.
                HStack(spacing: Brand.Space.s8) {
                    Text(playerController.timecodeText)
                        .font(Brand.Font.mono(13, weight: .medium))
                        .foregroundStyle(Brand.Colors.text)
                        .lineLimit(1)
                        .layoutPriority(1)
                        .accessibilityLabel("Timecode \(playerController.timecodeText)")

                    // One line, shortened in the middle, and the first thing to give way: a long shot
                    // name must never widen the bar (it used to push the Notes panel off the window).
                    Text(playerController.shotFrameBadgeText)
                        .font(Brand.Font.mono(12, weight: .medium))
                        .foregroundStyle(Brand.Colors.accent)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(BrandChrome.Inset.chip)
                        .brandBadge(fill: Brand.Colors.accentSoft)
                        .layoutPriority(-1)
                        .help(playerController.shotFrameBadgeText)
                        .accessibilityLabel(playerController.shotFrameBadgeAccessibilityText)
                }
                .layoutPriority(1)
            }

            // Rational FPS & Resolution readout: shown whole, or only the rate, or not at all when the
            // frame readout needs the room (never truncated to "23.…").
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Brand.Space.s8) {
                    Text(film.frameRate.displayLabel)
                    Text("·")
                        .foregroundStyle(Brand.Colors.text3)
                    Text(film.resolution.displayLabel)
                }
                Text(film.frameRate.displayLabel)
                Color.clear.frame(width: 0, height: 0)
            }
            .font(Brand.Font.mono(11))
            .foregroundStyle(Brand.Colors.text2)
            .lineLimit(1)
            // Takes whatever width is left (no Spacer, so no extra gap the readout could have used).
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

// MARK: - Voice Notes Button & Live Caption

/// The mic button beside the transport controls. Off: a plain icon button. On: orange, like a
/// selected drawing tool. Listening: a ring around it that slowly fades in and out.
private struct VoiceNotesButton: View {
    let phase: VoiceNoteController.Phase
    let isEnabled: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isOn: Bool { phase != .off }
    private var isHearing: Bool { phase == .listening || phase == .finishing }

    var body: some View {
        Button(action: action) {
            ZStack {
                if phase == .preparing {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.7)
                } else {
                    Image(systemName: isOn ? "mic.fill" : "mic")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isOn ? Brand.Colors.accent : Brand.Colors.text)
                }
            }
            .frame(width: 28, height: 28)
            .background(Circle().fill(isOn ? Brand.Colors.accentSoft : Brand.Colors.raised))
            .overlay(Circle().strokeBorder(isOn ? Brand.Colors.accent : Brand.Colors.line, lineWidth: 1))
            .overlay {
                if isHearing {
                    VoiceListeningRing(reduceMotion: reduceMotion)
                        .transition(.opacity)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(VoiceNotesButtonStyle())
        .disabled(!isEnabled)
        .animation(BrandMotion.press(reduceMotion: reduceMotion), value: phase)
        .help(helpText)
        .accessibilityLabel("Voice notes")
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var helpText: String {
        switch phase {
        case .off:
            "Voice notes: talk while the film plays and each thing you say becomes a draft note on those frames (V)"
        case .preparing:
            "Getting voice notes ready…"
        case .ready:
            "Voice notes are on. Press Play and talk; press V to turn them off"
        case .listening:
            "Listening. What you say becomes draft notes on the frames you're watching (V turns voice notes off)"
        case .finishing:
            "Paused. Still listening until you stop talking"
        }
    }

    private var accessibilityValue: String {
        switch phase {
        case .off: "Off"
        case .preparing: "Getting ready"
        case .ready: "On, waiting for Play"
        case .listening, .finishing: "Listening"
        }
    }
}

/// Same press feedback as the other transport buttons; the button draws its own circle.
private struct VoiceNotesButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? BrandMotion.pressScale : 1.0)
            .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.85 : 1.0))
            .animation(BrandMotion.press(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

/// The "microphone is open" ring. It only changes opacity (no size change beside the picture
/// Duvan is watching); with Reduce Motion on it is a steady ring.
private struct VoiceListeningRing: View {
    let reduceMotion: Bool
    @State private var isDim = false

    var body: some View {
        Circle()
            .strokeBorder(Brand.Colors.accent, lineWidth: 2)
            .padding(-3)
            .opacity(isDim ? BrandMotion.listeningPulseLowOpacity : 1.0)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(BrandMotion.listeningPulse) {
                    isDim = true
                }
            }
            .accessibilityHidden(true)
    }
}

/// The phrase being said, over the bottom of the picture. Fixed colors: it sits on video.
private struct VoiceLiveCaption: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Brand.Space.s8) {
            Image(systemName: "mic.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(BrandChrome.Drawing.accent)
                .accessibilityHidden(true)
            Text(text)
                .font(.callout)
                .foregroundStyle(.white)
                .lineLimit(2)
                .truncationMode(.head)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, Brand.Space.s12)
        .padding(.vertical, Brand.Space.s8)
        .background(BrandChrome.fieldShape().fill(BrandChrome.Drawing.labelBacking))
        .frame(maxWidth: 520)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hearing: \(text)")
    }
}

// MARK: - Video Frame Readout

/// `f 412 · 00:00:17:03 · ONER_final.blend f 412`: the video frame and timecode, then where the frame
/// comes from in a badge ("not mapped" in secondary text for a gap or a plain video).
private struct VideoFrameReadoutView: View {
    let film: Film
    let videoFrame: Int

    var body: some View {
        let map = film.video?.map
        let parts = VideoFrameReadout.sourceParts(map: map, videoFrame: videoFrame)
        let full = VideoFrameReadout.text(map: map, videoFrame: videoFrame, fps: film.fps)
        let frameAndTimecode = "f \(videoFrame) · \(VideoTimecode.string(videoFrame: videoFrame, fps: film.fps))"
        let head = headText("\(frameAndTimecode) ·")
        Group {
            if parts.isEmpty {
                HStack(spacing: Brand.Space.s8) {
                    head.layoutPriority(1)
                    Text("not mapped")
                        .font(Brand.Font.mono(12, weight: .medium))
                        .foregroundStyle(Brand.Colors.text2)
                        .lineLimit(1)
                        .padding(BrandChrome.Inset.chip)
                        .brandBadge()
                }
            } else {
                // The frame and timecode stay whole; the badge takes what is left. Whole when it fits;
                // then without the ".blend" extension; then only the Blender frame and camera labels
                // (`f 605 (S4L / S4R)`, what Duvan acts on), shortened in the middle when they are long.
                // When there isn't room for even a short badge it goes, instead of shrinking to an
                // empty pill and squeezing the timecode. The badge must never be wider than the room
                // it is given, or the whole window reflows. The tooltip has it all.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Brand.Space.s8) {
                        head.fixedSize()
                        sourceBadge(Text(parts.map(\.text).joined(separator: " / ")).fixedSize())
                    }
                    HStack(spacing: Brand.Space.s8) {
                        head.fixedSize()
                        sourceBadge(Text(parts.map { "\(Self.stem($0.file)) \($0.detail)" }.joined(separator: " / ")).fixedSize())
                    }
                    HStack(spacing: Brand.Space.s8) {
                        head.fixedSize()
                        sourceBadge(
                            Text(parts.map(\.detail).joined(separator: " / "))
                                .truncationMode(.middle)
                                .frame(minWidth: Self.shortestBadgeText, idealWidth: Self.shortestBadgeText)
                        )
                    }
                    // No badge follows, so no dot to lead into it.
                    headText(frameAndTimecode)
                }
            }
        }
        .help(full)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(full)
    }

    /// The least text a shortened badge may show (about `f 540 (S…l)`); with less room there is no badge.
    private static let shortestBadgeText: CGFloat = 88

    /// `ONER_final` for `ONER_final.blend`.
    private static func stem(_ file: String) -> String {
        (file as NSString).deletingPathExtension
    }

    private func headText(_ text: String) -> some View {
        Text(text)
            .font(Brand.Font.mono(13, weight: .medium))
            .foregroundStyle(Brand.Colors.text)
            .lineLimit(1)
    }

    private func sourceBadge(_ text: some View) -> some View {
        text
            .font(Brand.Font.mono(12, weight: .medium))
            .foregroundStyle(Brand.Colors.accent)
            .lineLimit(1)
            .padding(BrandChrome.Inset.chip)
            .brandBadge(fill: Brand.Colors.accentSoft)
    }
}

// MARK: - Video Banners

/// What Duvan must know about a video before trusting its notes: the file is gone, it changed since
/// the notes were made, or its map has problems. Shown above the player, most serious first.
struct VideoStatusBanners: View {
    let film: Film
    /// The file isn't there right now (checked every few seconds by the film screen).
    let isMissing: Bool
    let onLocate: () -> Void

    private var firstWarning: String? {
        // An informational warning (an unlinked `previous`) says nothing about this video's frames.
        guard let message = film.video?.warnings.first(where: { !$0.isInformational })?.message else { return nil }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasSuffix(".") ? String(trimmed.dropLast()) : trimmed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s8) {
            if isMissing {
                banner(
                    symbol: "exclamationmark.triangle.fill",
                    tint: BrandChrome.Status.destructive,
                    text: "Can't find this video. Connect its drive or point Shot Review to it.",
                    detail: film.mainBlendPath
                ) {
                    Button("Locate…", action: onLocate)
                        .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                        .controlSize(.small)
                        .help("Choose the video's new location; its notes are kept")
                }
            }
            if film.video?.changedSinceNotes == true {
                banner(
                    symbol: "circle.badge.exclamationmark",
                    tint: BrandChrome.Status.warning,
                    text: "This video changed since the notes were made.",
                    detail: nil
                ) { EmptyView() }
            }
            if let firstWarning {
                banner(
                    symbol: "exclamationmark.triangle.fill",
                    tint: BrandChrome.Status.warning,
                    text: "Mapping unverified — \(firstWarning). Notes still send, marked unverified.",
                    detail: nil
                ) { EmptyView() }
            }
        }
    }

    private func banner<Action: View>(
        symbol: String,
        tint: Color,
        text: String,
        detail: String?,
        @ViewBuilder action: () -> Action
    ) -> some View {
        HStack(spacing: Brand.Space.s12) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                // No vertical fixedSize: when the window works out its minimum size it asks at a tiny
                // width, and a fixed-height text would then demand one character per line.
                Text(text)
                    .font(.callout)
                    .foregroundStyle(Brand.Colors.text)
                    .lineLimit(3)
                if let detail {
                    Text(detail)
                        .font(Brand.Font.mono(11))
                        .foregroundStyle(Brand.Colors.text2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: Brand.Space.s8)
            action()
        }
        .padding(.horizontal, Brand.Space.s12)
        .padding(.vertical, Brand.Space.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .brandPanel(fill: Brand.Colors.raised)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Interactive Timeline Scrubber with Note Pins & Shift-Click Range End

struct TimelineScrubberView: View {
    let timeline: ShotTimelineMap
    let currentFilmFrame: Int
    let notes: [Note]
    let selectedNoteId: UUID?
    let draftRangeEnd: Int?
    /// Frames of the phrases being said right now: provisional voice markers.
    var liveVoiceFilmFrames: [Int] = []
    let onSeek: (Int) -> Void
    let onSelectNote: (Note) -> Void
    let onSetRangeEnd: (Int) -> Void

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let total = max(1, timeline.totalFrames)
            let playheadX = xPosition(forFilmFrame: currentFilmFrame, total: total, width: width)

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
                // VoiceOver: one adjustable "Timeline" element; swipe up/down steps a frame (A2).
                // Keyboard users have ←/→ and ↑/↓ in the Playback menu.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Timeline")
                .accessibilityValue(accessibilityPosition)
                .accessibilityAdjustableAction { direction in
                    guard timeline.totalFrames > 0 else { return }
                    switch direction {
                    case .increment:
                        onSeek(min(timeline.totalFrames - 1, currentFilmFrame + 1))
                    case .decrement:
                        onSeek(max(0, currentFilmFrame - 1))
                    @unknown default:
                        break
                    }
                }

                // Draft range highlight (when Shift-click rangeEnd is set)
                if let rangeEnd = draftRangeEnd,
                   let currentLoc = timeline.location(forFilmFrame: currentFilmFrame),
                   let endFilmFrame = timeline.filmFrame(forShotId: currentLoc.shotId, blendFrame: rangeEnd),
                   endFilmFrame > currentFilmFrame {
                    let endX = xPosition(forFilmFrame: endFilmFrame, total: total, width: width)
                    let rangeWidth = max(3, endX - playheadX)
                    Rectangle()
                        .fill(Brand.Colors.accent.opacity(0.28))
                        .frame(width: rangeWidth, height: 26)
                        .offset(x: playheadX)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                // Playhead indicator
                Rectangle()
                    .fill(Brand.Colors.accent)
                    .frame(width: 2, height: 30)
                    .offset(x: playheadX - 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                Circle()
                    .fill(Brand.Colors.accent)
                    .frame(width: 8, height: 8)
                    .offset(x: playheadX - 4, y: -13)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                // Note pin markers along timeline
                ForEach(notes) { note in
                    let pinX = xPosition(forFilmFrame: note.filmFrame, total: total, width: width)
                    let isSelected = note.id == selectedNoteId
                    // A voice note's pin is a little larger and carries a mic.
                    let pinSize: CGFloat = (note.isVoiceNote ? 11 : 8) + (isSelected ? 2 : 0)
                    Button {
                        onSelectNote(note)
                    } label: {
                        Circle()
                            .fill(pinColor(for: note.status))
                            .frame(width: pinSize, height: pinSize)
                            .overlay(
                                Circle()
                                    .strokeBorder(BrandChrome.OnVideo.pinOutline, lineWidth: 1)
                            )
                            .overlay {
                                if note.isVoiceNote {
                                    Image(systemName: "mic.fill")
                                        .font(.system(size: pinSize - 5, weight: .bold))
                                        .foregroundStyle(BrandChrome.OnVideo.pinOutline)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .offset(x: pinX - pinSize / 2, y: 11)
                    .help(note.text.isEmpty ? "Note at f \(note.blendFrame)" : "f \(note.blendFrame): \(note.text)")
                    .accessibilityLabel(
                        (note.isVoiceNote ? "Voice note" : "Note")
                            + (note.text.isEmpty ? " at frame \(note.blendFrame)" : " at frame \(note.blendFrame): \(note.text)")
                    )
                    .accessibilityValue(NoteStatusBadge.title(for: note.status))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }

                // Phrases still being said: where their notes will land once the phrase is over.
                ForEach(Array(liveVoiceFilmFrames.enumerated()), id: \.offset) { _, frame in
                    Image(systemName: "mic.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Brand.Colors.accent)
                        .frame(width: 12, height: 12)
                        .offset(x: xPosition(forFilmFrame: frame, total: total, width: width) - 6, y: 11)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: 34)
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
                        if NSEvent.modifierFlags.contains(.shift) {
                            onSetRangeEnd(targetFrame)
                        } else {
                            onSeek(targetFrame)
                        }
                    }
            )
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Timeline and note pins")
        }
        .frame(height: 34)
    }

    private var accessibilityPosition: String {
        let frame = "Frame \(currentFilmFrame + 1) of \(timeline.totalFrames)"
        guard let loc = timeline.location(forFilmFrame: currentFilmFrame) else { return frame }
        return "\(frame), shot \(loc.shotName), Blender frame \(loc.blendFrame)"
    }

    private func xPosition(forFilmFrame frame: Int, total: Int, width: CGFloat) -> CGFloat {
        let clamped = max(0, min(total - 1, frame))
        let fraction = total > 1 ? CGFloat(clamped) / CGFloat(total - 1) : 0
        return min(width - 1, max(1, fraction * width))
    }

    /// Same colors as the note badges, except a draft pin is orange so it stands out on the timeline.
    private func pinColor(for status: NoteStatus) -> Color {
        status == .draft ? Brand.Colors.accent : BrandChrome.Status.note(status)
    }
}
