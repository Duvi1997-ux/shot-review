import Foundation

// MARK: - MCP Constants & Instructions

public enum MCPConstants: Sendable {
    public static let defaultProtocolVersion = "2025-03-26"
    public static let serverName = "shot-review"
    public static let serverVersion = ShotReviewInfo.version

    public static let instructions = """
    Shot Review lets you review Duvan's Blender product films, receive annotated frame notes, edit his live Blender scene with undo, and trigger targeted background preview or final renders.

    Workflow:
    1. When Duvan asks to review a Blender film (or says "Shot Review"), call shot_status, then shot_open with the main .blend path. Tell him in one sentence to watch it in Shot Review, draw notes on frames, and press Send to Claude. Then call shot_wait instead of ending your turn.
    2. If shot_wait returns "Nothing from Duvan yet; call shot_wait again.", call shot_wait again immediately. If Duvan writes in the chat while you wait, answer him, then call shot_wait again right away; an older shot_wait that reports it was replaced needs nothing.
    3. For each note received: inspect its annotated image, read the live scene with blender_scene, make small labelled edits with blender_exec (each edit is one undo step "Claude: <label>", read-only code adds none; pass note id when fixing a note; shotsMarkedDirty lists the shots it changed), verify visually with blender_look, and mark it via shot_note_update (status "fixed" with a 1-2 sentence reply; "noted" to thank him for a note that needs no change). Use shot_ask for visual choices with clickable options instead of asking in chat.
    4. After fixing notes, call blender_save, call shot_preview for the touched shots, and call shot_wait again.
    5. Guardrails: never open another file, revert, read homefile/factory settings, or quit Duvan's Blender. Never run renders inside his open Blender. Only queue final renders via shot_render when Duvan explicitly asks, never several at once.
    """
}

// MARK: - JSON-RPC 2.0 Types

public enum JSONRPCID: Codable, Equatable, Hashable, Sendable {
    case int(Int)
    case string(String)
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let intVal = try? container.decode(Int.self) {
            self = .int(intVal)
        } else if let strVal = try? container.decode(String.self) {
            self = .string(strVal)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "JSON-RPC id must be an integer, string, or null"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .int(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }
}

public struct JSONRPCRequest: Codable, Equatable, Sendable {
    public var jsonrpc: String
    public var id: JSONRPCID?
    public var method: String
    public var params: JSONValue?

    public init(
        jsonrpc: String = "2.0",
        id: JSONRPCID? = nil,
        method: String,
        params: JSONValue? = nil
    ) {
        self.jsonrpc = jsonrpc
        self.id = id
        self.method = method
        self.params = params
    }
}

public struct JSONRPCError: Codable, Equatable, Sendable {
    public var code: Int
    public var message: String
    public var data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    public static let parseError = -32700
    public static let invalidRequest = -32600
    public static let methodNotFound = -32601
    public static let invalidParams = -32602
    public static let internalError = -32603
}

public struct JSONRPCResponse: Codable, Equatable, Sendable {
    public var jsonrpc: String
    public var id: JSONRPCID
    public var result: JSONValue?
    public var error: JSONRPCError?

    public init(id: JSONRPCID, result: JSONValue) {
        self.jsonrpc = "2.0"
        self.id = id
        self.result = result
        self.error = nil
    }

    public init(id: JSONRPCID, error: JSONRPCError) {
        self.jsonrpc = "2.0"
        self.id = id
        self.result = nil
        self.error = error
    }
}

// MARK: - MCP Tool & Content Types

public struct MCPToolDefinition: Codable, Equatable, Sendable {
    public var name: String
    public var description: String
    public var inputSchema: JSONValue

    public init(name: String, description: String, inputSchema: JSONValue) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }
}

public enum MCPContent: Codable, Equatable, Sendable {
    case text(String)
    case image(data: String, mimeType: String)

    private enum CodingKeys: String, CodingKey {
        case type
        case text
        case data
        case mimeType
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "text":
            self = .text(try c.decode(String.self, forKey: .text))
        case "image":
            let data = try c.decode(String.self, forKey: .data)
            let mimeType = try c.decode(String.self, forKey: .mimeType)
            self = .image(data: data, mimeType: mimeType)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: c,
                debugDescription: "Unsupported MCP content type: \(type)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let text):
            try c.encode("text", forKey: .type)
            try c.encode(text, forKey: .text)
        case .image(let data, let mimeType):
            try c.encode("image", forKey: .type)
            try c.encode(data, forKey: .data)
            try c.encode(mimeType, forKey: .mimeType)
        }
    }
}

public struct MCPToolCallResult: Codable, Equatable, Sendable {
    public var content: [MCPContent]
    public var isError: Bool?
    /// For a `shot_wait` result that carries events: the hub delivery to put back in the inbox if
    /// this result never reaches Claude. Not sent to Claude.
    public var deliveryId: UUID? = nil

    private enum CodingKeys: String, CodingKey {
        case content
        case isError
    }

    public init(content: [MCPContent], isError: Bool = false) {
        self.content = content
        self.isError = isError ? true : nil
    }

    public static func success(jsonText: String, images: [(data: Data, mimeType: String)] = []) -> MCPToolCallResult {
        var items: [MCPContent] = [.text(jsonText)]
        for img in images {
            items.append(.image(data: img.data.base64EncodedString(), mimeType: img.mimeType))
        }
        return MCPToolCallResult(content: items, isError: false)
    }

    public static func error(_ message: String) -> MCPToolCallResult {
        let payload: [String: String] = ["error": message]
        let text: String
        if let data = try? ShotReviewJSON.makeEncoder(prettyPrinted: false).encode(payload),
           let encoded = String(data: data, encoding: .utf8) {
            text = encoded
        } else {
            text = "{\"error\":\"\(message.replacingOccurrences(of: "\"", with: "\\\""))\"}"
        }
        return MCPToolCallResult(content: [.text(text)], isError: true)
    }
}
