import Foundation
import ShotReviewCore

@main
struct ShotReviewMCPMain {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--version") || args.contains("-v") {
            print("shotreview-mcp \(ShotReviewInfo.version)")
            return
        }
        print("""
        shotreview-mcp \(ShotReviewInfo.version)
        MCP stdio bridge for \(ShotReviewInfo.appName) (\(ShotReviewInfo.bundleID)).

        Usage:
          shotreview-mcp                 Run MCP server over stdio (implemented in M4)
          shotreview-mcp call <tool>     Invoke a hub tool from the shell (implemented in M4)
          shotreview-mcp --version       Print version
        """)
    }
}
