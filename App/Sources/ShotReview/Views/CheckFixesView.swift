import AppKit
import ShotReviewCore
import SwiftUI

// MARK: - Comparison Mode

enum FixComparisonMode: String, CaseIterable, Identifiable {
    case sideBySide
    case wipe

    var id: String { rawValue }

    var label: String {
        switch self {
        case .sideBySide: "Side by Side"
        case .wipe: "Wipe"
        }
    }
}

// MARK: - Video Fix Pictures

/// Before and after frames of a fixed note on a video, decoded straight from the video files.
/// `after` is nil on the version the note was made on, until a newer version carries it over.
struct VideoFixPictures {
    let before: CGImage
    let after: CGImage?
    let beforeLabel: String
    let afterLabel: String?
}

// MARK: - Check Fixes Modal View (SPEC §10, §13)

struct CheckFixesView: View {
    let film: Film
    let fixedNotes: [Note]
    let activeJobs: [RenderJob]
    let onApprove: (Note) -> Void
    /// Approves every fixed note in the list at once (shown when there is more than one).
    var onApproveAll: ([Note]) -> Void = { _ in }
    let onReopen: (Note, String) -> Void
    let onRenderPreview: (UUID) -> Void
    let onJumpToNote: (Note) -> Void
    /// Set for a video film: its frames come from the video files, not from rendered previews.
    var videoPictures: ((Note) async throws -> VideoFixPictures)? = nil
    let onDismiss: () -> Void

    /// What the video comparison shows for the current note.
    private enum VideoStage {
        case loading
        case ready(before: NSImage, after: NSImage?, beforeLabel: String, afterLabel: String?)
        case failed(String)
    }
    @State private var videoStage: VideoStage = .loading

    @State private var currentNoteId: UUID?
    @State private var viewMode: FixComparisonMode = .sideBySide
    @State private var showDrawing: Bool = true
    @State private var wipePosition: CGFloat = 0.5
    @State private var isReopening: Bool = false
    @State private var confirmingApproveAll: Bool = false
    @State private var reopenReplyText: String = ""
    @FocusState private var reopenFieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var currentIndex: Int {
        guard !fixedNotes.isEmpty else { return 0 }
        if let id = currentNoteId, let idx = fixedNotes.firstIndex(where: { $0.id == id }) {
            return idx
        }
        return 0
    }

    private var currentNote: Note? {
        guard fixedNotes.indices.contains(currentIndex) else { return nil }
        return fixedNotes[currentIndex]
    }

    private var currentShot: Shot? {
        guard let note = currentNote else { return nil }
        return film.shots.first { $0.id == note.shotId }
    }

    private var comparison: FixComparisonState? {
        guard let note = currentNote else { return nil }
        return FixComparisonResolver.resolve(
            note: note,
            shot: currentShot,
            film: film,
            activeJobs: activeJobs
        )
    }

    private var filmAspectRatio: CGFloat {
        let w = CGFloat(max(1, film.resolution.width))
        let h = CGFloat(max(1, film.resolution.height))
        return w / h
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Divider()
                .overlay(Brand.Colors.line)

            if let note = currentNote, videoPictures != nil {
                VStack(spacing: Brand.Space.s16) {
                    videoComparisonStage(note: note)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    noteDetailsAndFooter(
                        note: note,
                        shotName: currentShot?.name ?? "Video",
                        isReady: { if case .ready = videoStage { return true } else { return false } }()
                    )
                }
                .padding(Brand.Space.s16)
            } else if let note = currentNote, let state = comparison {
                VStack(spacing: Brand.Space.s16) {
                    comparisonStage(note: note, state: state)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    noteDetailsAndFooter(note: note, shotName: state.shotName, isReady: state.isReady)
                }
                .padding(Brand.Space.s16)
            } else {
                allFixesCheckedView
            }
        }
        .frame(minWidth: 940, idealWidth: 1080, minHeight: 660, idealHeight: 740)
        .background(Brand.Colors.surface)
        .onAppear {
            syncCurrentNoteSelection()
        }
        .onChange(of: fixedNotes.map(\.id)) { _, _ in
            syncCurrentNoteSelection()
        }
        .task(id: videoPictures == nil ? nil : currentNote?.id) {
            await loadVideoPictures()
        }
    }

    /// A wipe needs two frames: a video note on its own version (no newer one yet) has only Before.
    private var canWipe: Bool {
        guard videoPictures != nil else { return true }
        if case .ready(_, let after, _, _) = videoStage { return after != nil }
        return false
    }

    private func loadVideoPictures() async {
        guard let videoPictures, let note = currentNote else { return }
        videoStage = .loading
        do {
            let pictures = try await videoPictures(note)
            guard !Task.isCancelled else { return }
            func image(_ cg: CGImage) -> NSImage { NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)) }
            videoStage = .ready(
                before: image(pictures.before),
                after: pictures.after.map(image),
                beforeLabel: pictures.beforeLabel,
                afterLabel: pictures.afterLabel
            )
        } catch {
            guard !Task.isCancelled else { return }
            videoStage = .failed(error.localizedDescription)
        }
    }

    // MARK: - Video Comparison Stage

    @ViewBuilder
    private func videoComparisonStage(note: Note) -> some View {
        ZStack {
            BrandChrome.panelShape()
                .fill(Brand.Colors.bg)

            switch videoStage {
            case .loading:
                ProgressView()
                    .controlSize(.regular)
                    .accessibilityLabel("Loading the before and after frames")

            case .failed(let detail):
                VStack(spacing: Brand.Space.s8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle(BrandChrome.Status.warning)
                        .accessibilityHidden(true)
                    Text("Can't read this note's frames. Connect the drive with the video, then open Check Fixes again.")
                        .font(.callout)
                        .foregroundStyle(Brand.Colors.text)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Brand.Colors.text2)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                }
                .padding(Brand.Space.s24)

            case .ready(let before, let after, let beforeLabel, let afterLabel):
                if let after, viewMode == .wipe {
                    WipeComparisonCanvas(
                        beforeURL: nil,
                        afterURL: nil,
                        beforePicture: before,
                        afterPicture: after,
                        beforeLabel: beforeLabel,
                        afterLabel: afterLabel ?? "After",
                        fallbackAspect: filmAspectRatio,
                        shapes: note.drawing,
                        showDrawing: showDrawing,
                        wipePosition: $wipePosition
                    )
                    .padding(Brand.Space.s12)
                } else {
                    HStack(spacing: Brand.Space.s12) {
                        singleFramePane(
                            url: nil,
                            picture: before,
                            label: beforeLabel,
                            isAfter: false,
                            shapes: showDrawing ? note.drawing : [],
                            drawingOpacity: 1.0
                        )
                        if let after {
                            singleFramePane(
                                url: nil,
                                picture: after,
                                label: afterLabel ?? "After",
                                isAfter: true,
                                shapes: showDrawing ? note.drawing : [],
                                drawingOpacity: 0.42
                            )
                        } else {
                            noNewerVersionPane
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .padding(Brand.Space.s12)
                }
            }
        }
        .clipShape(BrandChrome.panelShape())
        .overlay(
            BrandChrome.panelShape()
                .strokeBorder(Brand.Colors.line, lineWidth: 1)
        )
    }

    private var noNewerVersionPane: some View {
        VStack(spacing: Brand.Space.s12) {
            Image(systemName: "film.stack")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(Brand.Colors.text2)
                .accessibilityHidden(true)
            Text("No newer version yet.")
                .font(.callout.weight(.medium))
                .foregroundStyle(Brand.Colors.text)
            Text("Approve it here, or check it again on the next version Claude exports.")
                .font(.caption)
                .foregroundStyle(Brand.Colors.text2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
        }
        .padding(Brand.Space.s24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .brandRow()
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: Brand.Space.s12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Check Fixes")
                    .font(.headline)
                    .foregroundStyle(Brand.Colors.text)
                Text(film.name)
                    .font(.caption)
                    .foregroundStyle(Brand.Colors.text2)
                    .lineLimit(1)
            }

            if !fixedNotes.isEmpty {
                HStack(spacing: Brand.Space.s4) {
                    Button {
                        stepNote(by: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(BrandCircleIconButtonStyle(size: 28))
                    .disabled(currentIndex <= 0)
                    .help("Previous fixed note")
                    .accessibilityLabel("Previous fixed note")

                    Text("\(currentIndex + 1) of \(fixedNotes.count)")
                        .font(Brand.Font.mono(12, weight: .medium))
                        .foregroundStyle(Brand.Colors.text2)
                        .padding(.horizontal, Brand.Space.s8)
                        .padding(.vertical, Brand.Space.s4)
                        .brandBadge()

                    Button {
                        stepNote(by: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(BrandCircleIconButtonStyle(size: 28))
                    .disabled(currentIndex >= fixedNotes.count - 1)
                    .help("Next fixed note")
                    .accessibilityLabel("Next fixed note")
                }
            }

            Spacer()

            if !fixedNotes.isEmpty {
                // A video note with no newer version has only a Before frame: nothing to wipe.
                if canWipe {
                    Picker("Comparison Mode", selection: $viewMode) {
                        ForEach(FixComparisonMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 190)
                }

                Button {
                    showDrawing.toggle()
                } label: {
                    Label("Show Drawing", systemImage: "pencil.and.outline")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(showDrawing ? Brand.Colors.accent : Brand.Colors.text2)
                        .padding(.horizontal, Brand.Space.s12)
                        .padding(.vertical, BrandChrome.Inset.controlVertical)
                        .background(
                            Capsule().fill(showDrawing ? Brand.Colors.accentSoft : Brand.Colors.raised)
                        )
                        .overlay(
                            Capsule().strokeBorder(showDrawing ? Brand.Colors.accent : Brand.Colors.line, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .help("Show or hide the note's drawing over both frames")
                .accessibilityAddTraits(showDrawing ? .isSelected : [])
            }

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(BrandCircleIconButtonStyle(size: 28))
            .keyboardShortcut(.cancelAction)
            .help("Close Check Fixes (Esc)")
            .accessibilityLabel("Close Check Fixes")
        }
        .padding(.horizontal, Brand.Space.s16)
        .padding(.vertical, Brand.Space.s12)
    }

    // MARK: - Comparison Stage

    @ViewBuilder
    private func comparisonStage(note: Note, state: FixComparisonState) -> some View {
        ZStack {
            BrandChrome.panelShape()
                .fill(Brand.Colors.bg)

            switch state.status {
            case .ready(let beforeURL, let afterURL, let beforeRev, let afterRev):
                switch viewMode {
                case .sideBySide:
                    sideBySideStage(
                        beforeURL: beforeURL,
                        afterURL: afterURL,
                        beforeRev: beforeRev,
                        afterRev: afterRev,
                        shapes: note.drawing
                    )
                case .wipe:
                    wipeStage(
                        beforeURL: beforeURL,
                        afterURL: afterURL,
                        beforeRev: beforeRev,
                        afterRev: afterRev,
                        shapes: note.drawing
                    )
                }

            case .rendering(let progress, let shotName):
                HStack(spacing: Brand.Space.s16) {
                    singleFramePane(
                        url: state.beforeImageURL,
                        label: "Before · Rev \(state.beforeRev)",
                        isAfter: false,
                        shapes: showDrawing ? note.drawing : [],
                        drawingOpacity: 1.0
                    )

                    renderingStatusPane(shotName: shotName, progress: progress)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(Brand.Space.s12)

            case .needsPreview(let shotName):
                HStack(spacing: Brand.Space.s16) {
                    singleFramePane(
                        url: state.beforeImageURL,
                        label: "Before · Rev \(state.beforeRev)",
                        isAfter: false,
                        shapes: showDrawing ? note.drawing : [],
                        drawingOpacity: 1.0
                    )

                    needsPreviewPane(shotName: shotName, shotId: note.shotId)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(Brand.Space.s12)
            }
        }
        .clipShape(BrandChrome.panelShape())
        .overlay(
            BrandChrome.panelShape()
                .strokeBorder(Brand.Colors.line, lineWidth: 1)
        )
    }

    private func sideBySideStage(
        beforeURL: URL?,
        afterURL: URL,
        beforeRev: Int,
        afterRev: Int,
        shapes: [DrawingShape]
    ) -> some View {
        HStack(spacing: Brand.Space.s12) {
            singleFramePane(
                url: beforeURL,
                label: "Before · Rev \(beforeRev)",
                isAfter: false,
                shapes: showDrawing ? shapes : [],
                drawingOpacity: 1.0
            )

            singleFramePane(
                url: afterURL,
                label: "After · Rev \(afterRev)",
                isAfter: true,
                shapes: showDrawing ? shapes : [],
                drawingOpacity: 0.42
            )
        }
        .padding(Brand.Space.s12)
    }

    private func singleFramePane(
        url: URL?,
        picture: NSImage? = nil,
        label: String,
        isAfter: Bool,
        shapes: [DrawingShape],
        drawingOpacity: Double
    ) -> some View {
        ZStack {
            BrandChrome.rowShape()
                .fill(Brand.Colors.surface.opacity(0.6))

            ComparisonFrameImage(
                url: url,
                picture: picture,
                fallbackAspect: filmAspectRatio
            ) { imageSize in
                if !shapes.isEmpty {
                    DrawingOverlayCanvas(shapes: shapes, opacity: drawingOpacity)
                        .frame(width: imageSize.width, height: imageSize.height)
                }
            }
            .padding(Brand.Space.s8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            revisionPill(text: label, highlighted: isAfter)
                .padding(Brand.Space.s12)
        }
        .clipShape(BrandChrome.rowShape())
        .overlay(
            BrandChrome.rowShape()
                .strokeBorder(Brand.Colors.line, lineWidth: 1)
        )
    }

    private func wipeStage(
        beforeURL: URL?,
        afterURL: URL,
        beforeRev: Int,
        afterRev: Int,
        shapes: [DrawingShape]
    ) -> some View {
        WipeComparisonCanvas(
            beforeURL: beforeURL,
            afterURL: afterURL,
            beforeLabel: "Before · Rev \(beforeRev)",
            afterLabel: "After · Rev \(afterRev)",
            fallbackAspect: filmAspectRatio,
            shapes: shapes,
            showDrawing: showDrawing,
            wipePosition: $wipePosition
        )
        .padding(Brand.Space.s12)
    }

    private func renderingStatusPane(shotName: String, progress: Double?) -> some View {
        VStack(spacing: Brand.Space.s12) {
            if let progress {
                ProgressView(value: progress, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(Brand.Colors.accent)
                    .frame(maxWidth: 240)
                let pct = Int((progress * 100.0).rounded())
                Text("Rendering updated preview of \(shotName)… \(pct)%")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Brand.Colors.text)
                    .multilineTextAlignment(.center)
            } else {
                ProgressView()
                    .controlSize(.regular)
                Text("Rendering updated preview of \(shotName)…")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Brand.Colors.text)
                    .multilineTextAlignment(.center)
            }

            Text("The After frame will appear automatically as soon as the preview finishes.")
                .font(.caption)
                .foregroundStyle(Brand.Colors.text2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
        }
        .padding(Brand.Space.s24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .brandRow()
    }

    private func needsPreviewPane(shotName: String, shotId: UUID) -> some View {
        VStack(spacing: Brand.Space.s12) {
            Image(systemName: "play.square.stack")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(Brand.Colors.text2)
                .accessibilityHidden(true)

            Text("Updated preview for \(shotName) hasn't been rendered yet.")
                .font(.callout.weight(.medium))
                .foregroundStyle(Brand.Colors.text)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)

            Button {
                onRenderPreview(shotId)
            } label: {
                Label("Render Preview Now", systemImage: "arrow.clockwise")
            }
            .buttonStyle(BrandCapsuleSecondaryButtonStyle())
            .padding(.top, Brand.Space.s4)
        }
        .padding(Brand.Space.s24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .brandRow()
    }

    private func revisionPill(text: String, highlighted: Bool) -> some View {
        Text(text)
            .font(Brand.Font.mono(11, weight: .semibold))
            .foregroundStyle(highlighted ? Brand.Colors.accent : Brand.Colors.text)
            .padding(.horizontal, Brand.Space.s8)
            .padding(.vertical, Brand.Space.s4)
            .background(
                BrandChrome.badgeShape()
                    .fill(Brand.Colors.bg.opacity(0.84))
            )
            .overlay(
                BrandChrome.badgeShape()
                    .strokeBorder(highlighted ? Brand.Colors.accent.opacity(0.6) : Brand.Colors.line, lineWidth: 1)
            )
    }

    // MARK: - Note Details & Decision Footer

    private func noteDetailsAndFooter(note: Note, shotName: String, isReady: Bool) -> some View {
        let frameLabel: String = {
            if let rangeEnd = note.rangeEnd, rangeEnd > note.blendFrame {
                return "\(shotName) · f \(note.blendFrame)–\(rangeEnd)"
            }
            return "\(shotName) · f \(note.blendFrame)"
        }()
        let latestClaudeReply = note.replies.last { $0.from == .claude }

        return VStack(alignment: .leading, spacing: Brand.Space.s12) {
            HStack(alignment: .top, spacing: Brand.Space.s16) {
                VStack(alignment: .leading, spacing: Brand.Space.s8) {
                    HStack(spacing: Brand.Space.s8) {
                        Text(frameLabel)
                            .font(Brand.Font.mono(12, weight: .semibold))
                            .foregroundStyle(Brand.Colors.accent)
                            .padding(BrandChrome.Inset.chip)
                            .brandBadge(fill: Brand.Colors.accentSoft)

                        Button {
                            onJumpToNote(note)
                            onDismiss()
                        } label: {
                            Label("Jump to Frame", systemImage: "arrow.up.forward.square")
                                .font(.caption)
                                .foregroundStyle(Brand.Colors.text2)
                        }
                        .buttonStyle(.plain)

                        Spacer()
                    }

                    if !note.text.isEmpty {
                        Text(note.text)
                            .font(.callout)
                            .foregroundStyle(Brand.Colors.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let datablocks = note.changedDatablocks, !datablocks.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: Brand.Space.s4) {
                                ForEach(datablocks, id: \.self) { block in
                                    Text(block)
                                        .font(Brand.Font.mono(10.5))
                                        .foregroundStyle(Brand.Colors.text2)
                                        .padding(BrandChrome.Inset.badge)
                                        .brandBadge()
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let reply = latestClaudeReply {
                    VStack(alignment: .leading, spacing: Brand.Space.s4) {
                        Label("Claude's fix", systemImage: "sparkles")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Brand.Colors.accent)
                        Text(reply.text)
                            .font(.callout)
                            .foregroundStyle(Brand.Colors.text2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(Brand.Space.s12)
                    .frame(maxWidth: 380, alignment: .leading)
                    .brandRow(fill: Brand.Colors.bg.opacity(0.55))
                }
            }

            Divider()
                .overlay(Brand.Colors.line)

            if isReopening {
                HStack(spacing: Brand.Space.s8) {
                    TextField("What still needs work?", text: $reopenReplyText)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .padding(.horizontal, Brand.Space.s12)
                        .padding(.vertical, Brand.Space.s8)
                        .brandField()
                        .focused($reopenFieldFocused)
                        .onSubmit {
                            commitReopen(note: note)
                        }

                    Button("Cancel") {
                        withAnimation(BrandMotion.panel(reduceMotion: reduceMotion)) {
                            isReopening = false
                            reopenReplyText = ""
                        }
                    }
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())

                    Button("Reopen & Queue for Claude") {
                        commitReopen(note: note)
                    }
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                }
                .transition(.opacity)
            } else {
                HStack(spacing: Brand.Space.s12) {
                    if fixedNotes.count > 1 {
                        Button {
                            confirmingApproveAll = true
                        } label: {
                            Label("Approve All", systemImage: "checkmark.circle")
                        }
                        .buttonStyle(BrandGlassCapsuleButtonStyle())
                    }

                    Button {
                        withAnimation(BrandMotion.panel(reduceMotion: reduceMotion)) {
                            isReopening = true
                            reopenReplyText = ""
                        }
                        reopenFieldFocused = true
                    } label: {
                        Label("Reopen", systemImage: "arrow.uturn.left")
                    }
                    // Same glass material and shape as the Approve button beside it (U3).
                    .buttonStyle(BrandGlassCapsuleButtonStyle())

                    Spacer()

                    if isReady {
                        Button {
                            commitApprove(note: note)
                        } label: {
                            Label("Approve", systemImage: "checkmark")
                        }
                        .buttonStyle(BrandGlassPrimaryButtonStyle())
                        .keyboardShortcut(.return, modifiers: .command)
                    } else {
                        Button {
                            commitApprove(note: note)
                        } label: {
                            Label("Approve Anyway", systemImage: "checkmark")
                        }
                        .buttonStyle(BrandGlassCapsuleButtonStyle())
                    }
                }
                .confirmationDialog(
                    "Approve all \(fixedNotes.count) fixed notes?",
                    isPresented: $confirmingApproveAll
                ) {
                    Button("Approve All") {
                        onApproveAll(fixedNotes)
                        onDismiss()
                    }
                    Button("Cancel", role: .cancel) {}
                }
            }
        }
        .padding(Brand.Space.s16)
        .brandPanel(fill: Brand.Colors.raised)
    }

    // MARK: - Empty / All Fixes Checked View

    private var allFixesCheckedView: some View {
        VStack(spacing: Brand.Space.s16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44, weight: .regular))
                .foregroundStyle(BrandChrome.Status.success)
                .accessibilityHidden(true)

            Text("All fixes checked")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Brand.Colors.text)

            Text("Every fixed note on \(film.name) has been reviewed.")
                .font(.callout)
                .foregroundStyle(Brand.Colors.text2)

            Button("Done", action: onDismiss)
                .buttonStyle(BrandGlassPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .padding(.top, Brand.Space.s4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Brand.Space.s32)
    }

    // MARK: - Navigation & Decisions

    private func syncCurrentNoteSelection() {
        guard !fixedNotes.isEmpty else {
            currentNoteId = nil
            isReopening = false
            reopenReplyText = ""
            return
        }
        if let id = currentNoteId, fixedNotes.contains(where: { $0.id == id }) {
            return
        }
        currentNoteId = fixedNotes.first?.id
    }

    private func stepNote(by delta: Int) {
        guard !fixedNotes.isEmpty else { return }
        let nextIdx = max(0, min(fixedNotes.count - 1, currentIndex + delta))
        currentNoteId = fixedNotes[nextIdx].id
        isReopening = false
        reopenReplyText = ""
    }

    private func nextNoteIdAfterRemoving(_ noteId: UUID) -> UUID? {
        guard let idx = fixedNotes.firstIndex(where: { $0.id == noteId }) else {
            return fixedNotes.first?.id
        }
        if idx + 1 < fixedNotes.count {
            return fixedNotes[idx + 1].id
        }
        if idx > 0 {
            return fixedNotes[idx - 1].id
        }
        return nil
    }

    private func commitApprove(note: Note) {
        let nextId = nextNoteIdAfterRemoving(note.id)
        isReopening = false
        reopenReplyText = ""
        currentNoteId = nextId
        onApprove(note)
    }

    private func commitReopen(note: Note) {
        let reply = reopenReplyText.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextId = nextNoteIdAfterRemoving(note.id)
        isReopening = false
        reopenReplyText = ""
        currentNoteId = nextId
        onReopen(note, reply)
    }
}

// MARK: - Wipe Comparison Canvas

private struct WipeComparisonCanvas: View {
    let beforeURL: URL?
    let afterURL: URL?
    /// Frames already in memory (a video's), used instead of loading the URLs.
    var beforePicture: NSImage? = nil
    var afterPicture: NSImage? = nil
    let beforeLabel: String
    let afterLabel: String
    let fallbackAspect: CGFloat
    let shapes: [DrawingShape]
    let showDrawing: Bool
    @Binding var wipePosition: CGFloat

    @State private var loadedBefore: NSImage?
    @State private var loadedAfter: NSImage?

    private var beforeImage: NSImage? { beforePicture ?? loadedBefore }
    private var afterImage: NSImage? { afterPicture ?? loadedAfter }

    private var resolvedAspect: CGFloat {
        if let img = afterImage ?? beforeImage, img.size.width > 0, img.size.height > 0 {
            return img.size.width / img.size.height
        }
        return fallbackAspect
    }

    var body: some View {
        GeometryReader { outer in
            let fitted = fittedSize(in: outer.size, aspect: resolvedAspect)

            ZStack {
                ZStack {
                    // Bottom layer: Before frame
                    if let beforeImage {
                        Image(nsImage: beforeImage)
                            .resizable()
                            .frame(width: fitted.width, height: fitted.height)
                    } else {
                        framePlaceholder(text: "Before frame unavailable")
                            .frame(width: fitted.width, height: fitted.height)
                    }

                    if showDrawing && !shapes.isEmpty {
                        DrawingOverlayCanvas(shapes: shapes, opacity: 1.0)
                            .frame(width: fitted.width, height: fitted.height)
                    }

                    // Top layer: After frame clipped to the right of `wipePosition`
                    ZStack {
                        if let afterImage {
                            Image(nsImage: afterImage)
                                .resizable()
                                .frame(width: fitted.width, height: fitted.height)
                        } else {
                            framePlaceholder(text: "After frame unavailable")
                                .frame(width: fitted.width, height: fitted.height)
                        }

                        if showDrawing && !shapes.isEmpty {
                            DrawingOverlayCanvas(shapes: shapes, opacity: 0.42)
                                .frame(width: fitted.width, height: fitted.height)
                        }
                    }
                    .clipShape(HorizontalRightClipShape(splitFraction: wipePosition))

                    // Vertical divider line + circular grip handle
                    let dividerX = fitted.width * wipePosition
                    ZStack {
                        Rectangle()
                            .fill(BrandChrome.OnVideo.lineShadow)
                            .frame(width: 4, height: fitted.height)

                        Rectangle()
                            .fill(BrandChrome.OnVideo.line)
                            .frame(width: 2, height: fitted.height)

                        Circle()
                            .fill(Brand.Colors.raised)
                            .frame(width: 32, height: 32)
                            .overlay(
                                Circle()
                                    .strokeBorder(Brand.Colors.accent, lineWidth: 1.5)
                            )
                            .overlay {
                                Image(systemName: "arrow.left.and.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Brand.Colors.text)
                            }
                    }
                    .position(x: dividerX, y: fitted.height * 0.5)
                    .allowsHitTesting(false)
                }
                .frame(width: fitted.width, height: fitted.height)
                .clipShape(BrandChrome.rowShape())
                .overlay(
                    BrandChrome.rowShape()
                        .strokeBorder(Brand.Colors.line, lineWidth: 1)
                )
                .overlay(alignment: .topLeading) {
                    Text(beforeLabel)
                        .font(Brand.Font.mono(11, weight: .semibold))
                        .foregroundStyle(Brand.Colors.text)
                        .padding(.horizontal, Brand.Space.s8)
                        .padding(.vertical, Brand.Space.s4)
                        .background(BrandChrome.badgeShape().fill(Brand.Colors.bg.opacity(0.84)))
                        .overlay(BrandChrome.badgeShape().strokeBorder(Brand.Colors.line, lineWidth: 1))
                        .padding(Brand.Space.s12)
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .topTrailing) {
                    Text(afterLabel)
                        .font(Brand.Font.mono(11, weight: .semibold))
                        .foregroundStyle(Brand.Colors.accent)
                        .padding(.horizontal, Brand.Space.s8)
                        .padding(.vertical, Brand.Space.s4)
                        .background(BrandChrome.badgeShape().fill(Brand.Colors.bg.opacity(0.84)))
                        .overlay(BrandChrome.badgeShape().strokeBorder(Brand.Colors.accent.opacity(0.6), lineWidth: 1))
                        .padding(Brand.Space.s12)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            guard fitted.width > 1 else { return }
                            wipePosition = min(1.0, max(0.0, value.location.x / fitted.width))
                        }
                )
                // VoiceOver: one adjustable element; swipe up/down moves the divider 5% (A2).
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Before and after wipe")
                .accessibilityValue("Divider at \(Int((wipePosition * 100).rounded())) percent, before on the left, after on the right")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment:
                        wipePosition = min(1.0, wipePosition + 0.05)
                    case .decrement:
                        wipePosition = max(0.0, wipePosition - 0.05)
                    @unknown default:
                        break
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: beforeURL) {
            loadedBefore = await ComparisonImageLoader.load(url: beforeURL)
        }
        .task(id: afterURL) {
            loadedAfter = await ComparisonImageLoader.load(url: afterURL)
        }
    }

    private func framePlaceholder(text: String) -> some View {
        ZStack {
            Brand.Colors.raised
            VStack(spacing: Brand.Space.s8) {
                Image(systemName: "photo")
                    .font(.title2)
                    .foregroundStyle(Brand.Colors.text3)
                    .accessibilityHidden(true)
                Text(text)
                    .font(.caption)
                    .foregroundStyle(Brand.Colors.text2)
            }
        }
    }
}

private struct HorizontalRightClipShape: Shape {
    var splitFraction: CGFloat

    func path(in rect: CGRect) -> Path {
        let clamped = min(1.0, max(0.0, splitFraction))
        let startX = rect.width * clamped
        return Path(CGRect(x: startX, y: 0, width: max(0, rect.width - startX), height: rect.height))
    }
}

// MARK: - Fitted Comparison Frame Image & Drawing Overlay

private struct ComparisonFrameImage<Overlay: View>: View {
    let url: URL?
    /// A frame already in memory (a video's), used instead of loading `url`.
    var picture: NSImage? = nil
    let fallbackAspect: CGFloat
    @ViewBuilder let overlay: (CGSize) -> Overlay

    @State private var loaded: NSImage?

    private var image: NSImage? { picture ?? loaded }

    private var resolvedAspect: CGFloat {
        if let image, image.size.width > 0, image.size.height > 0 {
            return image.size.width / image.size.height
        }
        return fallbackAspect
    }

    var body: some View {
        GeometryReader { geo in
            let fitted = fittedSize(in: geo.size, aspect: resolvedAspect)

            ZStack {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .frame(width: fitted.width, height: fitted.height)
                        .overlay {
                            overlay(fitted)
                        }
                } else {
                    ZStack {
                        Brand.Colors.raised
                        VStack(spacing: Brand.Space.s8) {
                            Image(systemName: "photo")
                                .font(.title2)
                                .foregroundStyle(Brand.Colors.text3)
                                .accessibilityHidden(true)
                            Text("Frame unavailable")
                                .font(.caption)
                                .foregroundStyle(Brand.Colors.text2)
                        }
                    }
                    .frame(width: fitted.width, height: fitted.height)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: url) {
            loaded = await ComparisonImageLoader.load(url: url)
        }
    }
}

private struct DrawingOverlayCanvas: View {
    let shapes: [DrawingShape]
    let opacity: Double

    var body: some View {
        Canvas { context, size in
            guard size.width > 1, size.height > 1 else { return }
            var layer = context
            layer.opacity = opacity
            for shape in shapes {
                DrawingCanvasView.draw(shape: shape, in: &layer, size: size)
            }
        }
        .allowsHitTesting(false)
    }
}

private enum ComparisonImageLoader {
    static func load(url: URL?, maxPixelSize: Int = 2560) async -> NSImage? {
        guard let url else { return nil }
        let cgImage = await Task.detached(priority: .userInitiated) {
            ImageFileLoader.downsampledImage(at: url, maxPixelSize: max(64, maxPixelSize))
        }.value
        guard let cgImage else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}

private func fittedSize(in container: CGSize, aspect: CGFloat) -> CGSize {
    guard container.width > 1, container.height > 1, aspect > 0 else {
        return container
    }
    let containerAspect = container.width / container.height
    if containerAspect > aspect {
        let height = container.height
        return CGSize(width: height * aspect, height: height)
    } else {
        let width = container.width
        return CGSize(width: width, height: width / aspect)
    }
}

// MARK: - Shared Datablocks Banner (SPEC §9)

struct SharedDatablocksBannerView: View {
    let datablocks: [String]
    let onRerenderAllShots: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: Brand.Space.s12) {
            Image(systemName: "sparkles")
                .font(.callout.weight(.semibold))
                .foregroundStyle(Brand.Colors.accent)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                // No vertical fixedSize (see `VideoStatusBanners`): it would let the text grow the window.
                Text("Claude changed something every shot can use, so other shots may look different too.")
                    .font(.callout)
                    .foregroundStyle(Brand.Colors.text)
                    .lineLimit(3)
                Text("Changed: \(datablocks.joined(separator: ", ")). Re-render all shots to see it everywhere.")
                    .font(.caption)
                    .foregroundStyle(Brand.Colors.text2)
                    .lineLimit(2)
                    .help(datablocks.joined(separator: ", "))
            }

            Spacer(minLength: Brand.Space.s8)

            Button("Re-render All Shots", action: onRerenderAllShots)
                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                .controlSize(.small)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(BrandCircleIconButtonStyle(size: 24))
            .help("Dismiss this message without re-rendering")
            .accessibilityLabel("Dismiss shared datablocks message")
        }
        .padding(.horizontal, Brand.Space.s12)
        .padding(.vertical, Brand.Space.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .brandPanel(fill: Brand.Colors.raised)
    }
}
