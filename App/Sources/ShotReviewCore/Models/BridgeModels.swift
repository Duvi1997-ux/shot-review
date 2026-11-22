import Foundation

public struct BridgeRegistration: Codable, Equatable, Hashable, Sendable {
    public var port: Int
    public var pid: Int32
    public var blender: String
    public var filepath: String
    public var dirty: Bool
    public var startedAt: Date

    public init(
        port: Int,
        pid: Int32,
        blender: String,
        filepath: String,
        dirty: Bool = false,
        startedAt: Date = Date()
    ) {
        self.port = port
        self.pid = pid
        self.blender = blender
        self.filepath = filepath
        self.dirty = dirty
        self.startedAt = startedAt
    }
}

public struct BridgeExecResult: Codable, Equatable, Hashable, Sendable {
    public var ok: Bool
    public var stdout: String
    public var stderr: String
    public var result: String?
    public var changedDatablocks: [String]
    public var error: String?

    public init(
        ok: Bool,
        stdout: String = "",
        stderr: String = "",
        result: String? = nil,
        changedDatablocks: [String] = [],
        error: String? = nil
    ) {
        self.ok = ok
        self.stdout = stdout
        self.stderr = stderr
        self.result = result
        self.changedDatablocks = changedDatablocks
        self.error = error
    }
}
