import Darwin
import Foundation

/// Newline-delimited JSON-RPC 2.0 MCP server (SPEC §6, §11.1).
/// Strictly emits only single-line JSON-RPC responses to `stdout`; diagnostics go to `stderr`.
public struct MCPServer: Sendable {
    public let dispatcher: MCPToolDispatcher

    public init(dispatcher: MCPToolDispatcher) {
        self.dispatcher = dispatcher
    }

    // MARK: - Single-Line Request Handling

    /// Processes a single JSON-RPC 2.0 line and returns a single-line JSON response,
    /// or `nil` for notifications and empty lines.
    public func handleLine(_ rawLine: String) async -> String? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        guard let data = trimmed.data(using: .utf8) else {
            return encodeResponse(
                JSONRPCResponse(
                    id: .null,
                    error: JSONRPCError(code: JSONRPCError.parseError, message: "Invalid UTF-8 input.")
                )
            )
        }

        let request: JSONRPCRequest
        do {
            request = try ShotReviewJSON.makeDecoder().decode(JSONRPCRequest.self, from: data)
        } catch {
            return encodeResponse(
                JSONRPCResponse(
                    id: .null,
                    error: JSONRPCError(
                        code: JSONRPCError.parseError,
                        message: "Failed to parse JSON-RPC request: \(error.localizedDescription)"
                    )
                )
            )
        }

        // JSON-RPC notifications have no `id` and expect no reply.
        if request.id == nil {
            if request.method == "notifications/initialized"
                || request.method == "notifications/cancelled"
                || request.method.hasPrefix("notifications/") {
                return nil
            }
            return nil
        }

        let requestId = request.id ?? .null
        let response = await handleRequest(request, id: requestId)
        return encodeResponse(response)
    }

    private func handleRequest(_ request: JSONRPCRequest, id: JSONRPCID) async -> JSONRPCResponse {
        switch request.method {
        case "initialize":
            let clientVersion = request.params?["protocolVersion"]?.stringValue
            let negotiatedVersion = (clientVersion?.isEmpty == false)
                ? clientVersion!
                : MCPConstants.defaultProtocolVersion

            let result: JSONValue = .object([
                "protocolVersion": .string(negotiatedVersion),
                "capabilities": .object([
                    "tools": .object([
                        "listChanged": .bool(false)
                    ])
                ]),
                "serverInfo": .object([
                    "name": .string(MCPConstants.serverName),
                    "version": .string(MCPConstants.serverVersion),
                ]),
                "instructions": .string(MCPConstants.instructions),
            ])
            return JSONRPCResponse(id: id, result: result)

        case "ping":
            return JSONRPCResponse(id: id, result: .object([:]))

        case "tools/list":
            do {
                let toolsValue = try JSONValue.from(MCPToolDispatcher.allTools)
                return JSONRPCResponse(id: id, result: .object(["tools": toolsValue]))
            } catch {
                return JSONRPCResponse(
                    id: id,
                    error: JSONRPCError(
                        code: JSONRPCError.internalError,
                        message: "Failed encoding tool definitions: \(error.localizedDescription)"
                    )
                )
            }

        case "tools/call":
            guard let params = request.params?.objectValue,
                  let toolName = params["name"]?.stringValue,
                  !toolName.isEmpty
            else {
                return JSONRPCResponse(
                    id: id,
                    error: JSONRPCError(
                        code: JSONRPCError.invalidParams,
                        message: "tools/call requires a non-empty string 'name'."
                    )
                )
            }

            let arguments = params["arguments"]?.objectValue ?? [:]
            let callResult = await dispatcher.callTool(name: toolName, arguments: arguments)
            do {
                let resultValue = try JSONValue.from(callResult)
                return JSONRPCResponse(id: id, result: resultValue)
            } catch {
                return JSONRPCResponse(
                    id: id,
                    error: JSONRPCError(
                        code: JSONRPCError.internalError,
                        message: "Failed encoding tool call result: \(error.localizedDescription)"
                    )
                )
            }

        default:
            return JSONRPCResponse(
                id: id,
                error: JSONRPCError(
                    code: JSONRPCError.methodNotFound,
                    message: "Method not found: \(request.method)"
                )
            )
        }
    }

    // MARK: - Stdio Loop

    public func runStdioLoop(
        input: FileHandle = .standardInput,
        output: FileHandle = .standardOutput
    ) async {
        var buffer = Data()
        let chunkSize = 8192
        var rawBuffer = [UInt8](repeating: 0, count: chunkSize)
        let fd = input.fileDescriptor

        while true {
            let bytesRead = Darwin.read(fd, &rawBuffer, chunkSize)
            if bytesRead < 0 {
                if errno == EINTR { continue }
                Self.writeStderr("shotreview-mcp stdin read error: errno=\(errno)\n")
                break
            }
            if bytesRead == 0 {
                break
            }

            buffer.append(contentsOf: rawBuffer[0..<bytesRead])

            while let newlineIdx = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[buffer.startIndex..<newlineIdx]
                buffer.removeSubrange(buffer.startIndex...newlineIdx)
                if let line = String(data: lineData, encoding: .utf8) {
                    if let reply = await handleLine(line) {
                        Self.writeLine(reply, to: output)
                    }
                }
            }
        }

        if !buffer.isEmpty, let trailing = String(data: buffer, encoding: .utf8) {
            if let reply = await handleLine(trailing) {
                Self.writeLine(reply, to: output)
            }
        }
    }

    // MARK: - Encoding & I/O

    private func encodeResponse(_ response: JSONRPCResponse) -> String {
        let encoder = ShotReviewJSON.makeEncoder(prettyPrinted: false)
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(response),
              let string = String(data: data, encoding: .utf8)
        else {
            return "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32603,\"message\":\"Failed to serialize response\"}}"
        }
        return string
    }

    private static func writeLine(_ line: String, to handle: FileHandle) {
        if let data = (line + "\n").data(using: .utf8) {
            try? handle.write(contentsOf: data)
        }
    }

    public static func writeStderr(_ text: String) {
        if let data = text.data(using: .utf8) {
            try? FileHandle.standardError.write(contentsOf: data)
        }
    }
}
