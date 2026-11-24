import Foundation
@testable import ShotReviewCore
import Testing

@Suite("Library volumes: which drives the films are on")
struct LibraryVolumesTests {
    @Test("Films on one drive name it once")
    func oneDrive() {
        let names = LibraryVolumes.externalVolumeNames(ofFilesAt: [
            "/Volumes/WORK DRIVE/Sabrent/Voltik/renders/Voltik_v4_ae_quick.mp4",
            "/Volumes/WORK DRIVE/Sabrent/OneTake/OneTake_blockout_solid_v7.mp4",
        ])
        #expect(names == ["WORK DRIVE"])
    }

    @Test("Drives come in the order of the library, the Mac's own disk is left out")
    func severalDrivesAndTheMacsDisk() {
        let names = LibraryVolumes.externalVolumeNames(ofFilesAt: [
            "/Users/duvan/Movies/Film.blend",
            "/Volumes/ARCHIVE/old/Film_v1.mov",
            "/Volumes/WORK DRIVE/Film_v2.mov",
            "/Volumes/ARCHIVE/old/Film_v0.mov",
        ])
        #expect(names == ["ARCHIVE", "WORK DRIVE"])
    }

    @Test("A path that only looks like a drive is not one")
    func notADrive() {
        let names = LibraryVolumes.externalVolumeNames(ofFilesAt: [
            "/Volumes",
            "/Volumes/Film.mp4",
            "/Users/duvan/Volumes/WORK DRIVE/Film.mp4",
            "Volumes/WORK DRIVE/Film.mp4",
            "",
        ])
        #expect(names.isEmpty)
    }
}
