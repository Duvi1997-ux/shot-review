import Foundation
import ShotReviewCore

@main
struct ShotReviewMCPMain {
    static func main() async {
        let rawArgs = Array(CommandLine.arguments.dropFirst())
        let env = ProcessInfo.processInfo.environment

        var inProcessHub = env["SHOTREVIEW_MCP_INPROCESS_HUB"] == "1"
        var args: [String] = []
        for arg in rawArgs {
            if arg == "--in-process-hub" {
                inProcessHub = true
            } else {
                args.append(arg)
            }
        }

        if args.contains("--version") || args.contains("-v") {
            writeStdout("shotreview-mcp \(ShotReviewInfo.version)\n")
            return
        }

        if args.contains("--help") || args.contains("-h") {
            writeStdout("""
            shotreview-mcp \(ShotReviewInfo.version)
            MCP stdio bridge for \(ShotReviewInfo.appName) (\(ShotReviewInfo.bundleID)).

            Usage:
              shotreview-mcp                           Run MCP server over stdio
              shotreview-mcp call <tool> ['<json>']    Invoke a tool from the shell and print JSON
              shotreview-mcp --version                 Print version
            """)
            return
        }

        let transport: any HubTransport
        var ephemeralHub: HubService?
        if inProcessHub {
            let hub = HubService(paths: .default)
            await hub.loadStateWithoutHTTP(startRenderProcessing: false)
            if env["SHOTREVIEW_INPROCESS_RENDER"] != "1" {
                await hub.renderQueue.stop()
            }
            ephemeralHub = hub
            transport = InProcessHubTransport(hub: hub)
        } else {
            transport = HTTPHubTransport(paths: .default, environment: env)
        }

        let dispatcher = MCPToolDispatcher(transport: transport, environment: env)

        var exitCode: Int32 = 0
        if args.first == "call" {
            exitCode = await runShellCall(args: Array(args.dropFirst()), dispatcher: dispatcher)
        } else if args.isEmpty {
            let server = MCPServer(dispatcher: dispatcher)
            await server.runStdioLoop()
        } else {
            writeStderr("Unknown arguments: \(args.joined(separator: " "))\nRun 'shotreview-mcp --help' for usage.\n")
            exitCode = 2
        }

        if let ephemeralHub {
            await ephemeralHub.stop()
        }

        if exitCode != 0 {
            Foundation.exit(exitCode)
        }
    }

    private static func runShellCall(
        args: [String],
        dispatcher: MCPToolDispatcher
    ) async -> Int32 {
        guard let toolName = args.first, !toolName.isEmpty else {
            let err = "{\"error\":\"Usage: shotreview-mcp call <tool> ['<json>']\"}\n"
            writeStdout(err)
            writeStderr(err)
            return 2
        }

        let arguments: [String: JSONValue]
        if args.count >= 2 {
            let rawJSON = args[1]
            guard let data = rawJSON.data(using: .utf8),
                  let decoded = try? ShotReviewJSON.makeDecoder().decode(JSONValue.self, from: data),
                  let object = decoded.objectValue
            else {
                let err = "{\"error\":\"Tool arguments must be a valid JSON object.\"}\n"
                writeStdout(err)
                writeStderr(err)
                return 2
            }
            arguments = object
        } else {
            arguments = [:]
        }

        let result = await dispatcher.callTool(name: toolName, arguments: arguments)
        let rendered = formatShellOutput(result)
        writeStdout(rendered + "\n")
        if result.isError == true {
            writeStderr(rendered + "\n")
            return 1
        }
        return 0
    }

    private static func formatShellOutput(_ result: MCPToolCallResult) -> String {
        var primaryText: String?
        var imageMetadata: [[String: JSONValue]] = []

        for item in result.content {
            switch item {
            case .text(let text):
                if primaryText == nil {
                    primaryText = text
                }
            case .image(let base64, let mimeType):
                imageMetadata.append([
                    "mimeType": .string(mimeType),
                    "base64Length": .int(base64.count),
                ])
            }
        }

        guard let text = primaryText else {
            return "{}"
        }

        guard !imageMetadata.isEmpty,
              let data = text.data(using: .utf8),
              let parsed = try? ShotReviewJSON.makeDecoder().decode(JSONValue.self, from: data),
              var object = parsed.objectValue
        else {
            return text
        }

        object["mcpImages"] = .array(imageMetadata.map { .object($0) })
        if let formatted = try? JSONValue.object(object).toJSONString(prettyPrinted: false) {
            return formatted
        }
        return text
    }

    private static func writeStdout(_ text: String) {
        if let data = text.data(using: .utf8) {
            try? FileHandle.standardOutput.write(contentsOf: data)
        }
    }

    private static func writeStderr(_ text: String) {
        if let data = text.data(using: .utf8) {
            try? FileHandle.standardError.write(contentsOf: data)
        }
    }
}
