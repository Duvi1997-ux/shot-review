import Foundation

public enum VideoTimecode {
    /// Non-drop "HH:MM:SS:FF" of a 1-based video frame (frame 1 is `00:00:00:00`), counted at the
    /// nominal whole-number rate, so 23.976 and 29.97 videos count 24 and 30 frames per second.
    public static func string(videoFrame: Int, fps: Int) -> String {
        let rate = max(1, fps)
        let index = max(0, videoFrame - 1)
        let seconds = index / rate
        return String(
            format: "%02d:%02d:%02d:%02d",
            seconds / 3600, (seconds / 60) % 60, seconds % 60, index % rate
        )
    }
}

/// What Claude is told about a note on a video, next to the note itself (`videoContext` in `shot_wait`
/// and `shot_notes`).
public struct VideoNoteContext: Codable, Equatable, Sendable {
    public let videoPath: String
    public let videoFrame: Int
    public let timecode: String
    public let segment: String
    public let sources: [VideoNoteSource]
    /// The frame has no source in the map (a gap, or a plain video): Claude must not guess a file.
    public let unmapped: Bool
    public let mappingVerified: Bool
    public let mapNotice: String?
    /// The video file changed since the notes were written.
    public let videoChanged: Bool

    public init(
        videoPath: String,
        videoFrame: Int,
        timecode: String,
        segment: String,
        sources: [VideoNoteSource],
        unmapped: Bool,
        mappingVerified: Bool,
        mapNotice: String?,
        videoChanged: Bool
    ) {
        self.videoPath = videoPath
        self.videoFrame = videoFrame
        self.timecode = timecode
        self.segment = segment
        self.sources = sources
        self.unmapped = unmapped
        self.mappingVerified = mappingVerified
        self.mapNotice = mapNotice
        self.videoChanged = videoChanged
    }

    /// Keyed by note id string; nil for a `.blend` film.
    ///
    /// A note shown on a newer film (`shownOnFilmId`) is described by that film: its video path, the
    /// frame it is shown at and the timecode at its rate, so the context matches the image Claude gets.
    /// The sources stay the note's own, from its own film's map, so the mapping counts as verified only
    /// when both films' maps are, and the video as changed when either file changed.
    public static func contexts(
        film: Film,
        notes: [Note],
        shownOn: (UUID) -> Film? = { _ in nil }
    ) -> [String: VideoNoteContext]? {
        guard film.isVideo else { return nil }
        let shotNames = Dictionary(film.shots.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var result: [String: VideoNoteContext] = [:]
        for note in notes {
            let sources = note.videoSources ?? []
            let shown = note.shownOnFilmId.flatMap(shownOn)
            let shownFilm = shown ?? film
            let frame = (shown != nil ? note.shownOnVideoFrame : nil) ?? note.blendFrame
            result[note.id.uuidString] = VideoNoteContext(
                videoPath: shownFilm.mainBlendPath,
                videoFrame: frame,
                timecode: VideoTimecode.string(videoFrame: frame, fps: shownFilm.fps),
                segment: sources.first?.segment ?? shotNames[note.shotId] ?? "Unmapped",
                sources: sources,
                unmapped: sources.isEmpty,
                mappingVerified: (shownFilm.video?.mappingVerified ?? false) && (film.video?.mappingVerified ?? false),
                mapNotice: note.mapNotice,
                videoChanged: (shownFilm.video?.changedSinceNotes ?? false) || (film.video?.changedSinceNotes ?? false)
            )
        }
        return result
    }
}

/// The player's frame readout for a video: `f 412 · 00:00:17:03 · ONER_final.blend f 412`.
public enum VideoFrameReadout {
    /// Frame, timecode and where the frame comes from ("not mapped" for a gap or a plain video).
    public static func text(map: VideoMap?, videoFrame: Int, fps: Int) -> String {
        let head = "f \(videoFrame) · \(VideoTimecode.string(videoFrame: videoFrame, fps: fps))"
        return "\(head) · \(source(map: map, videoFrame: videoFrame) ?? "not mapped")"
    }

    /// One file the frame comes from: `ONER_final.blend` and `f 600 (S4L / S4R)`. The player shortens only
    /// the file name when space is short; the frame and labels are what Duvan acts on and stay whole.
    public struct SourcePart: Equatable, Sendable {
        public let file: String
        public let detail: String

        public var text: String { "\(file) \(detail)" }
    }

    /// `ONER_final.blend f 412`; a split frame names its sources' labels, grouped by file and frame:
    /// `ONER_final.blend f 600 (S4L / S4R)`. Nil when the frame has no source.
    public static func source(map: VideoMap?, videoFrame: Int) -> String? {
        let parts = sourceParts(map: map, videoFrame: videoFrame)
        return parts.isEmpty ? nil : parts.map(\.text).joined(separator: " / ")
    }

    /// The pieces of `source(map:videoFrame:)`, one per file and frame; empty when the frame has no source.
    public static func sourceParts(map: VideoMap?, videoFrame: Int) -> [SourcePart] {
        guard let map else { return [] }
        let sources = VideoSourceResolver.sources(in: map, videoFrame: videoFrame, drawing: [])
        guard !sources.isEmpty else { return [] }

        var groups: [(file: String, frame: Int, labels: [String])] = []
        for source in sources {
            let file = URL(fileURLWithPath: source.blend).lastPathComponent
            let label = source.label.flatMap { $0.isEmpty ? nil : $0 }
            if let index = groups.firstIndex(where: { $0.file == file && $0.frame == source.blendFrame }) {
                if let label { groups[index].labels.append(label) }
            } else {
                groups.append((file, source.blendFrame, label.map { [$0] } ?? []))
            }
        }
        let showLabels = sources.count > 1
        return groups.map { group in
            let labels = showLabels && !group.labels.isEmpty ? " (\(group.labels.joined(separator: " / ")))" : ""
            return SourcePart(file: group.file, detail: "f \(group.frame)\(labels)")
        }
    }
}
