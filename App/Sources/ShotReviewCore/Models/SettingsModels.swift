import Foundation

/// Where the render PC (Flamenco Manager and the shared frames folder) lives.
public struct RenderPCSettings: Codable, Equatable, Hashable, Sendable {
    public var address: String
    public var sharePath: String
    public var shareURL: String
    public var rendersRoot: String

    public init(
        address: String = "http://render-pc:8080",
        sharePath: String = "/Volumes/Renders",
        shareURL: String = "smb://render-pc/Renders",
        rendersRoot: String = "D:/Flamenco/renders"
    ) {
        self.address = address
        self.sharePath = sharePath
        self.shareURL = shareURL
        self.rendersRoot = rendersRoot
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RenderPCSettings()
        address = try c.decodeIfPresent(String.self, forKey: .address) ?? d.address
        sharePath = try c.decodeIfPresent(String.self, forKey: .sharePath) ?? d.sharePath
        shareURL = try c.decodeIfPresent(String.self, forKey: .shareURL) ?? d.shareURL
        rendersRoot = try c.decodeIfPresent(String.self, forKey: .rendersRoot) ?? d.rendersRoot
    }

    /// The address trimmed and without a trailing slash, or nil unless it is an http(s) URL with a host
    /// and no user or password (they would end up on command lines and in job logs).
    public static func normalizedAddress(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, !text.contains("@") else { return nil }
        return text
    }

    /// The renders root as the render PC gets it: `/` separators, no trailing slash (`D:\\x\\` → `D:/x`).
    public static func normalizedRendersRoot(_ raw: String) -> String {
        var root = raw.replacingOccurrences(of: "\\", with: "/")
        while root.hasSuffix("/") { root.removeLast() }
        return root
    }

    /// The one rule for Settings and the executor: the normalized root is a plain drive path. So `D:/`
    /// (sent as `D:`) is refused here too, and whatever is saved can be cleaned up with.
    public static func isUsableRendersRoot(_ raw: String) -> Bool {
        isValidRendersRoot(normalizedRendersRoot(raw))
    }

    /// Whether `root` is a plain drive path on the render PC: a drive letter, then only letters, digits,
    /// spaces and `_ . - / \`, and no `..` part. The cleanup job's `rmdir` gets it on a cmd line, where
    /// `, ; =` and the like would split it (the job script checks the same rule).
    public static func isValidRendersRoot(_ root: String) -> Bool {
        guard root.range(of: #"^[A-Za-z]:[\\/][A-Za-z0-9 _.\-\\/]*$"#, options: .regularExpression) != nil else {
            return false
        }
        return !root.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains("..")
    }
}

public struct AppSettings: Codable, Equatable, Hashable, Sendable {
    public static let defaultBlenderPath = "/Applications/Blender.app/Contents/MacOS/Blender"

    public var blenderPath: String
    public var defaultPreviewSettings: PreviewSettings
    public var previewPriority: RenderPriority
    public var finalPriority: RenderPriority
    public var previewTarget: RenderTarget
    public var finalTarget: RenderTarget
    public var renderPC: RenderPCSettings

    public init(
        blenderPath: String = AppSettings.defaultBlenderPath,
        defaultPreviewSettings: PreviewSettings = PreviewSettings(),
        previewPriority: RenderPriority = .normal,
        finalPriority: RenderPriority = .background,
        previewTarget: RenderTarget = .thisMac,
        finalTarget: RenderTarget = .renderPC,
        renderPC: RenderPCSettings = RenderPCSettings()
    ) {
        self.blenderPath = blenderPath
        self.defaultPreviewSettings = defaultPreviewSettings
        self.previewPriority = previewPriority
        self.finalPriority = finalPriority
        self.previewTarget = previewTarget
        self.finalTarget = finalTarget
        self.renderPC = renderPC
    }

    /// Settings saved before the render PC existed lack the new keys; they get the defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        blenderPath = try c.decode(String.self, forKey: .blenderPath)
        defaultPreviewSettings = try c.decode(PreviewSettings.self, forKey: .defaultPreviewSettings)
        previewPriority = try c.decode(RenderPriority.self, forKey: .previewPriority)
        finalPriority = try c.decode(RenderPriority.self, forKey: .finalPriority)
        previewTarget = try c.decodeIfPresent(RenderTarget.self, forKey: .previewTarget) ?? .thisMac
        finalTarget = try c.decodeIfPresent(RenderTarget.self, forKey: .finalTarget) ?? .renderPC
        renderPC = try c.decodeIfPresent(RenderPCSettings.self, forKey: .renderPC) ?? RenderPCSettings()
    }
}
