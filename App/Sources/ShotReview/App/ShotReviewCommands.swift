import AppKit
import ShotReviewCore
import SwiftUI

/// The app's menu commands. Settings… (⌘,) comes from the `Settings` scene and Undo/Redo from
/// the standard Edit menu; Show/Hide Sidebar (⌃⌘S) from `SidebarCommands` (M5).
///
/// Plain-key shortcuts (no ⌘): Space, arrows, n, v, Return, 1-5, I, O and Esc. Their items are disabled
/// whenever `plainKeyShortcutsEnabled` is false (a sheet is up, another window is key, or a text
/// field is being edited), so the key goes to that text field or sheet instead (M7).
struct ShotReviewCommands: Commands {
    let viewModel: AppViewModel
    @Environment(\.openWindow) private var openWindow

    private var noFilm: Bool { viewModel.selectedFilm == nil }
    private var plainKeysOff: Bool { !viewModel.plainKeyShortcutsEnabled }

    var body: some Commands {
        SidebarCommands()

        CommandGroup(replacing: .newItem) {
            Button("Open Film…") {
                openWindow(id: ShotReviewWindowID.main)
                viewModel.openFilmPanel()
            }
            .keyboardShortcut("o", modifiers: .command)

            Divider()

            Button("Remove Film from Library…") {
                openWindow(id: ShotReviewWindowID.main)
                viewModel.filmPendingRemoval = viewModel.selectedFilm
            }
            .disabled(noFilm || viewModel.isPresentingSheet)
        }

        CommandMenu("Playback") {
            Button(viewModel.playerController.isPlaying ? "Pause" : "Play") {
                guard !isEditingTextField() else { return }
                viewModel.playerController.togglePlayPause()
            }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(plainKeysOff)

            Divider()

            Button("Step Back 1 Frame") {
                guard !isEditingTextField() else { return }
                viewModel.playerController.stepFrames(-1)
            }
            .keyboardShortcut(.leftArrow, modifiers: [])
            .disabled(plainKeysOff)

            Button("Step Forward 1 Frame") {
                guard !isEditingTextField() else { return }
                viewModel.playerController.stepFrames(1)
            }
            .keyboardShortcut(.rightArrow, modifiers: [])
            .disabled(plainKeysOff)

            Button("Step Back 10 Frames") {
                guard !isEditingTextField() else { return }
                viewModel.playerController.stepFrames(-10)
            }
            .keyboardShortcut(.leftArrow, modifiers: .shift)
            .disabled(plainKeysOff)

            Button("Step Forward 10 Frames") {
                guard !isEditingTextField() else { return }
                viewModel.playerController.stepFrames(10)
            }
            .keyboardShortcut(.rightArrow, modifiers: .shift)
            .disabled(plainKeysOff)

            Divider()

            Button("Previous Shot") {
                guard !isEditingTextField() else { return }
                viewModel.playerController.jumpToPreviousShot()
            }
            .keyboardShortcut(.upArrow, modifiers: [])
            .disabled(plainKeysOff)

            Button("Next Shot") {
                guard !isEditingTextField() else { return }
                viewModel.playerController.jumpToNextShot()
            }
            .keyboardShortcut(.downArrow, modifiers: [])
            .disabled(plainKeysOff)

            // A video renders nothing in Shot Review: its render items are hidden, not greyed.
            if viewModel.selectedFilm?.isVideo != true {
                Divider()

                Button("Re-render Current Shot Preview") {
                    viewModel.queuePreviewForCurrentShot()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(noFilm)

                Button("Render Final…") {
                    openWindow(id: ShotReviewWindowID.main)
                    viewModel.showingRenderFinalSheet = true
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(noFilm || viewModel.isPresentingSheet)
            }
        }

        CommandMenu("Notes") {
            Button("New Note Here") {
                guard !isEditingTextField() else { return }
                viewModel.focusNewNoteField()
            }
            .keyboardShortcut("n", modifiers: [])
            .disabled(plainKeysOff)

            // Draw, then Return: saves the note without clicking into the note field first. While the
            // field is being edited this item is off and the field's own Return saves the note.
            Button("Add Note") {
                guard !isEditingTextField() else { return }
                viewModel.playerController.pause()
                viewModel.addDraftNote()
            }
            .keyboardShortcut(.return, modifiers: [])
            .disabled(plainKeysOff || !viewModel.canAddDraftNote)

            // Talk while the film plays: Play also starts listening, and each phrase becomes a draft
            // note on the frames being watched. The same switch as the mic button beside Play.
            Button(viewModel.voiceNotes.isOn ? "Turn Off Voice Notes" : "Turn On Voice Notes") {
                guard !isEditingTextField() else { return }
                viewModel.toggleVoiceNotes()
            }
            .keyboardShortcut("v", modifiers: [])
            .disabled(plainKeysOff)

            Divider()

            Button("Pin Tool") { selectTool(.pin) }
                .keyboardShortcut("1", modifiers: [])
                .disabled(plainKeysOff)

            Button("Arrow Tool") { selectTool(.arrow) }
                .keyboardShortcut("2", modifiers: [])
                .disabled(plainKeysOff)

            Button("Box Tool") { selectTool(.box) }
                .keyboardShortcut("3", modifiers: [])
                .disabled(plainKeysOff)

            Button("Ellipse Tool") { selectTool(.ellipse) }
                .keyboardShortcut("4", modifiers: [])
                .disabled(plainKeysOff)

            Button("Pen Tool") { selectTool(.pen) }
                .keyboardShortcut("5", modifiers: [])
                .disabled(plainKeysOff)

            Divider()

            // Frame range without dragging (A2): mark the start, move to the end, set the end.
            Button("Set Range Start at Playhead") {
                guard !isEditingTextField() else { return }
                viewModel.markRangeStartAtPlayhead()
            }
            .keyboardShortcut("i", modifiers: [])
            .disabled(plainKeysOff || !viewModel.canMarkRangeStart)

            Button("Set Range End at Playhead") {
                guard !isEditingTextField() else { return }
                viewModel.setRangeEndAtPlayhead()
            }
            .keyboardShortcut("o", modifiers: [])
            .disabled(plainKeysOff || viewModel.rangeEndCandidate == nil)

            Button("Cancel Drawing") {
                viewModel.clearDraftDrawing()
            }
            .keyboardShortcut(.escape, modifiers: [])
            .disabled(
                plainKeysOff
                    || (viewModel.draftShapes.isEmpty && viewModel.draftRangeEnd == nil
                        && viewModel.draftRangeStartMark == nil && viewModel.editingNoteId == nil)
            )

            Divider()

            Button("Send to Claude") {
                if let film = viewModel.selectedFilm {
                    viewModel.sendNotes(for: film.id)
                }
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(viewModel.selectedFilm.map { viewModel.pendingSendCount(for: $0.id) == 0 } ?? true)

            Button("Check Fixes") {
                openWindow(id: ShotReviewWindowID.main)
                viewModel.showingCheckFixesSheet = true
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            .disabled(
                viewModel.isPresentingSheet
                    || (viewModel.selectedFilm.map { viewModel.fixedNotes(for: $0.id).isEmpty } ?? true)
            )

            Divider()

            // Same confirmation as the ⋯ item in the Notes panel: the panel opens it.
            Button("Archive Done Notes…") {
                openWindow(id: ShotReviewWindowID.main)
                // False first, so a stale true still counts as a change.
                viewModel.confirmArchiveAllRequested = false
                viewModel.confirmArchiveAllRequested = true
            }
            .keyboardShortcut(.delete, modifiers: [.command, .option])
            .disabled(
                viewModel.isPresentingSheet
                    || (viewModel.selectedFilm.map { viewModel.doneNotesShown(for: $0.id).isEmpty } ?? true)
            )

            Button(viewModel.showingArchivedNotes ? "Show Notes" : "Show Archived Notes") {
                openWindow(id: ShotReviewWindowID.main)
                viewModel.showingArchivedNotes.toggle()
            }
            .disabled(noFilm)
        }
    }

    private func selectTool(_ tool: DrawingShapeKind) {
        guard !isEditingTextField() else { return }
        viewModel.selectDrawingTool(tool)
    }

    /// Second line of defence for M7: if an item fires anyway while text is being edited, do nothing.
    @MainActor
    private func isEditingTextField() -> Bool {
        NSApp.keyWindow?.firstResponder is NSText
    }
}

enum ShotReviewWindowID {
    static let main = "main"
}
