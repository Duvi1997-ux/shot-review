import CoreGraphics
import Foundation

/// A note written on an older version of a video, as it appears on the newer version: the same note
/// (it stays in its owner's notes.json), the frame of the newer video that shows the same picture.
public struct CarriedNote: Equatable, Sendable {
    public let note: Note
    public let ownerFilmId: UUID
    public let displayVideoFrame: Int
    /// "v1": the trailing `_v<N>` of the owner's file name, else the owner's name.
    public let fromLabel: String
    /// `true` only when `displayVideoFrame` was found through the note's own source in the newer map.
    /// `false`: the same frame number was used and its picture may come from another `.blend`.
    public let matched: Bool

    public init(note: Note, ownerFilmId: UUID, displayVideoFrame: Int, fromLabel: String, matched: Bool = true) {
        self.matched = matched
        self.note = note
        self.ownerFilmId = ownerFilmId
        self.displayVideoFrame = displayVideoFrame
        self.fromLabel = fromLabel
    }
}

public enum VideoVersions {
    /// Statuses that still matter on the next version: Claude's fix to check, or work not finished.
    /// Approved, won't-fix, noted and draft notes stay behind.
    static let carriedStatuses: Set<NoteStatus> = [.fixed, .sent, .working, .question, .reopened]

    /// The trailing `_v<N>` of a file stem: its base and "v<N>".
    static func versionSplit(_ stem: String) -> (base: String, label: String)? {
        guard let range = stem.range(of: #"_v\d+$"#, options: .regularExpression) else { return nil }
        let base = String(stem[..<range.lowerBound])
        guard !base.isEmpty else { return nil }
        return (base, String(stem[stem.index(after: range.lowerBound)...]))
    }

    static func stem(of film: Film) -> String {
        URL(fileURLWithPath: film.mainBlendPath).deletingPathExtension().lastPathComponent
    }

    /// "v2" for `Voltik_test_v2.mp4` and "v005" for `Voltik_v005_half.mp4` (the last `_v<N>` part of the
    /// stem, even with a `_half` or `_phone` suffix after it), else the film's name.
    public static func label(of film: Film) -> String {
        let stem = stem(of: film)
        if let split = versionSplit(stem) { return split.label }
        let matches = stem.ranges(of: /_v\d+(?=_|$)/)
        if let last = matches.last {
            return String(stem[stem.index(after: last.lowerBound)..<last.upperBound])
        }
        return film.name
    }

    /// Videos linked by `previousFilmId` form one group, oldest first. Other films and unlinked videos
    /// are left out or stay alone; group order follows the first member's place in `films`.
    public static func groups(_ films: [Film]) -> [[Film]] {
        let videos = films.filter(\.isVideo)
        let byId = Dictionary(videos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var parent: [UUID: UUID] = [:]
        func root(_ id: UUID) -> UUID {
            var current = id
            while let next = parent[current], next != current { current = next }
            return current
        }
        for film in videos {
            guard let prev = film.video?.previousFilmId, byId[prev] != nil else { continue }
            let a = root(film.id), b = root(prev)
            if a != b { parent[a] = b }
        }

        func depth(_ film: Film) -> Int {
            var seen: Set<UUID> = [film.id]
            var count = 0
            var current = film
            while let prev = current.video?.previousFilmId, let next = byId[prev], seen.insert(next.id).inserted {
                count += 1
                current = next
            }
            return count
        }

        var order: [UUID] = []
        var members: [UUID: [Film]] = [:]
        for film in videos {
            let r = root(film.id)
            if members[r] == nil { order.append(r) }
            members[r, default: []].append(film)
        }
        return order.map { id in
            (members[id] ?? []).enumerated().sorted { l, r in
                let dl = depth(l.element), dr = depth(r.element)
                return dl != dr ? dl < dr : l.offset < r.offset
            }.map(\.element)
        }
    }

    /// "Voltik_test · v1, v2" for linked versions; a lone video keeps its own name.
    public static func displayName(_ group: [Film]) -> String {
        guard let first = group.first else { return "" }
        guard group.count > 1 else { return first.name }
        let base = versionSplit(stem(of: first))?.base ?? first.name
        return "\(base) · \(group.map(label(of:)).joined(separator: ", "))"
    }

    /// The video frame of `film` that shows what `note` showed: the frame the note was carried to, else
    /// the same picture found through the note's sources in `film`'s map, else the same frame number
    /// (kept inside the video). `matched` is true only when a source of the note found it in the map.
    public static func match(for note: Note, in film: Film) -> (frame: Int, matched: Bool) {
        var found: Int?
        if let map = film.video?.map {
            for source in note.videoSources ?? [] {
                if let frame = VideoSourceResolver.videoFrame(for: source, in: map) { found = frame; break }
            }
        }
        if note.shownOnFilmId == film.id, let frame = note.shownOnVideoFrame { return (frame, found != nil) }
        if let found { return (found, true) }
        let count = film.video?.info.frameCount ?? 0
        return (count > 0 ? min(max(1, note.blendFrame), count) : max(1, note.blendFrame), false)
    }

    /// The older versions of `film` through its `previous` links, newest first. Stops at a loop or at
    /// a version that is not in `films`.
    public static func olderVersions(of film: Film, films: [Film]) -> [Film] {
        var visited: Set<UUID> = [film.id]
        var result: [Film] = []
        var cursor = film.video?.previousFilmId
        while let id = cursor, visited.insert(id).inserted, let older = films.first(where: { $0.id == id }) {
            result.append(older)
            cursor = older.video?.previousFilmId
        }
        return result
    }

    /// `filmId` is a newer version of `olderId` (any number of `previous` links away).
    public static func descends(_ filmId: UUID, from olderId: UUID, films: [Film]) -> Bool {
        guard filmId != olderId, let film = films.first(where: { $0.id == filmId }) else { return false }
        return olderVersions(of: film, films: films).contains { $0.id == olderId }
    }

    /// `note` (owned by `ownerId`) was reopened on a newer version of its video, so that line of versions
    /// sends and delivers it (with the newer frame), never its own version. A note shown on a version
    /// that is gone, or no longer linked to the owner, sends from its own version instead of being held forever.
    public static func isSentFromNewerVersion(_ note: Note, ownerId: UUID, films: [Film]) -> Bool {
        guard let shownOn = note.shownOnFilmId, shownOn != ownerId else { return false }
        return descends(shownOn, from: ownerId, films: films)
    }

    public static func matchingFrame(for note: Note, in film: Film) -> Int {
        match(for: note, in: film).frame
    }
}

public enum VideoFixComparison {
    /// Before: the exact frame of the owner's video the note was written on. After: the matching frame of
    /// the newer version (nil when there is none). A missing or unreadable video throws, never a stand-in.
    public static func images(note: Note, owner: Film, shownOn: Film?) async throws -> (before: CGImage, after: CGImage?) {
        let before = try await frame(of: owner, videoFrame: note.blendFrame)
        guard let shownOn else { return (before, nil) }
        let after = try await frame(of: shownOn, videoFrame: VideoVersions.matchingFrame(for: note, in: shownOn))
        return (before, after)
    }

    private static func frame(of film: Film, videoFrame: Int) async throws -> CGImage {
        try await NoteImageCompositor.videoFrame(of: film, videoFrame: videoFrame)
    }
}
