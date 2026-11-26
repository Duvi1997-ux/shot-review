import Foundation
@testable import ShotReviewCore
import Testing

// Background priority finds `taskpolicy` where this macOS keeps it (live-run bug B2).

@Suite("Taskpolicy lookup")
struct TaskpolicyTests {
    private static let blender = "/Applications/Blender.app/Contents/MacOS/Blender"

    private static func request(blenderPath: String = blender, blendPath: String = "/tmp/F.blend",
                                outputDir: String = "/tmp/out", logURL: URL = URL(fileURLWithPath: "/tmp/job.log"),
                                priority: RenderPriority = .background) -> RenderExecutionRequest {
        let film = Film(name: "F", mainBlendPath: blendPath, folder: "/tmp")
        let shot = Shot(name: "sh010", order: 0, blendFile: "F.blend", scene: "Scene", camera: "Cam", frameStart: 1, frameEnd: 2)
        let job = RenderJob(filmId: film.id, shotId: shot.id, shotName: shot.name, kind: .final, revision: 1, totalFrames: 2)
        let cfg = RenderExecutionConfig(mode: .final, scene: "Scene", camera: "Cam", frameStart: 1, frameEnd: 2,
                                        outputDir: outputDir, engine: .eevee, percent: 50, samples: 16)
        return RenderExecutionRequest(
            job: job, film: film, shot: shot, blendPath: blendPath, blenderPath: blenderPath,
            scriptURL: URL(fileURLWithPath: "/tmp/render_shot.py"), useFactoryStartup: true, priority: priority,
            config: cfg, logURL: logURL
        )
    }

    @Test("The lookup takes /usr/sbin first, then /usr/bin, and nil when neither is executable")
    func lookupOrder() {
        #expect(BlenderRenderExecutor.findTaskpolicy(isExecutable: { _ in true }) == "/usr/sbin/taskpolicy")
        #expect(BlenderRenderExecutor.findTaskpolicy(isExecutable: { $0 == "/usr/bin/taskpolicy" }) == "/usr/bin/taskpolicy")
        #expect(BlenderRenderExecutor.findTaskpolicy(isExecutable: { $0 == "/usr/sbin/taskpolicy" }) == "/usr/sbin/taskpolicy")
        #expect(BlenderRenderExecutor.findTaskpolicy(isExecutable: { _ in false }) == nil)
    }

    @Test("Background priority runs under the taskpolicy that was found; none found runs Blender directly")
    func commandUsesFoundTool() {
        let configURL = URL(fileURLWithPath: "/tmp/cfg.json")
        let found = BlenderRenderExecutor.buildLaunchCommand(
            request: Self.request(), configURL: configURL, taskpolicyPath: "/usr/sbin/taskpolicy"
        )
        #expect(found.executablePath == "/usr/sbin/taskpolicy")
        #expect(found.arguments.prefix(2) == ["-b", Self.blender])

        let none = BlenderRenderExecutor.buildLaunchCommand(request: Self.request(), configURL: configURL, taskpolicyPath: nil)
        #expect(none.executablePath == Self.blender)
        #expect(none.arguments.first == "-b")
        #expect(!none.arguments.contains(Self.blender))

        let normal = BlenderRenderExecutor.buildLaunchCommand(
            request: Self.request(priority: .normal), configURL: configURL, taskpolicyPath: "/usr/sbin/taskpolicy"
        )
        #expect(normal.executablePath == Self.blender)
    }

    @Test("The default lookup never names a taskpolicy that isn't on this Mac")
    func defaultLookupExists() {
        let command = BlenderRenderExecutor.buildLaunchCommand(
            request: Self.request(), configURL: URL(fileURLWithPath: "/tmp/cfg.json")
        )
        #expect(FileManager.default.isExecutableFile(atPath: command.executablePath)
            || command.executablePath == Self.blender)
    }

    @Test("Without taskpolicy a background render still runs, at normal priority, and says so in the job log")
    func missingToolRendersAtNormalPriority() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("shotreview-taskpolicy-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let blend = root.appendingPathComponent("F.blend")
        try Data("BLENDER".utf8).write(to: blend)
        let argsFile = root.appendingPathComponent("args.txt")
        let fakeBlender = root.appendingPathComponent("blender.sh")
        try "#!/bin/sh\nprintf '%s\\n' \"$@\" > '\(argsFile.path)'\nexit 0\n".write(to: fakeBlender, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBlender.path)
        let logURL = root.appendingPathComponent("job.log")
        fm.createFile(atPath: logURL.path, contents: nil)

        let executor = BlenderRenderExecutor(findTaskpolicy: { nil })
        try await executor.execute(
            request: Self.request(blenderPath: fakeBlender.path, blendPath: blend.path,
                                  outputDir: root.appendingPathComponent("out").path, logURL: logURL),
            onStarted: { _ in }, onOutputLine: { _ in }
        )
        let log = try String(contentsOf: logURL, encoding: .utf8)
        #expect(log.contains("Couldn't find taskpolicy; rendering at normal priority."))
        let args = try String(contentsOf: argsFile, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(args.first == "-b")
        #expect(args.contains(blend.path))
    }
}
