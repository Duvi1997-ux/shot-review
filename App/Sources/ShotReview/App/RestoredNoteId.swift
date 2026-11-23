import Foundation

/// The id the hub gives a deleted draft note when ⌘Z puts it back. Redo is registered before the
/// note exists, so it reads the id from this box (M4).
@MainActor
final class RestoredNoteId {
    var value: UUID?
}
