import Foundation

/// The drives a library's films are on, worked out from their paths alone. Nothing on the drives is
/// read, so this never waits on macOS's "access files on a removable volume" question the way
/// opening a film does.
public enum LibraryVolumes {
    /// Names of the volumes under `/Volumes` holding these files, each once, in the order first seen.
    public static func externalVolumeNames(ofFilesAt paths: [String]) -> [String] {
        var names: [String] = []
        for path in paths {
            // "/Volumes/WORK DRIVE/Films/a.mp4" → ["/", "Volumes", "WORK DRIVE", "Films", "a.mp4"]
            let parts = (path as NSString).pathComponents
            guard parts.count >= 4, parts[0] == "/", parts[1] == "Volumes" else { continue }
            if !names.contains(parts[2]) {
                names.append(parts[2])
            }
        }
        return names
    }
}
