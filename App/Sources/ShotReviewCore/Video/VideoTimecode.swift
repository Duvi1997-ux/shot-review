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
    /// The sources stay the note's own.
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
                mappingVerified: shownFilm.video?.mappingVerified ?? false,
                mapNotice: note.mapNotice,
                videoChanged: shownFilm.video?.changedSinceNotes ?? false
            )
        }
        return result
    }
}
