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
        shareURL: String = RenderPCSettings.defaultShareURL,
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

    public static let defaultShareURL = "smb://render-pc/Renders"

    /// The frames share's `smb://` address, used to mount it, to find it in the mount table and by **Connect**.
    /// While the stored one is the default, the share is looked for on the host the address names
    /// (`http://100.1.2.3:8080` → `smb://100.1.2.3/Renders`); a share address set on purpose is used as it is.
    public var effectiveShareURL: String {
        guard shareURL == Self.defaultShareURL,
              let address = Self.normalizedAddress(address),
              let host = URL(string: address)?.host, !host.isEmpty else { return shareURL }
        let smbHost = host.contains(":") ? "[\(host)]" : host
        return "smb://\(smbHost)/Renders"
    }

    /// The frames share's folder on this Mac, trimmed and without a trailing slash: `/Volumes/<name>`, or nil.
    public static func normalizedSharePath(_ raw: String) -> String? {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        guard path.hasPrefix("/Volumes/") else { return nil }
        let parts = path.dropFirst("/Volumes/".count).split(separator: "/", omittingEmptySubsequences: false)
        guard let name = parts.first, !name.isEmpty,
              !parts.contains(where: { $0 == ".." || $0 == "." || $0.isEmpty }) else { return nil }
        return path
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
    /// `, ; =` and the like would split it (both job scripts check the same rule).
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
    /// Voice notes: seconds a note is pinned before the first word, to make up for reaction time.
    /// Optional so a settings file from before voice notes still loads; read it through
    /// `voiceNoteReactionDelay`.
    public var voiceReactionDelay: Double?

    public init(
        blenderPath: String = AppSettings.defaultBlenderPath,
        defaultPreviewSettings: PreviewSettings = PreviewSettings(),
        previewPriority: RenderPriority = .normal,
        finalPriority: RenderPriority = .background,
        previewTarget: RenderTarget = .thisMac,
        finalTarget: RenderTarget = .renderPC,
        renderPC: RenderPCSettings = RenderPCSettings(),
        voiceReactionDelay: Double? = nil
    ) {
        self.blenderPath = blenderPath
        self.defaultPreviewSettings = defaultPreviewSettings
        self.previewPriority = previewPriority
        self.finalPriority = finalPriority
        self.previewTarget = previewTarget
        self.finalTarget = finalTarget
        self.renderPC = renderPC
        self.voiceReactionDelay = voiceReactionDelay
    }

    /// Settings saved before the render PC or voice notes existed lack the new keys; they get the defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        blenderPath = try c.decode(String.self, forKey: .blenderPath)
        defaultPreviewSettings = try c.decode(PreviewSettings.self, forKey: .defaultPreviewSettings)
        previewPriority = try c.decode(RenderPriority.self, forKey: .previewPriority)
        finalPriority = try c.decode(RenderPriority.self, forKey: .finalPriority)
        previewTarget = try c.decodeIfPresent(RenderTarget.self, forKey: .previewTarget) ?? .thisMac
        finalTarget = try c.decodeIfPresent(RenderTarget.self, forKey: .finalTarget) ?? .renderPC
        renderPC = try c.decodeIfPresent(RenderPCSettings.self, forKey: .renderPC) ?? RenderPCSettings()
        voiceReactionDelay = try c.decodeIfPresent(Double.self, forKey: .voiceReactionDelay)
    }

    /// The reaction delay to use: the stored value kept between 0 and 2 seconds, or 0.5 by default.
    public var voiceNoteReactionDelay: TimeInterval {
        VoiceNoteTiming.clampedReactionDelay(voiceReactionDelay)
    }
}
