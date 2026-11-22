import Foundation

/// A strict-concurrency-safe (`Sendable`) representation of arbitrary JSON values,
/// used for MCP JSON-RPC payloads and Blender Bridge scene/introspection responses.
public enum JSONValue: Codable, Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolVal = try? container.decode(Bool.self) {
            self = .bool(boolVal)
        } else if let intVal = try? container.decode(Int.self) {
            self = .int(intVal)
        } else if let doubleVal = try? container.decode(Double.self) {
            self = .double(doubleVal)
        } else if let stringVal = try? container.decode(String.self) {
            self = .string(stringVal)
        } else if let arrayVal = try? container.decode([JSONValue].self) {
            self = .array(arrayVal)
        } else if let objectVal = try? container.decode([String: JSONValue].self) {
            self = .object(objectVal)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    // MARK: - Accessors

    public var stringValue: String? {
        guard case .string(let v) = self else { return nil }
        return v
    }

    public var boolValue: Bool? {
        guard case .bool(let v) = self else { return nil }
        return v
    }

    public var intValue: Int? {
        switch self {
        case .int(let v):
            return v
        case .double(let d) where d.isFinite && d.rounded() == d:
            return Int(d)
        default:
            return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let d): return d
        case .int(let i): return Double(i)
        default: return nil
        }
    }

    public var arrayValue: [JSONValue]? {
        guard case .array(let v) = self else { return nil }
        return v
    }

    public var objectValue: [String: JSONValue]? {
        guard case .object(let v) = self else { return nil }
        return v
    }

    public subscript(key: String) -> JSONValue? {
        guard case .object(let dict) = self else { return nil }
        return dict[key]
    }

    public subscript(index: Int) -> JSONValue? {
        guard case .array(let arr) = self, arr.indices.contains(index) else { return nil }
        return arr[index]
    }

    // MARK: - Conversions

    public static func from<T: Encodable>(_ value: T) throws -> JSONValue {
        let data = try ShotReviewJSON.makeEncoder(prettyPrinted: false).encode(value)
        return try ShotReviewJSON.makeDecoder().decode(JSONValue.self, from: data)
    }

    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let data = try ShotReviewJSON.makeEncoder(prettyPrinted: false).encode(self)
        return try ShotReviewJSON.makeDecoder().decode(type, from: data)
    }

    public func toJSONString(prettyPrinted: Bool = false) throws -> String {
        let data = try ShotReviewJSON.makeEncoder(prettyPrinted: prettyPrinted).encode(self)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
