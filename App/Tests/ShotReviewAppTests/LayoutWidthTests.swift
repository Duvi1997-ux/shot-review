import AppKit
import ShotReviewCore
import SwiftUI
import Testing

@testable import ShotReview

// Switching to the "S4 split" shot of a mapped video used to reflow the whole window: the source
// badge in the transport bar (`ONER_final.blend f 540 (S4L nightstand / S4R desk-wall)`) kept its
// frame and labels whole in every layout it tried, so its smallest width grew with the labels.
// That pushed the player column wider than its slot, the row overflowed the window on both sides,
// the sidebar's text was cut off on the left and the Notes panel hung off the right edge.
//
// These tests measure the narrowest width a view accepts. It must not depend on the length of a
// shot name, file name or label, and the player column must fit its slot in the smallest window.

private let longLabelA = "S4L nightstand with a camera label that goes on and on and on"
private let longLabelB = "S4R desk-wall with another camera label that never seems to end"

/// A .blend film: two shots, the second with a very long name.
@MainActor
private func makeBlendFilm() -> Film {
    let names = ["ONER", "S4 split (S4L nightstand / S4R desk-wall) with a name that goes on and on and on"]
    let shots = names.enumerated().map { index, name in
        Shot(
            name: name,
            order: index,
            blendFile: "Layout.blend",
            scene: "Scene",
            frameStart: 1 + index * 100,
            frameEnd: 100 + index * 100
        )
    }
    return Film(
        name: "Layout",
        mainBlendPath: "/tmp/shotreview-layout-tests/Layout.blend",
        folder: "/tmp/shotreview-layout-tests",
        shots: shots
    )
}

/// A mapped video like Duvan's Voltik film: ONER 1–539, then a split screen with two labelled sources.
@MainActor
private func makeVideoFilm(labelA: String, labelB: String) -> Film {
    let blend = "/tmp/shotreview-layout-tests/3D/final/ONER_final_with_a_long_file_name.blend"
    let map = VideoMap(segments: [
        VideoMapSegment(name: "ONER", videoStart: 1, videoEnd: 539, sources: [
            VideoMapSource(blend: blend, blendStart: 1),
        ]),
        VideoMapSegment(name: "S4 split", videoStart: 540, videoEnd: 700, sources: [
            VideoMapSource(label: labelA, blend: blend, blendStart: 540, region: [0, 0, 0.5, 1]),
            VideoMapSource(label: labelB, blend: blend, blendStart: 540, region: [0.5, 0, 0.5, 1]),
        ]),
    ])
    let info = VideoInfo(
        frameCount: 700, fps: 24, fpsBase: 1.001, width: 1920, height: 1080,
        fileSize: 1, modifiedAt: Date(timeIntervalSince1970: 0)
    )
    return Film(
        name: "Layout_video",
        mainBlendPath: "/tmp/shotreview-layout-tests/Layout_video.mp4",
        folder: "/tmp/shotreview-layout-tests",
        shots: VideoSourceResolver.tiledShots(map: map, videoFrameCount: 700, existing: []),
        kind: .video,
        video: VideoItemInfo(info: info, map: map)
    )
}

/// The narrowest width SwiftUI will lay `view` out in, measured by offering it almost nothing.
@MainActor
private func minimumWidth(of view: some View) -> CGFloat {
    let controller = NSHostingController(rootView: view)
    return controller.sizeThatFits(in: CGSize(width: 10, height: 700)).width
}

@MainActor
private func playerColumn(film: Film, onShot shotIndex: Int, editing editingNote: Note? = nil) -> some View {
    let controller = PlayerController()
    controller.sync(film: film)
    controller.jumpToShot(film.shots[shotIndex].id)
    return PlayerAndCanvasView(
        film: film,
        playerController: controller,
        notes: [],
        selectedNoteId: nil,
        activeTool: .constant(.pin),
        activeColor: .constant(.accent),
        draftShapes: [],
        draftNoteText: .constant(editingNote?.text ?? ""),
        draftRangeEnd: .constant(editingNote?.rangeEnd),
        editingNote: editingNote,
        noteFieldFocusTrigger: 0,
        activeJobForFilm: nil,
        waitingOnFinalDescription: nil,
        onPauseFinal: {},
        onRenderPreviews: {},
        onAddDraftNote: {},
        onSelectNote: { _ in },
        onCommitShape: { _ in },
        onUndoShape: {},
        onClearShapes: {}
    )
}

@MainActor
@Suite("Window layout does not depend on name lengths")
struct LayoutWidthTests {
    @Test("Video: the player column is no wider on a split shot with long labels")
    func videoPlayerColumnIgnoresLabelLength() {
        let film = makeVideoFilm(labelA: longLabelA, labelB: longLabelB)
        let onPlainShot = minimumWidth(of: playerColumn(film: film, onShot: 0))
        let onSplitShot = minimumWidth(of: playerColumn(film: film, onShot: 1))
        #expect(onSplitShot == onPlainShot)
    }

    @Test("Video: Duvan's real split labels fit the column's narrowest width")
    func videoPlayerColumnFitsNarrowestColumn() {
        let real = makeVideoFilm(labelA: "S4L nightstand", labelB: "S4R desk-wall")
        #expect(minimumWidth(of: playerColumn(film: real, onShot: 1)) <= PlayerColumnLayout.minWidth)
        let long = makeVideoFilm(labelA: longLabelA, labelB: longLabelB)
        #expect(minimumWidth(of: playerColumn(film: long, onShot: 1)) <= PlayerColumnLayout.minWidth)
    }

    @Test(".blend film: the player column is no wider on a shot with a long name")
    func blendPlayerColumnIgnoresShotNameLength() {
        let film = makeBlendFilm()
        let onShortShot = minimumWidth(of: playerColumn(film: film, onShot: 0))
        let onLongShot = minimumWidth(of: playerColumn(film: film, onShot: 1))
        #expect(onLongShot == onShortShot)
        #expect(onLongShot <= PlayerColumnLayout.minWidth)
    }

    @Test("The framed player column asks for one fixed width, whatever is inside it")
    func framedColumnHasFixedMinimumWidth() {
        let video = makeVideoFilm(labelA: longLabelA, labelB: longLabelB)
        #expect(minimumWidth(of: playerColumn(film: video, onShot: 1).playerColumnFrame()) == PlayerColumnLayout.minWidth)
        // Even content that refuses to shrink can't widen the column.
        let stubborn = Text(String(repeating: "wide ", count: 200)).fixedSize()
        #expect(minimumWidth(of: stubborn.playerColumnFrame()) == PlayerColumnLayout.minWidth)
    }

    @Test("The smallest window has room for the sidebar at its widest, the player column and the Notes panel")
    func smallestWindowFitsEveryColumn() {
        // Sidebar (up to 320) + detail padding (2 × 24) + player column + gap (16) + Notes (320).
        let needed = MainWindowLayout.sidebarMaxWidth + 48 + PlayerColumnLayout.minWidth + 16 + MainWindowLayout.notesPanelWidth
        #expect(needed <= MainWindowLayout.minWidth)
        #expect(MainWindowLayout.minWidth == 1124)
    }
}

// MARK: - Room For Words

/// Every `NSTextField` under `view`, however deep.
@MainActor
private func textFields(in view: NSView) -> [NSTextField] {
    view.subviews.flatMap { subview in
        (subview as? NSTextField).map { [$0] } ?? textFields(in: subview)
    }
}

/// Lays `view` out in a window of `size` that is never shown.
@MainActor
private func hosted(_ view: some View, size: CGSize) -> NSWindow {
    let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    host.frame = CGRect(origin: .zero, size: size)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    return window
}

/// Height of the Notes panel's footer in the room the panel gives it (320 pt less 12 pt each side).
@MainActor
private func footerHeight(fixedCount: Int, pendingSendCount: Int) -> CGFloat {
    let footer = NotesFooterBar(
        fixedCount: fixedCount,
        pendingSendCount: pendingSendCount,
        importedCount: 0,
        copiedFeedback: false,
        onCheckFixes: {},
        onSendToClaude: {},
        onCopyAsMessage: {}
    )
    let width = MainWindowLayout.notesPanelWidth - 24
    return NSHostingController(rootView: footer.frame(width: width)).sizeThatFits(in: CGSize(width: width, height: 10)).height
}

@MainActor
@Suite("Words keep their room")
struct RoomForWordsTests {
    /// The player column in Duvan's window: 1266 wide, sidebar 295, padding 2 × 24, gap 16, Notes 320.
    private static let duvansColumn = CGSize(width: 587, height: 640)

    @Test("Editing a voice note with a frame range leaves a note field wide enough to read a sentence in")
    func noteFieldKeepsItsWidthWhileEditing() throws {
        let film = makeVideoFilm(labelA: "S4L nightstand", labelB: "S4R desk-wall")
        let shot = film.shots[0]
        let voiceNote = Note(
            shotId: shot.id, blendFrame: 121, filmFrame: 120, rangeEnd: 278,
            text: "Move the camera a little to the left, and slow the whole move down.", madeByVoice: true
        )
        let window = hosted(playerColumn(film: film, onShot: 0, editing: voiceNote), size: Self.duvansColumn)
        let content = try #require(window.contentView)
        let field = try #require(textFields(in: content).first { $0.isEditable })
        // On one row with the drawing tools it was 64 pt: about eight letters.
        #expect(field.frame.width >= 250)
    }

    @Test("Without a note being edited the note field spans the row")
    func noteFieldSpansTheRow() throws {
        let film = makeVideoFilm(labelA: "S4L nightstand", labelB: "S4R desk-wall")
        let window = hosted(playerColumn(film: film, onShot: 0), size: Self.duvansColumn)
        let content = try #require(window.contentView)
        let field = try #require(textFields(in: content).first { $0.isEditable })
        #expect(field.frame.width >= 400)
    }

    @Test("The Send button stays on one line beside \"Check Fixes\" and its count")
    func sendButtonDoesNotWrap() {
        let oneLine = footerHeight(fixedCount: 0, pendingSendCount: 0)
        // "Check Fixes 14" + "Send to Claude" is wider than the panel: the title used to wrap.
        #expect(footerHeight(fixedCount: 14, pendingSendCount: 0) == oneLine)
        #expect(footerHeight(fixedCount: 14, pendingSendCount: 12) == oneLine)
        #expect(footerHeight(fixedCount: 123, pendingSendCount: 123) == oneLine)
        #expect(oneLine < 40)
    }
}

// MARK: - Notes Panel Header

/// The Notes panel with `noteCount` notes on a .blend film, `archivedCount` of them archived.
@MainActor
private func notesPanel(noteCount: Int, archiveAllCount: Int, archivedCount: Int, showingArchived: Bool) -> some View {
    let film = makeBlendFilm()
    let shot = film.shots[1]
    let statuses: [NoteStatus] = [.draft, .sent, .fixed, .approved]
    let notes = (0..<noteCount).map { index in
        Note(
            shotId: shot.id, blendFrame: 101 + index, filmFrame: 100 + index,
            text: "Note \(index): move the lamp a little to the left.", status: statuses[index % statuses.count]
        )
    }
    let archived = (0..<archivedCount).map { index in
        Note(
            shotId: shot.id, blendFrame: 101 + index, filmFrame: 100 + index,
            text: "Archived \(index)", status: .approved, archivedAt: Date(timeIntervalSinceNow: -86_400)
        )
    }
    return NotesPanelView(
        film: film,
        notes: notes,
        pendingSendCount: 12,
        channel: ChannelState(),
        selectedNoteId: nil,
        copiedFeedback: false,
        onSelectNote: { _ in },
        onDeleteNote: { _ in },
        onApproveNote: { _ in },
        onReopenNote: { _, _ in },
        onConfirmImported: { _ in },
        onAnswerQuestion: { _, _ in },
        onSendToClaude: {},
        onCopyAsMessage: {},
        onCheckFixes: {},
        archivedNotes: archived,
        isShowingArchived: showingArchived,
        canArchiveNote: { $0.status == .approved },
        archiveAllCount: archiveAllCount
    )
}

@MainActor
@Suite("Notes panel header")
struct NotesPanelHeaderTests {
    @Test("The ⋯ menu beside the count doesn't widen the 320 pt Notes panel")
    func notesPanelHeaderFitsAt320() {
        let width = MainWindowLayout.notesPanelWidth
        for showingArchived in [false, true] {
            let panel = notesPanel(noteCount: 60, archiveAllCount: 52, archivedCount: 12, showingArchived: showingArchived)
            let controller = NSHostingController(rootView: panel)
            let fitting = controller.sizeThatFits(in: CGSize(width: width, height: 800))
            #expect(fitting.width <= width, "showingArchived: \(showingArchived)")
        }
    }
}
