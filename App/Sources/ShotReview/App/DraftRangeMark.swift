import Foundation

/// Where "Set Range Start at Playhead" was pressed (A2): the shot, its Blender frame and the
/// film frame to seek back to when the range end is set.
struct DraftRangeMark: Equatable {
    let shotId: UUID
    let blendFrame: Int
    let filmFrame: Int
}
