import Foundation
import ShotReviewCore
import Testing

@Suite("RenderPCModels")
struct RenderPCModelsTests {
    private func makeHub() async throws -> (HubService, URL) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("shotreview-rpcmodels-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let hub = HubService(paths: AppPaths(appSupportDir: tmp))
        await hub.loadStateWithoutHTTP(startRenderProcessing: false)
        return (hub, tmp)
    }

    @Test func oldJobsJSONDecodesAsThisMac() throws {
        let json = """
        {"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","filmId":"6F9619FF-8B86-D011-B42D-00C04FC964F0",
         "shotId":"6F9619FF-8B86-D011-B42D-00C04FC964F1","shotName":"sh010","kind":"final","revision":3,
         "status":"completed","priority":"background","totalFrames":48,"completedFrames":48,
         "createdAt":"2026-01-01T00:00:00Z"}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let job = try decoder.decode(RenderJob.self, from: Data(json.utf8))
        #expect(job.target == .thisMac)
        #expect(job.remoteJobId == nil)
        #expect(job.remoteAttempt == 0)
        #expect(job.stage == nil)
        #expect(job.notice == nil)
        #expect(job.renderPCLogExcerpt == nil)
        #expect(job.shotName == "sh010")
    }

    @Test func jobEncodesRenderedOnKey() throws {
        var job = RenderJob(filmId: UUID(), shotId: UUID(), shotName: "sh010", kind: .final, revision: 1, totalFrames: 10)
        job.target = .renderPC
        job.remoteJobId = "abc"
        let data = try JSONEncoder().encode(job)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"renderedOn\":\"render-pc\""))
        #expect(!text.contains("\"target\""))
        let back = try JSONDecoder().decode(RenderJob.self, from: data)
        #expect(back == job)
    }

    @Test func oldSettingsJSONGetsDefaults() throws {
        let json = #"{"blenderPath":"/Applications/Blender.app/Contents/MacOS/Blender","defaultPreviewSettings":{"engine":"eevee","percent":75,"samples":16},"finalPriority":"background","previewPriority":"normal"}"#
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        #expect(settings.previewTarget == .thisMac)
        #expect(settings.finalTarget == .renderPC)
        #expect(settings.renderPC == RenderPCSettings())
        #expect(settings.renderPC.address == "http://render-pc:8080")
        #expect(settings.renderPC.sharePath == "/Volumes/Renders")
        #expect(settings.renderPC.shareURL == "smb://render-pc/Renders")
        #expect(settings.renderPC.rendersRoot == "D:/Flamenco/renders")
        #expect(settings.finalPriority == .background)
        #expect(RenderTarget.renderPC.displayName == "Render PC")
        #expect(RenderTarget.thisMac.displayName == "This Mac")
    }

    @Test func patchRejectsBadAddress() async throws {
        let (hub, tmp) = try await makeHub()
        defer { try? FileManager.default.removeItem(at: tmp) }
        for bad in ["render-pc", "ftp://x", "", "http://"] {
            await #expect(throws: HubServiceError.self) {
                _ = try await hub.updateSettings(PatchSettingsRequest(renderPCAddress: bad))
            }
        }
        let ok = try await hub.updateSettings(PatchSettingsRequest(renderPCAddress: "  http://100.100.80.59:8080/ "))
        #expect(ok.renderPC.address == "http://100.100.80.59:8080")
        #expect(await hub.getSettings().renderPC.address == "http://100.100.80.59:8080")
    }

    @Test func patchUpdatesTargets() async throws {
        let (hub, tmp) = try await makeHub()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let updated = try await hub.updateSettings(PatchSettingsRequest(
            previewTarget: .renderPC,
            finalTarget: .thisMac,
            renderPCSharePath: "/Volumes/Other",
            renderPCRendersRoot: "E:/Renders"
        ))
        #expect(updated.previewTarget == .renderPC)
        #expect(updated.finalTarget == .thisMac)
        #expect(updated.renderPC.sharePath == "/Volumes/Other")
        #expect(updated.renderPC.rendersRoot == "E:/Renders")
        // Persisted: a fresh hub on the same folder sees it.
        let reloaded = HubService(paths: AppPaths(appSupportDir: tmp))
        await reloaded.loadStateWithoutHTTP(startRenderProcessing: false)
        #expect(await reloaded.getSettings().previewTarget == .renderPC)
        #expect(await reloaded.getSettings().renderPC.rendersRoot == "E:/Renders")
    }

    // A7: text from the render PC's log is kept short, on one line, with no control characters.
    @Test func renderPCLogExcerptIsShortOneLineAndPlain() throws {
        #expect(RenderJob.renderPCLogExcerpt(from: "Render PC has Blender 5.2,\nthis Mac has 5.3.") == "Render PC has Blender 5.2, | this Mac has 5.3.")
        #expect(RenderJob.renderPCLogExcerpt(from: "a\r\nb\u{1B}[31mc\u{7}\td") == "a | b[31mc d")
        #expect(RenderJob.renderPCLogExcerpt(from: String(repeating: "x", count: 900))?.count == 300)
        #expect(RenderJob.renderPCLogExcerpt(from: " \n\u{0} ") == nil)

        var job = RenderJob(filmId: UUID(), shotId: UUID(), shotName: "sh010", kind: .final, revision: 1, totalFrames: 2)
        job.renderPCLogExcerpt = "Render PC has Blender 5.2, this Mac has 5.3."
        let data = try JSONEncoder().encode(job)
        #expect(String(decoding: data, as: UTF8.self).contains("\"renderPCLogExcerpt\""))
        #expect(try JSONDecoder().decode(RenderJob.self, from: data).renderPCLogExcerpt == job.renderPCLogExcerpt)
    }

    // A3: the share is found on the host the address names, unless a share address was set on purpose.
    @Test func shareURLFollowsTheAddressHost() {
        #expect(RenderPCSettings().effectiveShareURL == "smb://render-pc/Renders")
        #expect(RenderPCSettings(address: "http://100.100.80.59:8080").effectiveShareURL == "smb://100.100.80.59/Renders")
        #expect(RenderPCSettings(address: "http://render-pc.tail1234.ts.net:8080/").effectiveShareURL
            == "smb://render-pc.tail1234.ts.net/Renders")
        #expect(RenderPCSettings(address: "http://[fd7a::1]:8080").effectiveShareURL == "smb://[fd7a::1]/Renders")
        #expect(RenderPCSettings(address: "not an address").effectiveShareURL == "smb://render-pc/Renders")
        #expect(RenderPCSettings(address: "http://100.1.2.3:8080", shareURL: "smb://nas/Frames").effectiveShareURL
            == "smb://nas/Frames")
    }

    // A3: the Frames share field takes a folder under /Volumes only.
    @Test func sharePathMustBeAFolderUnderVolumes() async throws {
        let (hub, tmp) = try await makeHub()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let message = "Enter the folder where the Renders share appears on this Mac, like /Volumes/Renders."
        for bad in ["", "   ", "Renders", "/Users/me/Renders", "/Volumes/", "/Volumes", "/Volumes/../etc", "~/Renders"] {
            do {
                _ = try await hub.updateSettings(PatchSettingsRequest(renderPCSharePath: bad))
                Issue.record("accepted \(bad)")
            } catch {
                #expect(error.localizedDescription == message)
            }
        }
        #expect(await hub.getSettings().renderPC.sharePath == "/Volumes/Renders")
        let ok = try await hub.updateSettings(PatchSettingsRequest(renderPCSharePath: "  /Volumes/Renders-1/ "))
        #expect(ok.renderPC.sharePath == "/Volumes/Renders-1")
    }
}
