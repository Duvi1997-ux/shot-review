import AppKit
import ShotReviewCore
import SwiftUI
import Testing

@testable import ShotReview

// A new build makes macOS ask "Shot Review would like to access files on a removable volume" again.
// Loading the library reads each film's data from its drive and waits on that answer; the window
// said "No films yet" meanwhile, as if the library were gone. These tests hold loading back the
// same way and check what the window is told.

@MainActor
@Suite("Library startup: the window says what it is waiting on")
struct LibraryStartupTests {
    @Test("One drive is named, and the message says what to click")
    func oneDrive() {
        let notice = LibraryStartupNotice(driveNames: ["WORK DRIVE"])
        #expect(notice.title == "Waiting for \u{201C}WORK DRIVE\u{201D}")
        #expect(notice.message.contains("click Allow"))
        #expect(notice.symbol == "externaldrive")
    }

    @Test("Several drives are counted in the title and listed in the message")
    func severalDrives() {
        let notice = LibraryStartupNotice(driveNames: ["WORK DRIVE", "ARCHIVE"])
        #expect(notice.title == "Waiting for 2 drives")
        #expect(notice.message.contains("WORK DRIVE"))
        #expect(notice.message.contains("ARCHIVE"))
    }

    @Test("Films on the Mac's own disk get a message without a drive")
    func noDrive() {
        let notice = LibraryStartupNotice(driveNames: [])
        #expect(notice.title == "Loading your films…")
        #expect(!notice.message.contains("drive"))
    }

    @Test("A very long drive name does not make the window wider")
    func longDriveNameKeepsItsWidth() {
        let name = String(repeating: "A drive with a very long name ", count: 8)
        let view = LibraryStartupView(notice: LibraryStartupNotice(driveNames: [name]))
        let width = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 10, height: 600)).width
        #expect(width <= PlayerColumnLayout.minWidth)
    }

    @Test("While loading is held back the window is loading, then names the drive, then shows the film")
    func waitsOnAHeldBackLibrary() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shotreview-startup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // A drive that is not there: nothing is read from it, the film comes back as missing.
        let video = "/Volumes/Shot Review test drive (not connected)/Films/Held_back_v1.mp4"
        let paths = AppPaths(appSupportDir: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FilmStore(paths: paths).saveFilmLibrary([
            FilmLibraryEntry(id: UUID(), name: "Held_back_v1", mainBlendPath: video),
        ])

        let viewModel = AppViewModel(hub: HubService(paths: paths, portRange: 0...0))
        viewModel.libraryStartupNoticeDelay = .milliseconds(50)
        // Holds the hub's start until the test lets go, as macOS's question about the drive does.
        let (gate, letGo) = AsyncStream<Void>.makeStream()
        viewModel.holdLibraryLoading = { for await _ in gate { break } }
        defer { letGo.finish() }
        viewModel.startIfNeeded()

        #expect(viewModel.isLoadingLibrary)
        #expect(viewModel.libraryStartupNotice == nil)

        try await Task.sleep(for: .milliseconds(400))
        #expect(viewModel.isLoadingLibrary)
        #expect(viewModel.films.isEmpty)
        #expect(viewModel.libraryStartupNotice
            == LibraryStartupNotice(driveNames: ["Shot Review test drive (not connected)"]))

        letGo.finish()
        for _ in 0..<100 where viewModel.isLoadingLibrary {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!viewModel.isLoadingLibrary)
        #expect(viewModel.libraryStartupNotice == nil)
        #expect(viewModel.films.map(\.name) == ["Held_back_v1"])
        viewModel.shutdown()
    }

    @Test("An empty library is not loading: it shows \"No films yet\" at once")
    func emptyLibraryIsNotLoading() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shotreview-startup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let viewModel = AppViewModel(hub: HubService(paths: AppPaths(appSupportDir: root), portRange: 0...0))
        viewModel.startIfNeeded()
        #expect(!viewModel.isLoadingLibrary)
        viewModel.shutdown()
    }
}
