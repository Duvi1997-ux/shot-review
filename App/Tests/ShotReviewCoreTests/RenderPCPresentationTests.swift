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
