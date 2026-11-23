import Foundation

/// Formats review notes into a concise pasteable message for Claude chat when no `shot_wait` is active.
public enum NoteMessageFormatter {
    public static func formatCopyAsMessage(film: Film, notes: [Note]) -> String {
        let shotNames = Dictionary(uniqueKeysWithValues: film.shots.map { ($0.id, $0.name) })
        let shotOrders = Dictionary(uniqueKeysWithValues: film.shots.map { ($0.id, $0.order) })

        // Imported notes (from someone else's `.shotreview` folder) go to Claude only once Duvan confirms them (S1).
        let sortedNotes = notes.filter { $0.imported != true }.sorted { lhs, rhs in
            let lo = shotOrders[lhs.shotId] ?? Int.max
            let ro = shotOrders[rhs.shotId] ?? Int.max
            if lo != ro { return lo < ro }
            if lhs.blendFrame != rhs.blendFrame { return lhs.blendFrame < rhs.blendFrame }
            return lhs.createdAt < rhs.createdAt
        }

        var lines: [String] = [
            "Open \(film.mainBlendPath) in Shot Review and address these notes:"
        ]

        if sortedNotes.isEmpty {
            return "Open \(film.mainBlendPath) in Shot Review and wait for my notes"
        }

        lines.append("")
        for note in sortedNotes {
            let shotName = shotNames[note.shotId] ?? "shot"
            let frameNumbers: String
            if let rangeEnd = note.rangeEnd, rangeEnd > note.blendFrame {
                frameNumbers = "\(note.blendFrame)–\(rangeEnd)"
            } else {
                frameNumbers = "\(note.blendFrame)"
            }
            var frameText = film.isVideo ? "video f \(frameNumbers)" : "f \(frameNumbers)"
            if film.isVideo {
                let sources = note.videoSources ?? []
                let described = sources.isEmpty
                    ? "unmapped"
                    : sources.map { "\(($0.blend as NSString).lastPathComponent) f \($0.blendFrame)" }.joined(separator: ", ")
                frameText += " (\(described))"
            }
            let body = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let noteQuote = body.isEmpty ? "(drawing annotation)" : "\"\(body)\""
            lines.append("- \(shotName) · \(frameText): \(noteQuote)")
        }

        return lines.joined(separator: "\n")
    }
}
