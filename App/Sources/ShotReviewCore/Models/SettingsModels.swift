import Foundation

public struct AppSettings: Codable, Equatable, Hashable, Sendable {
    public static let defaultBlenderPath = "/Applications/Blender.app/Contents/MacOS/Blender"

    public var blenderPath: String
    public var defaultPreviewSettings: PreviewSettings
    public var previewPriority: RenderPriority
    public var finalPriority: RenderPriority

    public init(
        blenderPath: String = AppSettings.defaultBlenderPath,
        defaultPreviewSettings: PreviewSettings = PreviewSettings(),
        previewPriority: RenderPriority = .normal,
        finalPriority: RenderPriority = .background
    ) {
        self.blenderPath = blenderPath
        self.defaultPreviewSettings = defaultPreviewSettings
        self.previewPriority = previewPriority
        self.finalPriority = finalPriority
    }
}
