import AppKit
import ShotReviewCore
import SwiftUI

enum NoteFilterTab: String, CaseIterable, Identifiable {
    case open
    case fixed
    case all

    var id: String { rawValue }

    var label: String {
        switch self {
        case .open: "Open"
        case .fixed: "Fixed"
        case .all: "All"
        }
    }

    func matches(_ status: NoteStatus) -> Bool {
        switch self {
        case .open:
            status == .draft || status == .sent || status == .working || status == .reopened || status == .question
        case .fixed:
            status == .fixed || status == .approved || status == .wontfix
        case .all:
            true
        }
    }
}

struct NotesPanelView: View {
    let film: Film
    let notes: [Note]
    let channel: ChannelState
    let selectedNoteId: UUID?
    let copiedFeedback: Bool
    let onSelectNote: (Note) -> Void
    let onDeleteNote: (Note) -> Void
    let onApproveNote: (Note) -> Void
    let onReopenNote: (Note, String) -> Void
    let onAnswerQuestion: (ClaudeQuestion, [String]) -> Void
    let onSendToClaude: () -> Void
    let onCopyAsMessage: () -> Void
    let onCheckFixes: () -> Void

    @State private var filterTab: NoteFilterTab = .open
    @State private var reopeningNoteId: UUID?
    @State private var reopenReplyText: String = ""

    private var openQuestions: [ClaudeQuestion] {
        channel.questions.filter { !$0.isAnswered }
    }

    private var filteredNotes: [Note] {
        notes.filter { filterTab.matches($0.status) }
    }

    private var pendingSendCount: Int {
        notes.filter { $0.status == .draft || $0.status == .reopened }.count
    }

    private var fixedCount: Int {
        notes.filter { $0.status == .fixed }.count
    }

    private struct ShotNoteGroup: Identifiable {
        let id: UUID
        let shotName: String
        let shot: Shot?
        let notes: [Note]
    }

    private var groupedNotes: [ShotNoteGroup] {
        let shotsById = Dictionary(uniqueKeysWithValues: film.shots.map { ($0.id, $0) })
        let byShot = Dictionary(grouping: filteredNotes, by: \.shotId)

        var orderedGroups: [ShotNoteGroup] = []
        var visited = Set<UUID>()

        for shot in film.shots.sorted(by: { $0.order < $1.order }) {
            guard let shotNotes = byShot[shot.id], !shotNotes.isEmpty else { continue }
            visited.insert(shot.id)
            let sorted = shotNotes.sorted {
                if $0.blendFrame != $1.blendFrame { return $0.blendFrame < $1.blendFrame }
                return $0.createdAt < $1.createdAt
            }
            orderedGroups.append(ShotNoteGroup(id: shot.id, shotName: shot.name, shot: shot, notes: sorted))
        }

        // Include any orphaned notes whose shot was removed
        for (shotId, shotNotes) in byShot where !visited.contains(shotId) {
            let sorted = shotNotes.sorted { $0.createdAt < $1.createdAt }
            orderedGroups.append(
                ShotNoteGroup(
                    id: shotId,
                    shotName: shotsById[shotId]?.name ?? "Shot",
                    shot: shotsById[shotId],
                    notes: sorted
                )
            )
        }

        return orderedGroups
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header + Segmented Filter
            VStack(alignment: .leading, spacing: Brand.Space.s12) {
                HStack {
                    Text("Notes")
                        .font(.headline)
                        .foregroundStyle(Brand.Colors.text)
                    Spacer()
                    if !notes.isEmpty {
                        Text("\(notes.count)")
                            .font(Brand.Font.mono(11, weight: .medium))
                            .foregroundStyle(Brand.Colors.text2)
                            .padding(.horizontal, Brand.Space.s8)
                            .padding(.vertical, 2)
                            .brandBadge()
                    }
                }

                Picker("Filter notes", selection: $filterTab) {
                    ForEach(NoteFilterTab.allCases) { tab in
                        Text(tabLabel(for: tab)).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .padding(Brand.Space.s16)

            Divider()
                .overlay(Brand.Colors.line)

            // Scrollable Questions + Grouped Notes
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Brand.Space.s12) {
                    // Open Claude Questions pinned at top
                    if !openQuestions.isEmpty {
                        ForEach(openQuestions) { question in
                            ClaudeQuestionCardView(
                                question: question,
                                onAnswer: { selectedIds in
                                    onAnswerQuestion(question, selectedIds)
                                }
                            )
                        }
                    }

                    if groupedNotes.isEmpty {
                        VStack(spacing: Brand.Space.s8) {
                            Image(systemName: emptyIconName)
                                .font(.title2)
                                .foregroundStyle(Brand.Colors.text3)
                                .accessibilityHidden(true)
                            Text(emptyMessage)
                                .font(.callout)
                                .foregroundStyle(Brand.Colors.text2)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Brand.Space.s32)
                        .padding(.horizontal, Brand.Space.s16)
                    } else {
                        ForEach(groupedNotes) { group in
                            VStack(alignment: .leading, spacing: Brand.Space.s8) {
                                HStack(spacing: Brand.Space.s8) {
                                    Text(group.shotName)
                                        .font(Brand.Font.mono(11, weight: .semibold))
                                        .foregroundStyle(Brand.Colors.text2)
                                    Text("\(group.notes.count)")
                                        .font(Brand.Font.mono(10))
                                        .foregroundStyle(Brand.Colors.text3)
                                    Spacer()
                                }
                                .padding(.horizontal, Brand.Space.s4)

                                ForEach(group.notes) { note in
                                    NoteCardView(
                                        film: film,
                                        shot: group.shot,
                                        shotName: group.shotName,
                                        note: note,
                                        isSelected: note.id == selectedNoteId,
                                        isReopening: reopeningNoteId == note.id,
                                        reopenReplyText: $reopenReplyText,
                                        onSelect: { onSelectNote(note) },
                                        onDelete: { onDeleteNote(note) },
                                        onApprove: { onApproveNote(note) },
                                        onBeginReopen: {
                                            reopeningNoteId = note.id
                                            reopenReplyText = ""
                                        },
                                        onCancelReopen: {
                                            reopeningNoteId = nil
                                            reopenReplyText = ""
                                        },
                                        onCommitReopen: {
                                            let reply = reopenReplyText.trimmingCharacters(in: .whitespacesAndNewlines)
                                            reopeningNoteId = nil
                                            reopenReplyText = ""
                                            onReopenNote(note, reply)
                                        }
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(Brand.Space.s16)
            }

            Divider()
                .overlay(Brand.Colors.line)

            // Footer Bar: Check fixes + Send to Claude (ONE primary button in Film view) + Chevron Copy menu
            HStack(spacing: Brand.Space.s8) {
                Button {
                    onCheckFixes()
                } label: {
                    HStack(spacing: 4) {
                        Text("Check fixes")
                        if fixedCount > 0 {
                            Text("\(fixedCount)")
                                .font(Brand.Font.mono(10, weight: .semibold))
                                .foregroundStyle(Brand.Colors.accent)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .brandBadge(fill: Brand.Colors.accentSoft)
                        }
                    }
                }
                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                .disabled(fixedCount == 0)
                .help("Review fixed notes (⌘⌥F)")

                Spacer(minLength: 4)

                HStack(spacing: Brand.Space.s4) {
                    Button {
                        onSendToClaude()
                    } label: {
                        Text(pendingSendCount > 0 ? "Send \(pendingSendCount)" : "Send to Claude")
                    }
                    .buttonStyle(BrandGlassPrimaryButtonStyle())
                    .disabled(pendingSendCount == 0)
                    .help("Send all draft and reopened notes to Claude (⌘↩)")

                    Menu {
                        Button {
                            onCopyAsMessage()
                        } label: {
                            Label(
                                copiedFeedback ? "Copied to Clipboard" : "Copy as message",
                                systemImage: copiedFeedback ? "checkmark" : "doc.on.doc"
                            )
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 28, height: 28)
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Brand.Colors.raised))
                    .overlay(Circle().strokeBorder(Brand.Colors.line, lineWidth: 1))
                    .help("More send options")
                    .accessibilityLabel("More send options")
                }
            }
            .padding(Brand.Space.s12)
        }
        .brandPanel(fill: Brand.Colors.surface)
    }

    private func tabLabel(for tab: NoteFilterTab) -> String {
        switch tab {
        case .open:
            let count = notes.filter { NoteFilterTab.open.matches($0.status) }.count
            return count > 0 ? "Open (\(count))" : "Open"
        case .fixed:
            let count = notes.filter { NoteFilterTab.fixed.matches($0.status) }.count
            return count > 0 ? "Fixed (\(count))" : "Fixed"
        case .all:
            return "All"
        }
    }

    private var emptyIconName: String {
        switch filterTab {
        case .open: "pencil.and.outline"
        case .fixed: "checkmark.circle"
        case .all: "note.text"
        }
    }

    private var emptyMessage: String {
        switch filterTab {
        case .open:
            "Pause on a frame, draw, and press Return to add a note."
        case .fixed:
            "No fixed notes yet."
        case .all:
            "No notes on this film yet."
        }
    }
}

// MARK: - Open Claude Question Card

private struct ClaudeQuestionCardView: View {
    let question: ClaudeQuestion
    let onAnswer: ([String]) -> Void

    @State private var selectedIds: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s12) {
            HStack(spacing: Brand.Space.s8) {
                Image(systemName: "questionmark.circle.fill")
                    .foregroundStyle(Brand.Colors.accent)
                Text("Claude asks")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Brand.Colors.accent)
                Spacer()
                if question.multi {
                    Text("Multi-select")
                        .font(.caption2)
                        .foregroundStyle(Brand.Colors.text3)
                }
            }

            Text(question.question)
                .font(.callout.weight(.medium))
                .foregroundStyle(Brand.Colors.text)

            VStack(spacing: Brand.Space.s8) {
                ForEach(question.options) { option in
                    let isSelected = selectedIds.contains(option.id)
                    Button {
                        if question.multi {
                            if isSelected {
                                selectedIds.remove(option.id)
                            } else {
                                selectedIds.insert(option.id)
                            }
                        } else {
                            onAnswer([option.id])
                        }
                    } label: {
                        HStack(spacing: Brand.Space.s8) {
                            if let imagePath = option.imagePath, !imagePath.isEmpty {
                                AsyncThumbnailImage(
                                    url: URL(fileURLWithPath: imagePath),
                                    maxPixelSize: 120,
                                    placeholderSymbol: "photo"
                                )
                                .frame(width: 48, height: 30)
                                .clipShape(BrandChrome.badgeShape())
                            }

                            Text(option.label)
                                .font(.callout)
                                .foregroundStyle(Brand.Colors.text)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            if question.multi {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(isSelected ? Brand.Colors.accent : Brand.Colors.text3)
                            }
                        }
                        .padding(.horizontal, Brand.Space.s12)
                        .padding(.vertical, Brand.Space.s8)
                        .background(
                            BrandChrome.fieldShape()
                                .fill(isSelected ? Brand.Colors.accentSoft : Brand.Colors.surface)
                        )
                        .overlay(
                            BrandChrome.fieldShape()
                                .strokeBorder(isSelected ? Brand.Colors.accent : Brand.Colors.line, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            if question.multi {
                HStack {
                    Spacer()
                    Button("Submit") {
                        let ordered = question.options.map(\.id).filter { selectedIds.contains($0) }
                        if !ordered.isEmpty {
                            onAnswer(ordered)
                        }
                    }
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                    .disabled(selectedIds.isEmpty)
                }
            }
        }
        .padding(Brand.Space.s12)
        .brandPanel(fill: Brand.Colors.raised)
    }
}

// MARK: - Note Card Row

private struct NoteCardView: View {
    let film: Film
    let shot: Shot?
    let shotName: String
    let note: Note
    let isSelected: Bool
    let isReopening: Bool
    @Binding var reopenReplyText: String
    let onSelect: () -> Void
    let onDelete: () -> Void
    let onApprove: () -> Void
    let onBeginReopen: () -> Void
    let onCancelReopen: () -> Void
    let onCommitReopen: () -> Void

    private var thumbnailURL: URL? {
        let fm = FileManager.default
        let annotated = AppPaths.noteCompositedPNGURL(forMainBlendPath: film.mainBlendPath, noteId: note.id)
        if fm.fileExists(atPath: annotated.path) {
            return annotated
        }
        let rev = shot?.previewRev ?? note.madeOnRev
        let exactFrame = AppPaths.shotFramePNGURL(
            forMainBlendPath: film.mainBlendPath,
            shotId: note.shotId,
            kind: .preview,
            revision: rev,
            blendFrame: note.blendFrame
        )
        if fm.fileExists(atPath: exactFrame.path) {
            return exactFrame
        }
        if let shot {
            return AppPaths.shotThumbnailPNGURL(for: film, shot: shot)
        }
        return nil
    }

    private var metadataLine: String {
        let timecode = film.frameRate.smpteTimecode(forFrameIndex: note.filmFrame)
        let framePart: String
        if let rangeEnd = note.rangeEnd, rangeEnd > note.blendFrame {
            framePart = "f \(note.blendFrame)–\(rangeEnd)"
        } else {
            framePart = "f \(note.blendFrame)"
        }
        return "\(shotName) · \(framePart) · \(timecode)"
    }

    private var latestClaudeReply: NoteReply? {
        note.replies.last { $0.from == .claude }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s8) {
            // Top row: Thumbnail + metadata + status badge
            HStack(alignment: .top, spacing: Brand.Space.s8) {
                AsyncThumbnailImage(
                    url: thumbnailURL,
                    maxPixelSize: 160,
                    placeholderSymbol: note.drawing.isEmpty ? "photo" : "pencil.tip"
                )
                .frame(width: 60, height: 34)
                .clipShape(BrandChrome.badgeShape())
                .overlay(
                    BrandChrome.badgeShape()
                        .strokeBorder(Brand.Colors.line, lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: Brand.Space.s4) {
                    Text(metadataLine)
                        .font(Brand.Font.mono(10.5, weight: .medium))
                        .foregroundStyle(Brand.Colors.text2)
                        .lineLimit(1)

                    HStack(spacing: Brand.Space.s4) {
                        NoteStatusBadge(status: note.status)

                        if !note.drawing.isEmpty {
                            HStack(spacing: 2) {
                                Image(systemName: "scribble")
                                    .font(.system(size: 9))
                                Text("\(note.drawing.count)")
                                    .font(Brand.Font.mono(10))
                            }
                            .foregroundStyle(Brand.Colors.text3)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .brandBadge()
                        }

                        Spacer()

                        if note.status == .draft {
                            Button(action: onDelete) {
                                Image(systemName: "trash")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color.red)
                            }
                            .buttonStyle(.plain)
                            .help("Delete draft note")
                            .accessibilityLabel("Delete draft note")
                        }
                    }
                }
            }

            // Note body text
            if !note.text.isEmpty {
                Text(note.text)
                    .font(.callout)
                    .foregroundStyle(Brand.Colors.text)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Latest Claude reply inset
            if let reply = latestClaudeReply {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Claude")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Brand.Colors.accent)
                    Text(reply.text)
                        .font(.caption)
                        .foregroundStyle(Brand.Colors.text2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(Brand.Space.s8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(BrandChrome.fieldShape().fill(Brand.Colors.bg.opacity(0.6)))
                .overlay(BrandChrome.fieldShape().strokeBorder(Brand.Colors.line, lineWidth: 1))
            }

            // Changed datablocks badges
            if let datablocks = note.changedDatablocks, !datablocks.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Brand.Space.s4) {
                        ForEach(datablocks, id: \.self) { block in
                            Text(block)
                                .font(Brand.Font.mono(10))
                                .foregroundStyle(Brand.Colors.text2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .brandBadge()
                        }
                    }
                }
            }

            // Inline Approve / Reopen controls for fixed notes
            if note.status == .fixed {
                if isReopening {
                    VStack(alignment: .leading, spacing: Brand.Space.s8) {
                        TextField("What still needs fixing?", text: $reopenReplyText)
                            .textFieldStyle(.plain)
                            .font(.caption)
                            .padding(.horizontal, Brand.Space.s8)
                            .padding(.vertical, 6)
                            .brandField()
                            .onSubmit(onCommitReopen)

                        HStack(spacing: Brand.Space.s8) {
                            Button("Cancel", action: onCancelReopen)
                                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                                .controlSize(.small)
                            Spacer()
                            Button("Reopen", action: onCommitReopen)
                                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                                .controlSize(.small)
                        }
                    }
                } else {
                    HStack(spacing: Brand.Space.s8) {
                        Button(action: onApprove) {
                            Label("Approve", systemImage: "checkmark.circle")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                        .controlSize(.small)

                        Button(action: onBeginReopen) {
                            Label("Reopen", systemImage: "arrow.uturn.left")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                        .controlSize(.small)

                        Spacer()
                    }
                }
            }
        }
        .padding(Brand.Space.s12)
        .background(
            BrandChrome.panelShape()
                .fill(isSelected ? Brand.Colors.raised : Brand.Colors.raised.opacity(0.65))
        )
        .overlay(
            BrandChrome.panelShape()
                .strokeBorder(isSelected ? Brand.Colors.accent : Brand.Colors.line, lineWidth: isSelected ? 1.5 : 1)
        )
        .contentShape(BrandChrome.panelShape())
        .onTapGesture(perform: onSelect)
    }
}

// MARK: - Status Chip Badge

struct NoteStatusBadge: View {
    let status: NoteStatus

    private var label: String {
        switch status {
        case .draft: "Draft"
        case .sent: "Sent"
        case .working: "Working"
        case .fixed: "Fixed"
        case .approved: "Approved"
        case .reopened: "Reopened"
        case .question: "Question"
        case .wontfix: "Won't fix"
        }
    }

    private var foreground: Color {
        switch status {
        case .draft: Brand.Colors.text2
        case .sent, .working, .reopened: Brand.Colors.accent
        case .fixed, .approved: Color(nsColor: .brandDynamic(dark: BrandAccent.green.dark, light: BrandAccent.green.light))
        case .question: Color(nsColor: .brandDynamic(dark: BrandAccent.amber.dark, light: BrandAccent.amber.light))
        case .wontfix: Brand.Colors.text3
        }
    }

    private var fill: Color {
        switch status {
        case .sent, .working, .reopened: Brand.Colors.accentSoft
        default: Brand.Colors.surface
        }
    }

    var body: some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .brandBadge(fill: fill)
    }
}

// MARK: - Check Fixes Sheet (M3 Summary; Full Before/After Wipe Arrives in M6)

struct CheckFixesSheetView: View {
    let film: Film
    let fixedNotes: [Note]
    let onApprove: (Note) -> Void
    let onReopen: (Note, String) -> Void
    let onJumpToNote: (Note) -> Void
    let onDismiss: () -> Void

    @State private var reopenTextByNote: [UUID: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Check Fixes — \(film.name)")
                        .font(.headline)
                        .foregroundStyle(Brand.Colors.text)
                    Text("\(fixedNotes.count) fixed note(s) waiting for your review")
                        .font(.caption)
                        .foregroundStyle(Brand.Colors.text2)
                }
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(BrandCircleIconButtonStyle(size: 26))
                .keyboardShortcut(.cancelAction)
            }

            if fixedNotes.isEmpty {
                Text("All fixed notes have been reviewed.")
                    .font(.callout)
                    .foregroundStyle(Brand.Colors.text2)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, Brand.Space.s32)
            } else {
                ScrollView {
                    VStack(spacing: Brand.Space.s12) {
                        ForEach(fixedNotes) { note in
                            let shotName = film.shots.first(where: { $0.id == note.shotId })?.name ?? "Shot"
                            VStack(alignment: .leading, spacing: Brand.Space.s8) {
                                HStack {
                                    Text("\(shotName) · f \(note.blendFrame)")
                                        .font(Brand.Font.mono(12, weight: .semibold))
                                        .foregroundStyle(Brand.Colors.accent)
                                    Spacer()
                                    Button("Jump to frame") {
                                        onJumpToNote(note)
                                        onDismiss()
                                    }
                                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                                    .controlSize(.small)
                                }

                                Text(note.text)
                                    .font(.callout)
                                    .foregroundStyle(Brand.Colors.text)

                                if let reply = note.replies.last(where: { $0.from == .claude }) {
                                    Text("Claude: \(reply.text)")
                                        .font(.caption)
                                        .foregroundStyle(Brand.Colors.text2)
                                        .padding(Brand.Space.s8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .brandField(fill: Brand.Colors.bg.opacity(0.5))
                                }

                                HStack(spacing: Brand.Space.s8) {
                                    TextField(
                                        "Optional reopen note…",
                                        text: Binding(
                                            get: { reopenTextByNote[note.id] ?? "" },
                                            set: { reopenTextByNote[note.id] = $0 }
                                        )
                                    )
                                    .textFieldStyle(.plain)
                                    .font(.caption)
                                    .padding(.horizontal, Brand.Space.s8)
                                    .padding(.vertical, 6)
                                    .brandField()

                                    Button("Reopen") {
                                        let reason = reopenTextByNote[note.id] ?? ""
                                        onReopen(note, reason)
                                    }
                                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                                    .controlSize(.small)

                                    Button("Approve") {
                                        onApprove(note)
                                    }
                                    .buttonStyle(BrandGlassPrimaryButtonStyle())
                                    .controlSize(.small)
                                }
                            }
                            .padding(Brand.Space.s12)
                            .brandPanel(fill: Brand.Colors.raised)
                        }
                    }
                }
                .frame(maxHeight: 360)
            }

            HStack {
                Spacer()
                Button("Done", action: onDismiss)
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
            }
        }
        .padding(Brand.Space.s24)
        .frame(width: 560)
        .background(Brand.Colors.surface)
    }
}
