import Foundation

/// Runs a short child process to completion and collects what it printed. Used by shot detection,
/// the setup checks and installs, the MCP server's app launch and the Claude pill.
///
/// Render jobs keep their own launcher in `RenderQueue` (`BlenderRenderExecutor`), because they
/// stream log lines while running, hand out a handle for pause/stop and may run under `taskpolicy`;
/// they share only `blenderEnvironment()` from here.
public enum ProcessRunner {
    public struct Output: Sendable {
        /// The child's exit status; -2 when it was stopped after `timeout`.
        public let exitCode: Int32
        public let stdout: String
        public let stderr: String
    }

    /// The environment Blender children get: this process's, with `TMPDIR` set to `/tmp` when it is
    /// missing or empty (Blender needs a writable temp folder).
    public static func blenderEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        if env["TMPDIR"]?.isEmpty ?? true {
            env["TMPDIR"] = "/tmp"
        }
        return env
    }

    /// Runs the process without holding a Swift concurrency thread: the blocking wait happens on a
    /// GCD queue. Throws only when the process can't be started.
    public static func run(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeout: TimeInterval? = nil,
        captureOutput: Bool = true
    ) async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    try runBlocking(
                        executable: executable,
                        arguments: arguments,
                        environment: environment,
                        timeout: timeout,
                        captureOutput: captureOutput
                    )
                })
            }
        }
    }

    /// Runs the process and blocks the calling thread until it ends. stdout and stderr are drained
    /// at the same time, so a chatty child can never block on a full pipe. With a `timeout` the child
    /// is terminated (then killed) when it runs longer. `nil` environment inherits this process's.
    public static func runBlocking(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeout: TimeInterval? = nil,
        captureOutput: Bool = true
    ) throws -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }

        let outPipe = captureOutput ? Pipe() : nil
        let errPipe = captureOutput ? Pipe() : nil
        process.standardOutput = outPipe ?? FileHandle.nullDevice
        process.standardError = errPipe ?? FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            throw error
        }

        let outBox = PipeDataBox()
        let errBox = PipeDataBox()
        let readers = DispatchGroup()
        for case let (pipe?, box) in [(outPipe, outBox), (errPipe, errBox)] {
            readers.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                box.set(pipe.fileHandleForReading.readDataToEndOfFile())
                readers.leave()
            }
        }

        var timedOut = false
        if let timeout {
            if exited.wait(timeout: .now() + timeout) == .timedOut {
                timedOut = true
                process.terminate()
                if exited.wait(timeout: .now() + 5) == .timedOut {
                    kill(process.processIdentifier, SIGKILL)
                    _ = exited.wait(timeout: .now() + 2)
                }
            }
        } else {
            exited.wait()
        }
        // A grandchild could keep the pipes open; don't wait on them forever.
        _ = readers.wait(timeout: .now() + 5)

        var stderr = String(data: errBox.get(), encoding: .utf8) ?? ""
        if timedOut, let timeout {
            stderr += (stderr.isEmpty ? "" : "\n") + "Timed out after \(Int(timeout)) s."
        }
        return Output(
            exitCode: timedOut ? -2 : process.terminationStatus,
            stdout: String(data: outBox.get(), encoding: .utf8) ?? "",
            stderr: stderr
        )
    }
}

/// Thread-safe holder for data read from a pipe on a background queue.
private final class PipeDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ newData: Data) {
        lock.lock(); defer { lock.unlock() }
        data = newData
    }

    func get() -> Data {
        lock.lock(); defer { lock.unlock() }
        return data
    }
}
