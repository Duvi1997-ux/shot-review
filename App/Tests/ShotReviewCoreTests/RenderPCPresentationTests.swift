@testable import ShotReviewCore
import Testing

// What the app shows for the render PC (Task 9): the pure mappings behind Settings, the Renders list
// and the Render Final sheet. The app target itself is an executable and not reachable from tests.

@Suite("Render PC presentation")
struct RenderPCPresentationTests {
    @Test func toneFollowsTheState() {
        #expect(RenderPCState.ready.tone == .success)
        #expect(RenderPCState.busy.tone == .warning)
        #expect(RenderPCState.unreachable.tone == .problem)
        #expect(RenderPCState.shamanOff.tone == .problem)
        // B5: every state that keeps the PC from rendering is amber at least; grey is only for "checking".
        #expect(RenderPCState.workerAsleep.tone == .warning)
        #expect(RenderPCState.needsSetup.tone == .warning)
        #expect(RenderPCState.shareNotConnected.tone == .warning)
    }

    @Test func onlySetupAndShareOfferAFix() {
        #expect(RenderPCState.needsSetup.fixAction == .showSetupFolder)
        #expect(RenderPCState.shareNotConnected.fixAction == .connectShare)
        for state in [RenderPCState.ready, .busy, .unreachable, .workerAsleep, .shamanOff] {
            #expect(state.fixAction == nil)
        }
    }

    @Test func finalsCanGoToAReadyOrBusyPC() {
        #expect(RenderPCState.ready.acceptsFinals)
        #expect(RenderPCState.busy.acceptsFinals)
        for state in [RenderPCState.unreachable, .workerAsleep, .needsSetup, .shamanOff, .shareNotConnected] {
            #expect(!state.acceptsFinals)
        }
    }

    @Test func stageReplacesTheETA() {
        #expect(RenderPCPresentation.progressTrailingText(stage: "Sending scene 45%", etaText: "ETA ~2m") == "Sending scene 45%")
        #expect(RenderPCPresentation.progressTrailingText(stage: nil, etaText: "ETA ~2m") == "ETA ~2m")
        #expect(RenderPCPresentation.progressTrailingText(stage: "", etaText: "ETA ~2m") == "ETA ~2m")
        #expect(RenderPCPresentation.progressTrailingText(stage: nil, etaText: nil) == nil)
    }

    @Test func speechNamesKindMachineAndStage() {
        #expect(RenderPCPresentation.jobSpeech(kind: .final, target: .renderPC, stage: "Sending scene 45%")
            == "Final render, Render PC, sending scene 45 percent")
        #expect(RenderPCPresentation.jobSpeech(kind: .preview, target: .thisMac, stage: nil) == "Preview render")
        #expect(RenderPCPresentation.jobSpeech(kind: .final, target: .renderPC, stage: "Waiting in line on the render PC")
            == "Final render, Render PC, waiting in line on the render PC")
        // B9: the version, and for this Mac the priority, are read too.
        #expect(RenderPCPresentation.jobSpeech(kind: .final, revision: 2, target: .renderPC, priority: .background, stage: nil)
            == "Final render version 2, Render PC")
        #expect(RenderPCPresentation.jobSpeech(kind: .preview, revision: 3, target: .thisMac, priority: .background, stage: nil)
            == "Preview render version 3, Background priority")
    }

    // A5: the setup button selects every file the installer needs.
    @Test func theSetupFolderHasEveryInstallerFile() {
        #expect(RenderPCPresentation.setupFileNames == [
            "Install Shot Review Jobs.cmd", "install-shotreview-jobs.ps1", "shotreview_render.js", "shotreview_cleanup.js",
        ])
        #expect(RenderPCPresentation.setupFileURLs().count == 4)
    }

    // A6, B6, B11: what the status row and the final sheet say.
    @Test func statusAndFinalSheetTexts() {
        let down = RenderPCStatus(.unreachable)
        #expect(RenderPCPresentation.statusText(status: down, hasChecked: true, isChecking: false) == down.detail)
        #expect(RenderPCPresentation.statusText(status: down, hasChecked: true, isChecking: true) == "Checking the render PC…")
        #expect(RenderPCPresentation.statusText(status: nil, hasChecked: true, isChecking: false)
            == "Render PC isn't available in this version of Shot Review.")
        #expect(RenderPCPresentation.finalSheetNote(status: RenderPCStatus(.ready), hasChecked: true) == nil)
        #expect(RenderPCPresentation.finalSheetNote(status: down, hasChecked: true)?.hasSuffix("This final will render on this Mac.") == true)
        #expect(RenderPCPresentation.finalSheetNote(status: nil, hasChecked: true)
            == "Render PC isn't available in this version of Shot Review. This final will render on this Mac.")
        #expect(RenderPCPresentation.finalSheetNote(status: nil, hasChecked: false) == "Checking the render PC…")
        #expect(RenderPCPresentation.finalSheetNote(status: RenderPCStatus(.busy), hasChecked: true) == RenderPCStatus(.busy).detail)
    }

    // A6: nothing the user reads names Flamenco's parts; each status ends with what to do.
    @Test func statusTextsUsePlainWords() {
        let states: [RenderPCState] = [.ready, .busy, .unreachable, .workerAsleep, .needsSetup, .shamanOff, .shareNotConnected]
        for state in states {
            let detail = RenderPCStatus(state).detail
            let notice = "\(state.reason) Rendering on this Mac."
            for text in [detail, notice] {
                for word in ["worker", "Worker", "Shaman", "job script", "Manager"] {
                    #expect(!text.contains(word), "\(state): \(text)")
                }
                #expect(!text.contains("—"))
            }
            #expect(state == .ready || state.nextStep != nil)
        }
    }
}

@Suite("Render PC settings editing")
struct RenderPCEditingTests {
    @Test func onlyTheLatestCheckCounts() {
        var gate = LatestRequestGate()
        let first = gate.begin()
        let second = gate.begin()
        // The first check answers last: it must not overwrite the second, nor end "checking".
        #expect(!gate.isLatest(first))
        #expect(gate.isLatest(second))
    }

    @Test func aCommitNeedsAChangeAndNoSaveInFlight() {
        #expect(RenderPCFieldEditing.shouldSave(draft: "http://a:1", saved: "http://b:1", inFlight: false))
        #expect(!RenderPCFieldEditing.shouldSave(draft: "http://b:1", saved: "http://b:1", inFlight: false))
        // Return already started this save; the focus loss right after must not start a second one.
        #expect(!RenderPCFieldEditing.shouldSave(draft: "http://a:1", saved: "http://b:1", inFlight: true))
        #expect(!RenderPCFieldEditing.shouldSave(draft: "  ", saved: "http://b:1", inFlight: false))
    }

    @Test func theFieldShowsWhatTheHubSaved() {
        // Saved or rejected: the field shows the hub's value, not the app's possibly stale copy.
        #expect(RenderPCFieldEditing.draftAfterSave(submitted: "http://a:1", currentDraft: "http://a:1", saved: "http://a:1")
            == "http://a:1")
        #expect(RenderPCFieldEditing.draftAfterSave(submitted: "nope", currentDraft: "nope", saved: "http://b:1")
            == "http://b:1")
        // Typed on while the save ran: keep the new typing for the next commit.
        #expect(RenderPCFieldEditing.draftAfterSave(submitted: "http://a:1", currentDraft: "http://a:12", saved: "http://a:1")
            == "http://a:12")
    }
}
