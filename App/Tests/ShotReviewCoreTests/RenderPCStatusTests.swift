import Foundation
import os
@testable import ShotReviewCore
import Testing

// Is the render PC usable? (Task 7 of the render PC plan.)

private struct FakeMounter: ShareMounting {
    let mounted: Bool
    var asked: OSAllocatedUnfairLock<[String]>? = nil
    func ensureMounted(sharePath: String, shareURL: String) async -> Bool {
        asked?.withLock { $0.append(shareURL) }
        return mounted
    }
}

private func checker(_ fake: FakeFlamenco, mounted: Bool = true, limit: Duration = .seconds(5)) -> RenderPCChecker {
    RenderPCChecker(makeClient: { _ in fake }, mounter: FakeMounter(mounted: mounted), limit: limit)
}

/// A PC where every check passes; each test breaks one thing.
private func healthyPC() -> FakeFlamenco {
    let fake = FakeFlamenco()
    fake.workerList = [FlamencoWorker(id: "w1", name: "render-pc", status: "awake")]
    fake.types = [
        FlamencoJobType(name: "shotreview-render", scriptVersion: FlamencoRenderExecutor.jobScriptVersion),
        FlamencoJobType(name: "shotreview-cleanup", scriptVersion: nil),
    ]
    fake.shaman = true
    return fake
}

@Suite("Render PC share location")
struct RenderPCShareLocationTests {
    @Test func smbSourcesMatchTheShareURLsHostAndShare() {
        let url = "smb://render-pc/Renders"
        #expect(NetFSShareMounter.sourceMatches("//duvan.urrea@render-pc/Renders", shareURL: url))
        #expect(NetFSShareMounter.sourceMatches("//render-pc/Renders", shareURL: url))
        #expect(NetFSShareMounter.sourceMatches("//GUEST:@RENDER-PC/renders", shareURL: url))
        #expect(NetFSShareMounter.sourceMatches("//me@render-pc/Renders", shareURL: "smb://someone@Render-PC/Renders/"))
        #expect(NetFSShareMounter.sourceMatches("//me@render-pc/My%20Renders", shareURL: "smb://render-pc/My%20Renders"))
        #expect(!NetFSShareMounter.sourceMatches("//me@render-pc/Other", shareURL: url))
        #expect(!NetFSShareMounter.sourceMatches("//me@other-pc/Renders", shareURL: url))
        #expect(!NetFSShareMounter.sourceMatches("//me@render-pc/Renders", shareURL: "afp://render-pc/Renders"))
        #expect(!NetFSShareMounter.sourceMatches("/dev/disk3s1", shareURL: url))
    }

    @Test func theMatchingSMBMountIsFoundWhereverItIs() {
        let mounts = [
            NetFSShareMounter.Mount(source: "/dev/disk3s1", mountPoint: "/", type: "apfs"),
            NetFSShareMounter.Mount(source: "//me@render-pc/Other", mountPoint: "/Volumes/Other", type: "smbfs"),
            NetFSShareMounter.Mount(source: "//duvan.urrea@render-pc/Renders", mountPoint: "/Volumes/Renders-1", type: "smbfs"),
        ]
        #expect(NetFSShareMounter.mountPoint(sharePath: "/Volumes/Renders", shareURL: "smb://render-pc/Renders", in: mounts)
            == "/Volumes/Renders-1")
        // The configured path wins when the share is mounted there.
        let both = mounts + [NetFSShareMounter.Mount(source: "//render-pc/Renders", mountPoint: "/Volumes/Renders", type: "smbfs")]
        #expect(NetFSShareMounter.mountPoint(sharePath: "/Volumes/Renders", shareURL: "smb://render-pc/Renders", in: both)
            == "/Volumes/Renders")
        // Same source, but not an SMB mount: not ours.
        let notSMB = [NetFSShareMounter.Mount(source: "//render-pc/Renders", mountPoint: "/Volumes/X", type: "nfs")]
        #expect(NetFSShareMounter.mountPoint(sharePath: "/Volumes/Renders", shareURL: "smb://render-pc/Renders", in: notSMB) == nil)
    }

    @Test func anAliasMountAtTheConfiguredPathIsFoundInTheTableWithoutTouchingIt() {
        // Mounted under another name for the server (an IP): no source matches, but something is mounted there.
        let alias = [NetFSShareMounter.Mount(source: "//me@10.0.0.5/Renders", mountPoint: "/Volumes/Renders", type: "smbfs")]
        let mounter = NetFSShareMounter(mounts: { alias })
        #expect(mounter.mountPoint(sharePath: "/Volumes/Renders", shareURL: "smb://render-pc/Renders") == "/Volumes/Renders")
        // The answer comes from the table only, never from statfs: "/" is a real mount point, but not in this table.
        let empty = NetFSShareMounter(mounts: { [] })
        #expect(empty.mountPoint(sharePath: "/", shareURL: "smb://render-pc/Renders") == nil)
        #expect(NetFSShareMounter(mounts: { alias }).mountPoint(sharePath: "/Volumes/Other", shareURL: "smb://render-pc/Renders") == nil)
    }
}

@Suite("Render PC status")
struct RenderPCStatusTests {
    @Test func unreachableWhenTheManagerDoesNotAnswer() async {
        let fake = healthyPC()
        fake.versionError = FlamencoError.unreachable("Render PC not reachable.")
        let status = await checker(fake).status(settings: RenderPCSettings())
        #expect(status == RenderPCStatus(state: .unreachable, detail: "Can't reach the render PC. Check that it's on and that Tailscale is running on both computers."))
        #expect(!fake.calls.contains("workers"))
    }

    @Test func workerAsleepWhenNoWorkerIsAwake() async {
        let fake = healthyPC()
        fake.workerList = [FlamencoWorker(id: "w1", name: "render-pc", status: "asleep")]
        let status = await checker(fake).status(settings: RenderPCSettings())
        #expect(status == RenderPCStatus(state: .workerAsleep, detail: "The render PC can't take renders yet. Start Flamenco on it, then press Check Again."))
    }

    @Test func needsSetupWhenTheJobTypeIsMissingOrOld() async {
        let missing = healthyPC()
        missing.types = [FlamencoJobType(name: "simple-blender-render", scriptVersion: nil)]
        let old = healthyPC()
        old.types = [FlamencoJobType(name: "shotreview-render", scriptVersion: FlamencoRenderExecutor.jobScriptVersion + 1)]
        for fake in [missing, old] {
            let status = await checker(fake).status(settings: RenderPCSettings())
            #expect(status == RenderPCStatus(state: .needsSetup, detail: "The render PC needs a one-time setup. Copy the setup folder to it and double-click Install Shot Review Jobs."))
        }
    }

    @Test func shamanOffWhenStorageIsOff() async {
        let fake = healthyPC()
        fake.shaman = false
        let status = await checker(fake).status(settings: RenderPCSettings())
        #expect(status.state == .shamanOff)
        #expect(!status.detail.isEmpty)
    }

    @Test func shareNotConnectedWhenTheMountFails() async {
        let fake = healthyPC()
        let status = await checker(fake, mounted: false).status(settings: RenderPCSettings())
        #expect(status == RenderPCStatus(state: .shareNotConnected, detail: "This Mac isn't connected to the render PC's Renders folder. Press Connect."))
    }

    @Test func busyWhenSomeoneElsesJobIsActiveOrQueued() async {
        let fake = healthyPC()
        fake.jobList = [
            FlamencoJob(id: "ours", name: "x", status: "active", type: "shotreview-render", metadata: ["submitter": "shot-review"]),
            FlamencoJob(id: "theirs", name: "y", status: "queued", type: "simple-blender-render", metadata: nil),
        ]
        let status = await checker(fake).status(settings: RenderPCSettings())
        #expect(status == RenderPCStatus(state: .busy, detail: "The render PC is busy with another render. Finals wait in line there; previews render on this Mac."))
    }

    @Test func readyWhenEverythingPasses() async {
        let fake = healthyPC()
        fake.jobList = [
            FlamencoJob(id: "ours", name: "x", status: "active", type: "shotreview-render", metadata: ["submitter": "shot-review"]),
            FlamencoJob(id: "old", name: "y", status: "completed", type: "simple-blender-render", metadata: nil),
        ]
        let status = await checker(fake).status(settings: RenderPCSettings())
        #expect(status.state == .ready)
    }

    @Test func busyBlocksPreviewsNotFinals() async {
        let fake = healthyPC()
        fake.jobList = [FlamencoJob(id: "theirs", name: "y", status: "active", type: "simple-blender-render")]
        let executor = FlamencoRenderExecutor(packer: FakePacker(), checker: checker(fake))
        #expect(await executor.availability(kind: .final, settings: AppSettings()) == .available)
        #expect(await executor.availability(kind: .preview, settings: AppSettings())
            == .unavailable(notice: "The render PC is busy with another render. Rendering on this Mac."))

        let asleep = healthyPC()
        asleep.workerList = []
        let sleepy = FlamencoRenderExecutor(packer: FakePacker(), checker: checker(asleep))
        #expect(await sleepy.availability(kind: .final, settings: AppSettings())
            == .unavailable(notice: "The render PC can't take renders yet. Rendering on this Mac."))
    }

    @Test func aCheckThatHangsGivesUpAtTheLimit() async {
        let fake = healthyPC()
        fake.hangVersion = true
        let started = ContinuousClock.now
        let status = await checker(fake, limit: .milliseconds(200)).status(settings: RenderPCSettings())
        #expect(status.state == .unreachable)
        #expect(ContinuousClock.now - started < .seconds(3))
    }

    // A3: the check mounts the share on the host the address names.
    @Test func theCheckMountsTheShareOnTheAddressHost() async throws {
        let asked = OSAllocatedUnfairLock<[String]>(initialState: [])
        let fake = healthyPC()
        let checker = RenderPCChecker(makeClient: { _ in fake }, mounter: FakeMounter(mounted: true, asked: asked))
        _ = await checker.status(settings: RenderPCSettings(address: "http://100.100.80.59:8080"))
        #expect(asked.withLock { $0 } == ["smb://100.100.80.59/Renders"])
    }
}
