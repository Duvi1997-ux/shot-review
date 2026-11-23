import Foundation

// MARK: - Detection Models

public struct DetectedShot: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var scene: String
    public var camera: String?
    public var frameStart: Int
    public var frameEnd: Int

    public init(name: String, scene: String, camera: String? = nil, frameStart: Int, frameEnd: Int) {
        self.name = name
        self.scene = scene
        self.camera = camera
        self.frameStart = frameStart
        self.frameEnd = max(frameStart, frameEnd)
    }
}

public struct DetectedFilmInfo: Codable, Equatable, Hashable, Sendable {
    public var blendFile: String
    public var fps: Int
    public var fpsBase: Double
    public var resolutionWidth: Int
    public var resolutionHeight: Int
    public var strategy: String
    public var blenderVersion: String
    public var shots: [DetectedShot]

    public init(
        blendFile: String,
        fps: Int,
        fpsBase: Double,
        resolutionWidth: Int,
        resolutionHeight: Int,
        strategy: String,
        blenderVersion: String = "",
        shots: [DetectedShot]
    ) {
        self.blendFile = blendFile
        self.fps = fps
        self.fpsBase = fpsBase
        self.resolutionWidth = resolutionWidth
        self.resolutionHeight = resolutionHeight
        self.strategy = strategy
        self.blenderVersion = blenderVersion
        self.shots = shots
    }
}

public enum ShotDetectorError: Error, LocalizedError, Sendable {
    case blendFileNotFound(String)
    case blenderNotFound(String)
    case detectScriptNotFound
    case blenderFailed(exitCode: Int32, stderr: String)
    case outputMissing
    case invalidOutput(String)

    public var errorDescription: String? {
        switch self {
        case .blendFileNotFound(let path):
            "Blend file not found: \(path)"
        case .blenderNotFound(let path):
            "Blender binary not found at \(path)"
        case .detectScriptNotFound:
            "detect_shots.py could not be located in app resources or Tools/."
        case .blenderFailed(let code, let stderr):
            "Blender shot detection failed (exit \(code)): \(stderr)"
        case .outputMissing:
            "Blender shot detection exited without producing JSON output."
        case .invalidOutput(let message):
            "Invalid shot detection JSON: \(message)"
        }
    }
}

// MARK: - Protocol & Live Detector

public protocol ShotDetecting: Sendable {
    func detect(blendPath: String, blenderPath: String) async throws -> DetectedFilmInfo
}

public struct ShotDetector: ShotDetecting, Sendable {
    public let scriptURLOverride: URL?

    public init(scriptURLOverride: URL? = nil) {
        self.scriptURLOverride = scriptURLOverride
    }

    public func detect(blendPath: String, blenderPath: String = AppSettings.defaultBlenderPath) async throws -> DetectedFilmInfo {
        let fm = FileManager.default
        let standardizedBlend = URL(fileURLWithPath: blendPath).standardizedFileURL.path
        guard fm.fileExists(atPath: standardizedBlend) else {
            throw ShotDetectorError.blendFileNotFound(standardizedBlend)
        }
        guard fm.isExecutableFile(atPath: blenderPath) else {
            throw ShotDetectorError.blenderNotFound(blenderPath)
        }
        guard let scriptURL = scriptURLOverride ?? AppPaths.scriptURL(named: "detect_shots.py") else {
            throw ShotDetectorError.detectScriptNotFound
        }

        let tmpDir = fm.temporaryDirectory
        let outURL = tmpDir.appendingPathComponent("shotreview-detect-\(UUID().uuidString).json")
        defer { try? fm.removeItem(at: outURL) }

        let result = try await ProcessRunner.run(
            executable: blenderPath,
            arguments: [
                "-b",
                "--factory-startup",
                standardizedBlend,
                "--python",
                scriptURL.path,
                "--",
                outURL.path,
            ],
            environment: ProcessRunner.blenderEnvironment()
        )

        guard result.exitCode == 0 else {
            let diag = result.stderr.isEmpty ? result.stdout : result.stderr
            throw ShotDetectorError.blenderFailed(exitCode: result.exitCode, stderr: diag.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        guard fm.fileExists(atPath: outURL.path) else {
            throw ShotDetectorError.outputMissing
        }

        let data = try Data(contentsOf: outURL)
        return try Self.parseDetectionJSON(data)
    }

    public static func parseDetectionJSON(_ data: Data) throws -> DetectedFilmInfo {
        do {
            return try ShotReviewJSON.makeDecoder().decode(DetectedFilmInfo.self, from: data)
        } catch {
            throw ShotDetectorError.invalidOutput(error.localizedDescription)
        }
    }
}
