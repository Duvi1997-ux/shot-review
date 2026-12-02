import Foundation
import ShotReviewCore
import Testing

@testable import ShotReview

/// Archive All on the newest version archives carried notes on the older version they live on; the
/// newest version's Archived view must still list them (with their owner, for restore and delete).
@MainActor
@Suite("Archived notes of older video versions")
struct ArchivedVersionsTests {
    private static func video(_ name: String, previous: UUID? = nil) -> Film {
        let info = VideoInfo(frameCount: 10, fps: 24, fpsBase: 1, width: 1920, height: 1080, fileSize: 1, modifiedAt: Date())
        return Film(
            name: name,
            mainBlendPath: "/tmp/shotreview-test/\(name).mov",
            folder: "/tmp/shotreview-test",
            kind: .video,
            video: VideoItemInfo(info: info, previousFilmId: previous)
        )
    }

    private static func archived(_ text: String) -> Note {
        Note(shotId: UUID(), blendFrame: 3, filmFrame: 2, text: text, status: .fixed, archivedAt: Date())
    }

    private func makeViewModel() -> (AppViewModel, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shotreview-archived-versions-\(UUID().uuidString)", isDirectory: true)
        return (AppViewModel(hub: HubService(paths: AppPaths(appSupportDir: root), portRange: 0...0)), root)
    }

    @Test("The newest version lists its own archive plus the older versions', each with its owner")
    func newestVersionUnionsOlderArchives() {
        let (viewModel, root) = makeViewModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let v1 = Self.video("Spot_v1")
        let v2 = Self.video("Spot_v2", previous: v1.id)
        let v3 = Self.video("Spot_v3", previous: v2.id)
        viewModel.films = [v1, v2, v3]
        let a = Self.archived("on v1"), b = Self.archived("on v2"), c = Self.archived("on v3")
        viewModel.archivedNotesByFilm = [v1.id: [a], v2.id: [b], v3.id: [c]]

        #expect(Set(viewModel.archivedNotes(for: v3.id).map(\.id)) == [a.id, b.id, c.id])
        let carried = viewModel.archivedCarriedNotesById(for: v3.id)
        #expect(carried[a.id]?.ownerFilmId == v1.id)
        #expect(carried[a.id]?.fromLabel == "v1")
        #expect(carried[b.id]?.ownerFilmId == v2.id)
        #expect(carried[c.id] == nil)

        // An older version keeps only its own archive, as with the live carry.
        #expect(viewModel.archivedNotes(for: v2.id).map(\.id) == [b.id])
        #expect(viewModel.archivedCarriedNotesById(for: v2.id).isEmpty)

        // The union follows any owner's archive as it changes.
        viewModel.archivedNotesByFilm[v1.id] = []
        #expect(Set(viewModel.archivedNotes(for: v3.id).map(\.id)) == [b.id, c.id])
    }

    @Test("A .blend film shows only its own archive")
    func blendFilmUnchanged() {
        let (viewModel, root) = makeViewModel()
        defer { try? FileManager.default.removeItem(at: root) }
        let film = Film(name: "Film", mainBlendPath: "/tmp/shotreview-test/Film.blend", folder: "/tmp/shotreview-test")
        viewModel.films = [film]
        let a = Self.archived("a")
        viewModel.archivedNotesByFilm = [film.id: [a]]
        #expect(viewModel.archivedNotes(for: film.id).map(\.id) == [a.id])
        #expect(viewModel.archivedCarriedNotesById(for: film.id).isEmpty)
    }
}
