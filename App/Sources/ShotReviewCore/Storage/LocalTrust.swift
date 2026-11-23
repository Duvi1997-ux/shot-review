import CryptoKit
import Foundation

/// Fingerprints of the films and notes Shot Review saved on this Mac (FINISH-REVIEW S1).
///
/// A `.shotreview` folder can come from someone else (a client, a collaborator, a synced folder).
/// Its `film.json` and `notes.json` are plain files anyone can edit, so the hub only trusts what it
/// wrote itself: every time it saves a film or a note it records a fingerprint of the parts that
/// matter here (paths, render settings, the note's words), in `trust.json` inside Shot Review's own
/// Application Support folder, which never travels with the film. On load, a film or note whose
/// fingerprint doesn't match is treated as foreign: a foreign film gets safe defaults, and a foreign
/// note is flagged `imported` and kept away from Claude until Duvan confirms it.
public struct LocalTrustRecord: Codable, Equatable, Sendable {
    public var version: Int
    /// Set once the first build with this check has adopted the films already in the library
    /// (made before fingerprints existed) as this Mac's own.
    public var legacyDataAdopted: Bool
    /// Film id → fingerprint.
    public var films: [String: String]
    /// Note id → fingerprint.
    public var notes: [String: String]

    public init(
        version: Int = 1,
        legacyDataAdopted: Bool = false,
        films: [String: String] = [:],
        notes: [String: String] = [:]
    ) {
        self.version = version
        self.legacyDataAdopted = legacyDataAdopted
        self.films = films
        self.notes = notes
    }

    public func trusts(_ film: Film) -> Bool {
        films[film.id.uuidString] == LocalTrust.fingerprint(of: film)
    }

    public func trusts(_ note: Note) -> Bool {
        notes[note.id.uuidString] == LocalTrust.fingerprint(of: note)
    }

    /// Records `film`; returns whether anything changed.
    @discardableResult
    public mutating func record(_ film: Film) -> Bool {
        let value = LocalTrust.fingerprint(of: film)
        guard films[film.id.uuidString] != value else { return false }
        films[film.id.uuidString] = value
        return true
    }

    /// Records `note` unless it is an unconfirmed import; returns whether anything changed.
    @discardableResult
    public mutating func record(_ note: Note) -> Bool {
        guard note.imported != true else { return false }
        let value = LocalTrust.fingerprint(of: note)
        guard notes[note.id.uuidString] != value else { return false }
        notes[note.id.uuidString] = value
        return true
    }
}

public enum LocalTrust {
    private static let separator = "\u{1F}"

    /// Covers what a planted `film.json` could abuse: where the film lives, where renders go,
    /// whether renders load Duvan's add-ons, and which extra `.blend` files get opened.
    public static func fingerprint(of film: Film) -> String {
        digest([
            "film",
            film.id.uuidString,
            URL(fileURLWithPath: film.mainBlendPath).standardizedFileURL.path,
            URL(fileURLWithPath: film.folder).standardizedFileURL.path,
            film.rendersFolder ?? "",
            film.renderWithUserAddons ? "addons" : "factory",
        ] + film.extraBlendFiles)
    }

    /// Covers the words Claude reads as Duvan's: the note text and Duvan's replies.
    public static func fingerprint(of note: Note) -> String {
        digest([
            "note",
            note.id.uuidString,
            note.shotId.uuidString,
            note.text,
        ] + note.replies.filter { $0.from == .duvan }.map(\.text))
    }

    private static func digest(_ parts: [String]) -> String {
        let joined = parts.joined(separator: separator)
        return SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
