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
            status.isOpen
        case .fixed:
            !status.isOpen
        case .all:
            true
        }
    }
}

/// How a note carried over from the previous version of a video shows on the newer one.
struct CarriedNoteBadge {
    /// "v1": the version the note was made on (and still lives in).
    let fromLabel: String
    let ownerFilm: Film?
}

struct NotesPanelView: View {
    let film: Film
    let notes: [Note]
    /// Notes carried over from the previous video version, by note id (empty for a .blend film).
    var carried: [UUID: CarriedNoteBadge] = [:]
    /// Notes the next Send delivers (worked out by the view model, so the menu command agrees).
    let pendingSendCount: Int
    let channel: ChannelState
    let selectedNoteId: UUID?
    /// The draft whose text, drawing and range are in the composer to be changed.
    var editingNoteId: UUID? = nil
    /// Whether a note is one of this film's own drafts, which can still be changed.
    var canEditNote: (Note) -> Bool = { _ in false }
    let copiedFeedback: Bool
    let onSelectNote: (Note) -> Void
    /// Puts a draft into the composer to be changed.
    var onEditNote: (Note) -> Void = { _ in }
    let onDeleteNote: (Note) -> Void
    let onApproveNote: (Note) -> Void
    let onReopenNote: (Note, String) -> Void
    /// Confirms one imported note (S1), or all of them when `nil`.
    let onConfirmImported: (Note?) -> Void
    let onAnswerQuestion: (ClaudeQuestion, [String]) -> Void
    let onSendToClaude: () -> Void
    let onCopyAsMessage: () -> Void
    let onCheckFixes: () -> Void
    /// This film's archived notes, shown in the Archived view.
    var archivedNotes: [Note] = []
    /// The panel shows the archive instead of the notes.
    var isShowingArchived: Bool = false
    /// Whether a note is finished and can go to the archive.
    var canArchiveNote: (Note) -> Bool = { _ in false }
    /// Whether a note shows Reopen (Claude may be holding a stuck note).
    var canReopenNote: (Note) -> Bool = { $0.canBeReopened }
    /// How many finished notes "Archive All Done Notes…" would archive.
    var archiveAllCount: Int = 0
    /// The Notes menu asked to archive the finished notes: open the same confirmation as the ⋯ item.
    var archiveAllRequested: Bool = false
    var onArchiveAllRequestHandled: () -> Void = {}
    var onArchiveNote: (Note) -> Void = { _ in }
    var onArchiveAllDone: () -> Void = {}
    var onToggleArchived: () -> Void = {}
    var onRestoreNote: (Note) -> Void = { _ in }
    var onDeleteArchivedNote: (Note) -> Void = { _ in }

    @State private var filterTab: NoteFilterTab = .open
    @State private var confirmingArchiveAll = false
    @State private var reopeningNoteId: UUID?
    @State private var reopenReplyText: String = ""

    private var openQuestions: [ClaudeQuestion] {
        channel.questions.filter { !$0.isAnswered }
    }

    private var filteredNotes: [Note] {
        notes.filter { filterTab.matches($0.status) }
    }

    private var fixedCount: Int {
        notes.filter { $0.status == .fixed && !$0.isUnconfirmedImport }.count
    }

    private var importedCount: Int {
        notes.filter(\.isUnconfirmedImport).count
    }

    private struct ShotNoteGroup: Identifiable {
        let id: UUID
        let shotName: String
        let shot: Shot?
        let notes: [Note]
    }

    /// `notes` grouped by shot in film order, orphaned notes (their shot was removed) last.
    private func grouped(_ notes: [Note]) -> [ShotNoteGroup] {
        let shotsById = Dictionary(uniqueKeysWithValues: film.shots.map { ($0.id, $0) })
        let byShot = Dictionary(grouping: notes, by: \.shotId)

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
        // Worked out once per redraw (P1); it was built twice before.
        let groups = isShowingArchived ? grouped(archivedNotes) : grouped(filteredNotes)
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
                    archiveMenu
                }

                if isShowingArchived {
                    HStack(spacing: Brand.Space.s8) {
                        Button(action: onToggleArchived) {
                            Label("Notes", systemImage: "chevron.left")
                                .lineLimit(1)
                        }
                        .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                        .controlSize(.small)
                        .help("Back to the notes")

                        Text("Archived (\(archivedNotes.count))")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Brand.Colors.text)
                            .lineLimit(1)

                        Spacer(minLength: 0)
                    }
                } else {
                    Picker("Filter notes", selection: $filterTab) {
                        ForEach(NoteFilterTab.allCases) { tab in
                            Text(tabLabel(for: tab)).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
            .padding(Brand.Space.s16)

            Divider()
                .overlay(Brand.Colors.line)

            // Scrollable Questions + Grouped Notes
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Brand.Space.s12) {
                    if importedCount > 0 && !isShowingArchived {
                        ImportedNotesBanner(
                            count: importedCount,
                            onConfirmAll: { onConfirmImported(nil) }
                        )
                    }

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

                    if groups.isEmpty {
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
                        ForEach(groups) { group in
                            VStack(alignment: .leading, spacing: Brand.Space.s8) {
                                HStack(spacing: Brand.Space.s8) {
                                    Text(group.shotName)
                                        .font(Brand.Font.mono(11, weight: .semibold))
                                        .foregroundStyle(Brand.Colors.text2)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .help(group.shotName)
                                    Text("\(group.notes.count)")
                                        .font(Brand.Font.mono(10))
                                        .foregroundStyle(Brand.Colors.text2)
                                    Spacer()
                                }
                                .padding(.horizontal, Brand.Space.s4)

                                ForEach(group.notes) { note in
                                    NoteCardView(
                                        film: film,
                                        shot: group.shot,
                                        shotName: group.shotName,
                                        note: note,
                                        carried: carried[note.id],
                                        isSelected: note.id == selectedNoteId,
                                        isEditing: note.id == editingNoteId,
                                        canEdit: !isShowingArchived && canEditNote(note),
                                        canArchive: !isShowingArchived && canArchiveNote(note),
                                        canReopen: !isShowingArchived && canReopenNote(note),
                                        archivedMode: isShowingArchived,
                                        isReopening: reopeningNoteId == note.id,
                                        reopenReplyText: $reopenReplyText,
                                        onSelect: { onSelectNote(note) },
                                        onEdit: { onEditNote(note) },
                                        onDelete: { onDeleteNote(note) },
                                        onApprove: { onApproveNote(note) },
                                        onConfirmImported: { onConfirmImported(note) },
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
                                        },
                                        onArchive: { onArchiveNote(note) },
                                        onRestore: { onRestoreNote(note) },
                                        onDeleteArchived: { onDeleteArchivedNote(note) }
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(Brand.Space.s16)
            }

            if !isShowingArchived {
                Divider()
                    .overlay(Brand.Colors.line)

                // Footer Bar: Check fixes + Send to Claude (ONE primary button in Film view) + Chevron Copy menu.
                // The panel is 320 pt wide: with the count beside "Check Fixes" the full "Send to Claude"
                // doesn't fit and used to wrap onto two lines, so the row falls back to a shorter title.
                NotesFooterBar(
                    fixedCount: fixedCount,
                    pendingSendCount: pendingSendCount,
                    importedCount: importedCount,
                    copiedFeedback: copiedFeedback,
                    onCheckFixes: onCheckFixes,
                    onSendToClaude: onSendToClaude,
                    onCopyAsMessage: onCopyAsMessage
                )
                .padding(Brand.Space.s12)
            }
        }
        .brandPanel(fill: Brand.Colors.surface)
        .confirmationDialog(
            archiveAllCount == 1 ? "Archive 1 finished note?" : "Archive \(archiveAllCount) finished notes?",
            isPresented: $confirmingArchiveAll,
            titleVisibility: .visible
        ) {
            Button(archiveAllCount == 1 ? "Archive Note" : "Archive Notes", action: onArchiveAllDone)
        } message: {
            Text("They leave the Notes panel and the timeline and stay with the film. Undo with ⌘Z.")
        }
        .onChange(of: archiveAllRequested, initial: true) { _, requested in
            guard requested else { return }
            if archiveAllCount > 0 { confirmingArchiveAll = true }
            onArchiveAllRequestHandled()
        }
    }

    /// ⋯ beside the count: archive every finished note, or switch between the notes and the archive.
    private var archiveMenu: some View {
        Menu {
            Button("Archive All Done Notes… (\(archiveAllCount))") {
                confirmingArchiveAll = true
            }
            .disabled(archiveAllCount == 0)

            Button(isShowingArchived ? "Show Notes" : "Show Archived (\(archivedNotes.count))") {
                onToggleArchived()
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 28, height: 28)
        }
        .menuStyle(.borderlessButton)
        // The label is the ellipsis; the system's own menu arrow beside it would make two.
        .menuIndicator(.hidden)
        .frame(width: 30, height: 30)
        .glassEffect(.regular.interactive(), in: Circle())
        .help("Archive and show archived notes")
        .accessibilityLabel("Archive and show archived notes")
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
        if isShowingArchived { return "archivebox" }
        return switch filterTab {
        case .open: "pencil.and.outline"
        case .fixed: "checkmark.circle"
        case .all: "note.text"
        }
    }

    private var emptyMessage: String {
        if isShowingArchived {
            return "No archived notes. Finished notes you archive from the Notes list show up here."
        }
        return switch filterTab {
        case .open:
            "Pause on a frame, draw, and press Return to add a note."
        case .fixed where !archivedNotes.isEmpty:
            "Nothing to check. Archived notes are under ⋯ → Show Archived."
        case .fixed:
            "Notes Claude has fixed show up here. Use Check Fixes to compare them before and after."
        case .all:
            "No notes on this film yet. Pause on a frame, draw, and press Return to add one."
        }
    }
}

// MARK: - Footer Bar

/// The buttons under the notes: Check Fixes, Send to Claude and the menu beside it.
struct NotesFooterBar: View {
    let fixedCount: Int
    let pendingSendCount: Int
    let importedCount: Int
    let copiedFeedback: Bool
    let onCheckFixes: () -> Void
    let onSendToClaude: () -> Void
    let onCopyAsMessage: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(sendTitle: sendButtonTitle)
            row(sendTitle: shortSendButtonTitle)
        }
    }

    /// The buttons under the notes. Every label is one line and keeps its width, so `ViewThatFits`
    /// can tell whether the row fits the panel.
    private func row(sendTitle: String) -> some View {
        HStack(spacing: Brand.Space.s8) {
            Button {
                onCheckFixes()
            } label: {
                HStack(spacing: Brand.Space.s4) {
                    Text("Check Fixes")
                        .lineLimit(1)
                    if fixedCount > 0 {
                        Text("\(fixedCount)")
                            .font(Brand.Font.mono(10, weight: .semibold))
                            .foregroundStyle(Brand.Colors.accent)
                            .padding(BrandChrome.Inset.countBadge)
                            .brandBadge(fill: Brand.Colors.accentSoft)
                    }
                }
            }
            .buttonStyle(BrandGlassCapsuleButtonStyle())
            .disabled(fixedCount == 0)
            .help("Review fixed notes (⌘⌥F)")

            Spacer(minLength: 4)

            HStack(spacing: Brand.Space.s4) {
                Button {
                    onSendToClaude()
                } label: {
                    Text(sendTitle)
                        .lineLimit(1)
                }
                .buttonStyle(BrandGlassPrimaryButtonStyle())
                .disabled(pendingSendCount == 0)
                .accessibilityLabel(sendButtonTitle)
                .help(
                    importedCount > 0
                        ? "Send all draft and reopened notes to Claude (⌘↩). Imported notes stay here until you confirm them."
                        : "Send all draft and reopened notes to Claude (⌘↩)"
                )

                Menu {
                    Button {
                        onCopyAsMessage()
                    } label: {
                        Label(
                            copiedFeedback ? "Copied" : "Copy as Message",
                            systemImage: copiedFeedback ? "checkmark" : "doc.on.doc"
                        )
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 28, height: 28)
                }
                .menuStyle(.borderlessButton)
                // The label is the chevron; the system's own menu arrow beside it made two.
                .menuIndicator(.hidden)
                .frame(width: 30, height: 30)
                .glassEffect(.regular.interactive(), in: Circle())
                .help("More send options")
                .accessibilityLabel("More send options")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// For when the full title doesn't fit beside "Check Fixes" and its count.
    private var shortSendButtonTitle: String {
        pendingSendCount == 0 ? "Send" : "Send \(pendingSendCount)"
    }

    private var sendButtonTitle: String {
        switch pendingSendCount {
        case 0: "Send to Claude"
        case 1: "Send 1 Note"
        default: "Send \(pendingSendCount) Notes"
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
                    Text("Pick any")
                        .font(.caption2)
                        .foregroundStyle(Brand.Colors.text2)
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
                                    .foregroundStyle(isSelected ? Brand.Colors.accent : Brand.Colors.text2)
                            }
                        }
                        .padding(.horizontal, Brand.Space.s12)
                        .padding(.vertical, Brand.Space.s8)
                        .background(
                            BrandChrome.rowShape()
                                .fill(isSelected ? Brand.Colors.accentSoft : Brand.Colors.surface)
                        )
                        .overlay(
                            BrandChrome.rowShape()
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
    let carried: CarriedNoteBadge?
    let isSelected: Bool
    /// This draft is in the composer being changed.
    let isEditing: Bool
    let canEdit: Bool
    /// A finished note: the card shows the archive button.
    let canArchive: Bool
    /// The card shows Reopen (and Approve on a fixed note).
    let canReopen: Bool
    /// The card is in the Archived view: Restore and Delete… instead of the note's own actions.
    let archivedMode: Bool
    let isReopening: Bool
    @Binding var reopenReplyText: String
    let onSelect: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onApprove: () -> Void
    let onConfirmImported: () -> Void
    let onBeginReopen: () -> Void
    let onCancelReopen: () -> Void
    let onCommitReopen: () -> Void
    let onArchive: () -> Void
    let onRestore: () -> Void
    let onDeleteArchived: () -> Void

    @State private var confirmingDelete = false

    /// Thumbnail files in order of preference: the annotated frame, the exact preview frame, then
    /// the shot thumbnail. `AsyncThumbnailImage` checks which exists off the main thread (P1).
    private var thumbnailCandidates: [URL] {
        let rev = shot?.previewRev ?? note.madeOnRev
        return [
            AppPaths.noteCompositedPNGURL(forMainBlendPath: film.mainBlendPath, noteId: note.id),
            AppPaths.shotFramePNGURL(
                forMainBlendPath: film.mainBlendPath,
                shotId: note.shotId,
                kind: .preview,
                revision: rev,
                blendFrame: note.blendFrame
            ),
        ]
    }

    /// The shot thumbnail lookup scans a folder, so it runs in the background too.
    private var thumbnailFallback: (@Sendable () -> URL?)? {
        guard let shot else { return nil }
        let film = film
        return { AppPaths.shotThumbnailPNGURL(for: film, shot: shot) }
    }

    /// Changes when one of the candidate files may have appeared (the annotated frame is written
    /// when Claude picks the note up; preview frames when a preview finishes).
    private var thumbnailReloadToken: String {
        "\(note.status.rawValue)|\(note.sentAt?.timeIntervalSince1970 ?? 0)|\(shot?.previewRev ?? -1)|\(shot?.finalRev ?? -1)"
    }

    private var metadataLine: String {
        let timecode = film.isVideo
            ? VideoTimecode.string(videoFrame: note.blendFrame, fps: film.fps)
            : film.frameRate.smpteTimecode(forFrameIndex: note.filmFrame)
        let framePart: String
        if let rangeEnd = note.rangeEnd, rangeEnd > note.blendFrame {
            framePart = "f \(note.blendFrame)–\(rangeEnd)"
        } else {
            framePart = "f \(note.blendFrame)"
        }
        let line = "\(shotName) · \(framePart) · \(timecode)"
        if archivedMode, let archivedAt = note.archivedAt {
            return line + " · archived \(archivedAt.formatted(Date.RelativeFormatStyle(presentation: .named)))"
        }
        return line
    }

    private var latestClaudeReply: NoteReply? {
        note.replies.last { $0.from == .claude }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s8) {
            // Top row: Thumbnail + metadata + status badge
            HStack(alignment: .top, spacing: Brand.Space.s8) {
                thumbnail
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
                        // Room for the buttons that sit over the card's top-right corner.
                        .padding(.trailing, cornerButtonsWidth)

                    HStack(spacing: Brand.Space.s4) {
                        NoteStatusBadge(status: note.status)

                        if isEditing {
                            Text("Editing")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Brand.Colors.accent)
                                .padding(BrandChrome.Inset.badge)
                                .brandBadge(fill: Brand.Colors.accentSoft)
                        }

                        if note.isVoiceNote {
                            HStack(spacing: 2) {
                                Image(systemName: "mic.fill")
                                    .font(.system(size: 9))
                                Text("Voice")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(Brand.Colors.text2)
                            .padding(BrandChrome.Inset.badge)
                            .brandBadge()
                            .help("Written down from what you said while the film played. Check the words before sending.")
                        }

                        if let carried {
                            Text("from \(carried.fromLabel)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Brand.Colors.text2)
                                .padding(BrandChrome.Inset.badge)
                                .brandBadge()
                                .help("Made on \(carried.ownerFilm?.name ?? carried.fromLabel); shown here at the matching frame")
                        }

                        if !note.drawing.isEmpty {
                            HStack(spacing: 2) {
                                Image(systemName: "scribble")
                                    .font(.system(size: 9))
                                Text("\(note.drawing.count)")
                                    .font(Brand.Font.mono(10))
                            }
                            .foregroundStyle(Brand.Colors.text2)
                            .padding(BrandChrome.Inset.badge)
                            .brandBadge()
                        }

                        Spacer()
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

            // The video's map changed after the note was sent: say where its frame comes from now.
            if let mapNotice = note.mapNotice, !mapNotice.isEmpty {
                Label {
                    Text(mapNotice)
                        .font(.caption)
                        .foregroundStyle(Brand.Colors.text2)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(BrandChrome.Status.warning)
                }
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
                .brandRow(fill: Brand.Colors.bg.opacity(0.6))
            }
        }
    }

    /// A video note shows its frame from the file (its annotated picture once Claude has it); a
    /// carried-over note shows this version's matching frame.
    @ViewBuilder
    private var thumbnail: some View {
        if film.isVideo {
            VideoFrameThumbnail(
                film: film,
                videoFrame: note.blendFrame,
                maxPixelSize: 160,
                preferredFile: carried == nil
                    ? AppPaths.noteCompositedPNGURL(forMainBlendPath: film.mainBlendPath, noteId: note.id)
                    : nil,
                placeholderSymbol: note.drawing.isEmpty ? "photo" : "pencil.tip",
                reloadToken: thumbnailReloadToken
            )
        } else {
            AsyncThumbnailImage(
                candidates: thumbnailCandidates,
                fallback: thumbnailFallback,
                maxPixelSize: 160,
                placeholderSymbol: note.drawing.isEmpty ? "photo" : "pencil.tip",
                reloadToken: thumbnailReloadToken
            )
        }
    }

    private var showsDeleteButton: Bool {
        !archivedMode && note.status == .draft && !note.isUnconfirmedImport
    }

    private var showsArchiveButton: Bool {
        canArchive && !archivedMode
    }

    /// Width of the edit, archive and delete buttons over the top-right corner (20 pt each, 2 apart).
    private var cornerButtonsWidth: CGFloat {
        let count = [canEdit, showsArchiveButton, showsDeleteButton].filter { $0 }.count
        return count == 0 ? 0 : CGFloat(count * 20 + (count - 1) * 2)
    }

    /// What VoiceOver reads for the card's select button (A1).
    private var accessibilitySummary: String {
        var parts = ["\(NoteStatusBadge.title(for: note.status)) \(note.isVoiceNote ? "voice note" : "note")", metadataLine]
        if let carried {
            parts.append("from \(carried.fromLabel)")
        }
        if let mapNotice = note.mapNotice, !mapNotice.isEmpty {
            parts.append(mapNotice)
        }
        if !note.text.isEmpty {
            parts.append(note.text)
        }
        if !note.drawing.isEmpty {
            parts.append(note.drawing.count == 1 ? "1 drawn shape" : "\(note.drawing.count) drawn shapes")
        }
        if let reply = latestClaudeReply {
            parts.append("Claude: \(reply.text)")
        }
        return parts.joined(separator: ". ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s8) {
            // The card's summary is a real button (A1): Tab reaches it with keyboard navigation
            // on, and VoiceOver announces it as a button that jumps to the note's frame.
            Button(action: onSelect) {
                summary
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilitySummary)
            .accessibilityHint("Shows the note's frame in the player")
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            // Changed datablocks badges
            if let datablocks = note.changedDatablocks, !datablocks.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Brand.Space.s4) {
                        ForEach(datablocks, id: \.self) { block in
                            Text(block)
                                .font(Brand.Font.mono(10))
                                .foregroundStyle(Brand.Colors.text2)
                                .padding(BrandChrome.Inset.badge)
                                .brandBadge()
                        }
                    }
                }
            }

            if note.isUnconfirmedImport && !archivedMode {
                ImportedNoteControls(onConfirm: onConfirmImported, onRemove: onDelete)
            }

            if archivedMode {
                archivedActions
            }

            // Inline Approve (fixed notes) / Reopen (fixed, noted and won't-fix notes, B18)
            if canReopen && !archivedMode {
                if isReopening {
                    VStack(alignment: .leading, spacing: Brand.Space.s8) {
                        TextField("What still needs fixing?", text: $reopenReplyText)
                            .textFieldStyle(.plain)
                            .font(.caption)
                            .padding(.horizontal, Brand.Space.s8)
                            .padding(.vertical, BrandChrome.Inset.controlVertical)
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
                        if note.status == .fixed {
                            Button(action: onApprove) {
                                Label("Approve", systemImage: "checkmark.circle")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                            .controlSize(.small)
                        }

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
            BrandChrome.rowShape()
                .fill(isSelected ? Brand.Colors.raised : Brand.Colors.raised.opacity(0.65))
        )
        .overlay(
            BrandChrome.rowShape()
                .strokeBorder(isSelected ? Brand.Colors.accent : Brand.Colors.line, lineWidth: isSelected ? 1.5 : 1)
        )
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 2) {
                if canEdit {
                    Button(action: onEdit) {
                        Image(systemName: "pencil")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(isEditing ? Brand.Colors.accent : Brand.Colors.text2)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Edit this draft: change its words, draw on its frame or set a range, then press Return")
                    .accessibilityLabel("Edit draft note")
                }
                if showsArchiveButton {
                    Button(action: onArchive) {
                        Image(systemName: "archivebox")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Brand.Colors.text2)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Archive this note. It stays with the film under ⋯ → Show Archived (undo with ⌘Z)")
                    .accessibilityLabel("Archive note")
                }
                if showsDeleteButton {
                    Button(action: onDelete) {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                            .foregroundStyle(BrandChrome.Status.destructive)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Delete draft note (undo with ⌘Z)")
                    .accessibilityLabel("Delete draft note")
                }
            }
            .padding(.top, Brand.Space.s8)
            .padding(.trailing, Brand.Space.s8)
        }
        .contentShape(BrandChrome.rowShape())
        .onTapGesture(perform: onSelect)
    }

    /// Restore and Delete… on a card in the Archived view.
    private var archivedActions: some View {
        HStack(spacing: Brand.Space.s8) {
            Button(action: onRestore) {
                Label("Restore", systemImage: "arrow.uturn.backward")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
            }
            .buttonStyle(BrandCapsuleSecondaryButtonStyle())
            .controlSize(.small)
            .help("Put this note back in the Notes list (undo with ⌘Z)")

            Button(role: .destructive) {
                confirmingDelete = true
            } label: {
                Label("Delete…", systemImage: "trash")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(BrandChrome.Status.destructive)
                    .lineLimit(1)
            }
            .buttonStyle(BrandCapsuleSecondaryButtonStyle())
            .controlSize(.small)
            .help("Delete this archived note for good")

            Spacer()
        }
        .confirmationDialog(
            "Delete this archived note?",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete Note", role: .destructive, action: onDeleteArchived)
        } message: {
            Text("Its pictures go to the Trash. This can't be undone.")
        }
    }
}

// MARK: - Imported Notes (S1)

/// Shown above the notes when some came with the film from another Mac or person.
private struct ImportedNotesBanner: View {
    let count: Int
    let onConfirmAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s8) {
            Label(
                count == 1 ? "1 imported note" : "\(count) imported notes",
                systemImage: "tray.and.arrow.down"
            )
            .font(.caption.weight(.semibold))
            .foregroundStyle(Brand.Colors.text)

            Text("These came with the film from another Mac or person. Claude won't see them until you confirm them.")
                .font(.caption)
                .foregroundStyle(Brand.Colors.text2)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Confirm All", action: onConfirmAll)
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                    .controlSize(.small)
                    .help("Treat all imported notes as your own so you can send them to Claude")
            }
        }
        .padding(Brand.Space.s12)
        .brandPanel(fill: Brand.Colors.raised)
    }
}

/// Badge and Confirm / Remove buttons on an imported note card.
private struct ImportedNoteControls: View {
    let onConfirm: () -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s8) {
            Label("Imported: not sent to Claude", systemImage: "tray.and.arrow.down")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(BrandChrome.Status.warning)
                .padding(BrandChrome.Inset.badge)
                .brandBadge()

            HStack(spacing: Brand.Space.s8) {
                Button(action: onConfirm) {
                    Label("Confirm", systemImage: "checkmark")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                .controlSize(.small)
                .help("Treat this note as your own so it can be sent to Claude")

                Button(action: onRemove) {
                    Label("Remove", systemImage: "trash")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                .controlSize(.small)
                .help("Delete this imported note")

                Spacer()
            }
        }
    }
}

// MARK: - Status Chip Badge

struct NoteStatusBadge: View {
    let status: NoteStatus

    private var label: String {
        Self.title(for: status)
    }

    static func title(for status: NoteStatus) -> String {
        switch status {
        case .draft: "Draft"
        case .sent: "Sent"
        case .working: "Working"
        case .fixed: "Fixed"
        case .approved: "Approved"
        case .reopened: "Reopened"
        case .question: "Question"
        case .wontfix: "Won't fix"
        case .noted: "Noted"
        }
    }

    private var foreground: Color {
        BrandChrome.Status.note(status)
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
            .padding(BrandChrome.Inset.badge)
            .brandBadge(fill: fill)
    }
}
