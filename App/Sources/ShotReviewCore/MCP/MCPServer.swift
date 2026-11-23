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
        await handleLineWithOutcome(rawLine).reply
    }

    /// A reply, plus the tool result behind it (for a `tools/call`), so a reply that can't be
    /// delivered can hand its notes back to the hub.
    private struct LineOutcome {
        var reply: String?
        var toolResult: MCPToolCallResult?
    }

    /// `parsed` is the request already decoded by the stdio loop, so each line is decoded once.
    private func handleLineWithOutcome(_ rawLine: String, parsed: JSONRPCRequest? = nil) async -> LineOutcome {
        if let parsed {
            return await handleParsedRequest(parsed)
        }
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return LineOutcome()
        }

        guard let data = trimmed.data(using: .utf8) else {
            return LineOutcome(reply: encodeResponse(
                JSONRPCResponse(
                    id: .null,
                    error: JSONRPCError(code: JSONRPCError.parseError, message: "Invalid UTF-8 input.")
                )
            ))
        }

        let request: JSONRPCRequest
        do {
            request = try ShotReviewJSON.makeDecoder().decode(JSONRPCRequest.self, from: data)
        } catch {
            return LineOutcome(reply: encodeResponse(
                JSONRPCResponse(
                    id: .null,
                    error: JSONRPCError(
                        code: JSONRPCError.parseError,
                        message: "Failed to parse JSON-RPC request: \(error.localizedDescription)"
                    )
                )
            ))
        }

        return await handleParsedRequest(request)
    }

    private func handleParsedRequest(_ request: JSONRPCRequest) async -> LineOutcome {
        // JSON-RPC notifications have no `id` and expect no reply.
        guard let requestId = request.id else {
            return LineOutcome()
        }

        if request.method == "tools/call" {
            return await handleToolCall(request, id: requestId)
        }
        let response = await handleRequest(request, id: requestId)
        return LineOutcome(reply: encodeResponse(response))
    }

    private func handleToolCall(_ request: JSONRPCRequest, id: JSONRPCID) async -> LineOutcome {
        guard let params = request.params?.objectValue,
              let toolName = params["name"]?.stringValue,
              !toolName.isEmpty
        else {
            return LineOutcome(reply: encodeResponse(
                JSONRPCResponse(
                    id: id,
                    error: JSONRPCError(
                        code: JSONRPCError.invalidParams,
                        message: "tools/call requires a non-empty string 'name'."
                    )
                )
            ))
        }

        let arguments = params["arguments"]?.objectValue ?? [:]
        let callResult = await dispatcher.callTool(name: toolName, arguments: arguments)
        do {
            // Encoded once, straight from the result (P5): going through `JSONValue` encoded and
            // decoded every image an extra time.
            let reply = try encodeLine(ToolCallResponse(id: id, result: callResult))
            return LineOutcome(reply: reply, toolResult: callResult)
        } catch {
            return LineOutcome(
                reply: encodeResponse(
                    JSONRPCResponse(
                        id: id,
                        error: JSONRPCError(
                            code: JSONRPCError.internalError,
                            message: "Failed encoding tool call result: \(error.localizedDescription)"
                        )
                    )
                ),
                toolResult: callResult
            )
        }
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

    /// Reads newline-delimited requests from stdin and answers each one on its own task, so a long
    /// `shot_wait` never holds up other tools. Claude Code moves a running `shot_wait` to the
    /// background when Duvan types in the chat; Claude's next calls must still go through.
    /// `notifications/cancelled` cancels the matching request, which then sends no reply; if that
    /// reply carried Duvan's notes, they go back to the hub for the next `shot_wait` (B4).
    public func runStdioLoop(
        input: FileHandle = .standardInput,
        output: FileHandle = .standardOutput
    ) async {
        // A reply written after Claude Code closed the pipe must fail, not kill the process.
        signal(SIGPIPE, SIG_IGN)
        let writer = LineWriter(handle: output)
        let inFlight = InFlightRequests()
        let dispatcher = self.dispatcher

        for await line in Self.lines(from: input) {
            let request = Self.peekRequest(line)
            if request?.method == "notifications/cancelled" {
                if let cancelledId = Self.requestId(from: request?.params?["requestId"]) {
                    await inFlight.cancel(id: cancelledId)
                }
                continue
            }

            let token = UUID()
            let task = Task {
                let outcome = await handleLineWithOutcome(line, parsed: request)
                if let reply = outcome.reply, !Task.isCancelled {
                    await writer.write(reply)
                } else if let toolResult = outcome.toolResult {
                    await dispatcher.requeueUndelivered(toolResult)
                }
                await inFlight.finish(token)
            }
            await inFlight.add(token, id: request?.id, isLongWait: Self.isLongWait(request), task: task)
        }

        // stdin closed (Claude Code went away or reconnected): long waits end now, handing their
        // notes back to the hub, instead of holding a hub waiter for minutes (B5). Short calls
        // finish and answer (shell pipes and tests rely on it).
        await inFlight.cancelLongWaits()
        await inFlight.drain()
    }

    /// `shot_wait`, and `shot_job` asked to wait: calls that can run for minutes.
    private static func isLongWait(_ request: JSONRPCRequest?) -> Bool {
        guard let request, request.method == "tools/call",
              let params = request.params?.objectValue,
              let name = params["name"]?.stringValue
        else { return false }
        switch name {
        case "shot_wait":
            return true
        case "shot_job":
            return (params["arguments"]?.objectValue?["wait_seconds"]?.intValue ?? 0) > 0
        default:
            return false
        }
    }

    private static func peekRequest(_ line: String) -> JSONRPCRequest? {
        guard let data = line.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8), !data.isEmpty else {
            return nil
        }
        return try? ShotReviewJSON.makeDecoder().decode(JSONRPCRequest.self, from: data)
    }

    private static func requestId(from value: JSONValue?) -> JSONRPCID? {
        guard let value else { return nil }
        if let intValue = value.intValue {
            return .int(intValue)
        }
        if let stringValue = value.stringValue {
            return .string(stringValue)
        }
        return nil
    }

    /// Lines from `handle`, read on a dedicated thread so blocking `read()` never ties up the
    /// Swift concurrency pool that runs the requests.
    private static func lines(from handle: FileHandle) -> AsyncStream<String> {
        AsyncStream { continuation in
            let fd = handle.fileDescriptor
            let reader = Thread {
                var buffer = Data()
                var rawBuffer = [UInt8](repeating: 0, count: 8192)
                while true {
                    let bytesRead = Darwin.read(fd, &rawBuffer, rawBuffer.count)
                    if bytesRead < 0 {
                        if errno == EINTR { continue }
                        writeStderr("shotreview-mcp stdin read error: errno=\(errno)\n")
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
                            continuation.yield(line)
                        }
                    }
                }
                if !buffer.isEmpty, let trailing = String(data: buffer, encoding: .utf8) {
                    continuation.yield(trailing)
                }
                continuation.finish()
            }
            reader.name = "shotreview-mcp stdin"
            reader.start()
        }
    }

    // MARK: - Encoding & I/O

    private func encodeResponse(_ response: JSONRPCResponse) -> String {
        (try? encodeLine(response))
            ?? "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32603,\"message\":\"Failed to serialize response\"}}"
    }

    private func encodeLine<T: Encodable>(_ value: T) throws -> String {
        let encoder = ShotReviewJSON.makeEncoder(prettyPrinted: false)
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        guard let string = String(data: data, encoding: .utf8) else {
            throw EncodingError.invalidValue(value, EncodingError.Context(codingPath: [], debugDescription: "Not UTF-8"))
        }
        return string
    }

    /// A `tools/call` reply, encoded directly from the tool result (same JSON as `JSONRPCResponse`).
    private struct ToolCallResponse: Encodable {
        let jsonrpc = "2.0"
        let id: JSONRPCID
        let result: MCPToolCallResult
    }


    public static func writeStderr(_ text: String) {
        if let data = text.data(using: .utf8) {
            try? FileHandle.standardError.write(contentsOf: data)
        }
    }
}

/// Writes one JSON-RPC line at a time to stdout.
private actor LineWriter {
    private let handle: FileHandle

    init(handle: FileHandle) {
        self.handle = handle
    }

    func write(_ line: String) {
        if let data = (line + "\n").data(using: .utf8) {
            try? handle.write(contentsOf: data)
        }
    }
}

/// Requests being answered, so `notifications/cancelled` can stop one and EOF can wait for all.
private actor InFlightRequests {
    private var tasks: [UUID: (id: JSONRPCID?, isLongWait: Bool, task: Task<Void, Never>)] = [:]
    private var finishedEarly: Set<UUID> = []

    func add(_ token: UUID, id: JSONRPCID?, isLongWait: Bool, task: Task<Void, Never>) {
        if finishedEarly.remove(token) == nil {
            tasks[token] = (id, isLongWait, task)
        }
    }

    func cancelLongWaits() {
        for entry in tasks.values where entry.isLongWait {
            entry.task.cancel()
        }
    }

    func finish(_ token: UUID) {
        if tasks.removeValue(forKey: token) == nil {
            finishedEarly.insert(token)
        }
    }

    func cancel(id: JSONRPCID) {
        for entry in tasks.values where entry.id == id {
            entry.task.cancel()
        }
    }

    func drain() async {
        while let entry = tasks.values.first {
            await entry.task.value
        }
    }
}
