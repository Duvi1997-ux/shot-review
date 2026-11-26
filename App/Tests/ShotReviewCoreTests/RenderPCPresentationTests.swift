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
        #expect(RenderPCState.workerAsleep.tone == .neutral)
        #expect(RenderPCState.needsSetup.tone == .neutral)
        #expect(RenderPCState.shareNotConnected.tone == .neutral)
    }

    @Test func onlySetupAndShareOfferAFix() {
        #expect(RenderPCState.needsSetup.fixAction == .showSetupFile)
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
