import Foundation

public struct BridgeRegistration: Codable, Equatable, Hashable, Sendable {
    public var port: Int
    public var pid: Int32
    public var blender: String
    public var filepath: String
    public var dirty: Bool
    public var startedAt: Date
    /// Version of the bridge running in that Blender (`nil` before 1.1.0).
    public var bridgeVersion: String?

    public init(
        port: Int,
        pid: Int32,
        blender: String,
        filepath: String,
        dirty: Bool = false,
        startedAt: Date = Date(),
        bridgeVersion: String? = nil
    ) {
        self.port = port
        self.pid = pid
        self.blender = blender
        self.filepath = filepath
        self.dirty = dirty
        self.startedAt = startedAt
        self.bridgeVersion = bridgeVersion
    }
}

public struct BridgePingResponse: Codable, Equatable, Hashable, Sendable {
    public var ok: Bool
    public var blender: String?
    public var filepath: String?
    public var dirty: Bool?
    public var pid: Int32?

    public init(
        ok: Bool = true,
        blender: String? = nil,
        filepath: String? = nil,
        dirty: Bool? = nil,
        pid: Int32? = nil
    ) {
        self.ok = ok
        self.blender = blender
        self.filepath = filepath
        self.dirty = dirty
        self.pid = pid
    }
}

public struct BridgeExecRequest: Codable, Equatable, Hashable, Sendable {
    public var code: String
    public var label: String
    public var note: UUID?
    public var film: String?

    public init(code: String, label: String, note: UUID? = nil, film: String? = nil) {
        self.code = code
        self.label = label
        self.note = note
        self.film = film
    }
}

/// A film shot as the Blender bridge sees it, so it can work out which shots an edit touches.
public struct BridgeShotRef: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var scene: String
    public var camera: String?
    public var frameStart: Int
    public var frameEnd: Int

    public init(id: String, name: String, scene: String, camera: String?, frameStart: Int, frameEnd: Int) {
        self.id = id
        self.name = name
        self.scene = scene
        self.camera = camera
        self.frameStart = frameStart
        self.frameEnd = frameEnd
    }
}

/// A shot the bridge found changed by an edit (its camera changed, or a changed object is in frame).
public struct BridgeAffectedShot: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var reason: String

    public init(id: String, reason: String) {
        self.id = id
        self.reason = reason
    }
}

public struct BridgeExecResult: Codable, Equatable, Hashable, Sendable {
    public var ok: Bool
    public var stdout: String
    public var stderr: String
    public var result: String?
    public var changedDatablocks: [String]
    public var sharedDatablocksChanged: [String]
    public var shotsMarkedDirty: [String]
    /// Shots the bridge found affected. `nil` from bridges older than 1.1.0, which don't report it.
    public var affectedShots: [BridgeAffectedShot]?
    /// Whether the edit added an undo step in Blender (read-only code doesn't).
    public var undoStep: Bool?
    public var error: String?

    public init(
        ok: Bool,
        stdout: String = "",
        stderr: String = "",
        result: String? = nil,
        changedDatablocks: [String] = [],
        sharedDatablocksChanged: [String] = [],
        shotsMarkedDirty: [String] = [],
        affectedShots: [BridgeAffectedShot]? = nil,
        undoStep: Bool? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.stdout = stdout
        self.stderr = stderr
        self.result = result
        self.changedDatablocks = changedDatablocks
        self.sharedDatablocksChanged = sharedDatablocksChanged
        self.shotsMarkedDirty = shotsMarkedDirty
        self.affectedShots = affectedShots
        self.undoStep = undoStep
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case ok
        case stdout
        case stderr
        case result
        case changedDatablocks
        case sharedDatablocksChanged
        case shotsMarkedDirty
        case affectedShots
        case undoStep
        case error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decode(Bool.self, forKey: .ok)
        self.stdout = try c.decodeIfPresent(String.self, forKey: .stdout) ?? ""
        self.stderr = try c.decodeIfPresent(String.self, forKey: .stderr) ?? ""
        self.result = try c.decodeIfPresent(String.self, forKey: .result)
        self.changedDatablocks = try c.decodeIfPresent([String].self, forKey: .changedDatablocks) ?? []
        self.sharedDatablocksChanged = try c.decodeIfPresent([String].self, forKey: .sharedDatablocksChanged) ?? []
        self.shotsMarkedDirty = try c.decodeIfPresent([String].self, forKey: .shotsMarkedDirty) ?? []
        self.affectedShots = try c.decodeIfPresent([BridgeAffectedShot].self, forKey: .affectedShots)
        self.undoStep = try c.decodeIfPresent(Bool.self, forKey: .undoStep)
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

public struct BridgeSnapshotResult: Codable, Equatable, Hashable, Sendable {
    public var ok: Bool
    public var path: String
    public var error: String?

    public init(ok: Bool, path: String, error: String? = nil) {
        self.ok = ok
        self.path = path
        self.error = error
    }
}

/// Where a `blender_look` for an exported video should look: a `.blend` that must already be open in
/// Blender, with an optional scene and camera, at a Blender frame.
public struct BridgeLookSource: Codable, Equatable, Hashable, Sendable {
    public var blend: String
    public var scene: String?
    public var camera: String?
    public var frame: Int

    public init(blend: String, scene: String? = nil, camera: String? = nil, frame: Int) {
        self.blend = blend
        self.scene = scene
        self.camera = camera
        self.frame = frame
    }
}

public struct BridgeLookRequest: Codable, Equatable, Hashable, Sendable {
    /// A shot of a `.blend` film. Exactly one of `shot` and `source` is given.
    public var shot: String?
    public var source: BridgeLookSource?
    public var frame: Int?
    public var width: Int?
    public var film: String?

    public init(shot: String? = nil, source: BridgeLookSource? = nil, frame: Int? = nil, width: Int? = nil, film: String? = nil) {
        self.shot = shot
        self.source = source
        self.frame = frame
        self.width = width
        self.film = film
    }
}

public struct BridgeLookResult: Codable, Equatable, Hashable, Sendable {
    public var ok: Bool
    public var path: String
    public var shotId: UUID?
    public var shotName: String?
    public var camera: String?
    public var frame: Int
    public var width: Int
    public var source: String
    public var error: String?

    public init(
        ok: Bool,
        path: String,
        shotId: UUID? = nil,
        shotName: String? = nil,
        camera: String? = nil,
        frame: Int = 1,
        width: Int = 1280,
        source: String = "bridge",
        error: String? = nil
    ) {
        self.ok = ok
        self.path = path
        self.shotId = shotId
        self.shotName = shotName
        self.camera = camera
        self.frame = frame
        self.width = width
        self.source = source
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case ok
        case path
        case shotId
        case shotName
        case camera
        case frame
        case width
        case source
        case error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decode(Bool.self, forKey: .ok)
        self.path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        self.shotId = try c.decodeIfPresent(UUID.self, forKey: .shotId)
        self.shotName = try c.decodeIfPresent(String.self, forKey: .shotName)
        self.camera = try c.decodeIfPresent(String.self, forKey: .camera)
        self.frame = try c.decodeIfPresent(Int.self, forKey: .frame) ?? 1
        self.width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 1280
        self.source = try c.decodeIfPresent(String.self, forKey: .source) ?? "bridge"
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

public struct BridgeSaveRequest: Codable, Equatable, Hashable, Sendable {
    public var film: String?

    public init(film: String? = nil) {
        self.film = film
    }
}

public struct BridgeSaveResult: Codable, Equatable, Hashable, Sendable {
    public var ok: Bool
    public var filepath: String?
    public var dirty: Bool?
    public var error: String?

    public init(ok: Bool, filepath: String? = nil, dirty: Bool? = nil, error: String? = nil) {
        self.ok = ok
        self.filepath = filepath
        self.dirty = dirty
        self.error = error
    }
}

// MARK: - Datablock & Safety Analysis

public enum BridgeDatablockAnalyzer: Sendable {
    private static let forbiddenCalls: [String] = [
        "open_mainfile",
        "read_homefile",
        "read_factory_settings",
        "revert_mainfile",
        "quit_blender",
    ]

    /// Returns the forbidden call name if `code` attempts a file-replacing or quit call (SPEC §12).
    public static func forbiddenCall(in code: String) -> String? {
        for call in forbiddenCalls {
            if code.range(of: call, options: [.caseInsensitive]) != nil {
                return call
            }
        }
        return nil
    }

    /// Checks whether a reported changed datablock string refers to the given shot camera name.
    /// Supports formats such as `"Cam_sh010"`, `"Camera \"Cam_sh010\""`, `"Object \"Cam_sh010\""`,
    /// `"Camera: Cam_sh010"`, or `"Camera Cam_sh010"`.
    public static func matchesCamera(_ datablock: String, cameraName: String) -> Bool {
        let target = cameraName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return false }

        let trimmed = datablock.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == target {
            return true
        }

        // Check quoted name inside e.g. `Camera "Cam_sh010"` or `Object 'Cam_sh010'`
        for quote in ["\"", "'"] {
            if let first = trimmed.range(of: quote),
               let second = trimmed.range(of: quote, range: first.upperBound..<trimmed.endIndex) {
                let extracted = String(trimmed[first.upperBound..<second.lowerBound])
                if extracted == target {
                    return true
                }
            }
        }

        // Check prefixed forms like `Camera: Cam_sh010`, `Camera Cam_sh010`, `Object: Cam_sh010`
        let prefixes = ["Camera:", "Camera ", "Object:", "Object "]
        for prefix in prefixes where trimmed.lowercased().hasPrefix(prefix.lowercased()) {
            let remainder = trimmed.dropFirst(prefix.count)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if remainder == target {
                return true
            }
        }

        return false
    }

    /// Filters `changedDatablocks` for shared scene-wide datablocks (World, Material, Scene,
    /// shader/compositor NodeTrees, Light, Image, render settings) that may affect multiple shots.
    public static func sharedDatablocks(from changedDatablocks: [String]) -> [String] {
        let sharedPrefixes = [
            "world",
            "material",
            "scene",
            "shadernodetree",
            "nodetree",
            "compositor",
            "light",
            "image",
            "render",
        ]

        var matched: [String] = []
        for entry in changedDatablocks {
            let lower = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isShared = sharedPrefixes.contains { prefix in
                lower == prefix
                    || lower.hasPrefix(prefix + " ")
                    || lower.hasPrefix(prefix + ":")
                    || lower.hasPrefix(prefix + ".")
                    || lower.hasPrefix(prefix + "\"")
            }
            if isShared && !matched.contains(entry) {
                matched.append(entry)
            }
        }
        return matched
    }
}
