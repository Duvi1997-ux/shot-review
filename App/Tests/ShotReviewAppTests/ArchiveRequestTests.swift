import Foundation
import ShotReviewCore
import Testing

@testable import ShotReview

@MainActor
@Suite("Archive request flag")
struct ArchiveRequestTests {
    @Test("Changing the selected film clears a pending archive request and the archived view")
    func selectionResetsFlag() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shotreview-archive-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let viewModel = AppViewModel(hub: HubService(paths: AppPaths(appSupportDir: root), portRange: 0...0))
        viewModel.confirmArchiveAllRequested = true
        viewModel.showingArchivedNotes = true
        viewModel.selection = .renders
        #expect(!viewModel.confirmArchiveAllRequested)
        #expect(!viewModel.showingArchivedNotes)
    }
}
