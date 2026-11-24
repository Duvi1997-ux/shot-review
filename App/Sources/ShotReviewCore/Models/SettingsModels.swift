import Foundation

public struct AppSettings: Codable, Equatable, Hashable, Sendable {
    public static let defaultBlenderPath = "/Applications/Blender.app/Contents/MacOS/Blender"

    public var blenderPath: String
    public var defaultPreviewSettings: PreviewSettings
    public var previewPriority: RenderPriority
    public var finalPriority: RenderPriority
    /// Voice notes: seconds a note is pinned before the first word, to make up for reaction time.
    /// Optional so a settings file from before voice notes still loads; read it through
    /// `voiceNoteReactionDelay`.
    public var voiceReactionDelay: Double?

    public init(
        blenderPath: String = AppSettings.defaultBlenderPath,
        defaultPreviewSettings: PreviewSettings = PreviewSettings(),
        previewPriority: RenderPriority = .normal,
        finalPriority: RenderPriority = .background,
        voiceReactionDelay: Double? = nil
    ) {
        self.blenderPath = blenderPath
        self.defaultPreviewSettings = defaultPreviewSettings
        self.previewPriority = previewPriority
        self.finalPriority = finalPriority
        self.voiceReactionDelay = voiceReactionDelay
    }

    /// The reaction delay to use: the stored value kept between 0 and 2 seconds, or 0.5 by default.
    public var voiceNoteReactionDelay: TimeInterval {
        VoiceNoteTiming.clampedReactionDelay(voiceReactionDelay)
    }
}
