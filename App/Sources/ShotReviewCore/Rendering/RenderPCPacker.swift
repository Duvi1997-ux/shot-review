import Foundation
import os

// MARK: - Request and result

public struct PackRequest: Sendable {
    public let blendPath: String
    public let projectFolder: String
    public let managerURL: String
    /// `shotreview/<job uuid>`; Shaman may add a suffix (see `PackResult.checkoutPath`).
    public let checkoutName: String
    public let extras: [(local: URL, inCheckout: String)]
    public let blenderPath: String
    /// The job's log file; the helper's output is appended to it.
    public let logURL: URL?

    public init(
        blendPath: String,
        projectFolder: String,
        managerURL: String,
        checkoutName: String,
        extras: [(local: URL, inCheckout: String)],
        blenderPath: String,
        logURL: URL? = nil
    ) {
        self.blendPath = blendPath
        self.projectFolder = projectFolder
        self.managerURL = managerURL
        self.checkoutName = checkoutName
        self.extras = extras
        self.blenderPath = blenderPath
        self.logURL = logURL
    }
}

public struct PackResult: Sendable, Equatable {
    public let checkoutPath: String
    public let blendInCheckout: String
    public let missingFiles: [String]

    public init(checkoutPath: String, blendInCheckout: String, missingFiles: [String]) {
        self.checkoutPath = checkoutPath
        self.blendInCheckout = blendInCheckout
        self.missingFiles = missingFiles
    }
}

public protocol RenderPCPacking: Sendable {
    func pack(
        _ request: PackRequest,
        onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
        onProgress: @escaping @Sendable (_ done: Int64, _ total: Int64) -> Void
    ) async throws -> PackResult
}

// MARK: - Helper output

/// One `[shotreview] …` line of `Tools/pack_for_render_pc.py`.
enum PackLine: Equatable {
    case trace(files: Int, bytes: Int64)
    case missing(String)
    case upload(done: Int64, total: Int64)
    case checkout(String)
    case blend(String)
    case error(String)

    static func parse(_ raw: String) -> PackLine? {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "[shotreview] "
        guard line.hasPrefix(prefix) else { return nil }
        let body = line.dropFirst(prefix.count)
        if body.hasPrefix("error:") {
            return .error(body.dropFirst("error:".count).trimmingCharacters(in: .whitespaces))
        }
        guard let space = body.firstIndex(of: " ") else { return nil }
        let word = body[..<space]
        let rest = String(body[body.index(after: space)...])
        switch word {
        case "trace":
            let parts = rest.split(separator: " ")
            guard parts.count == 2, let files = Int(parts[0]), let bytes = Int64(parts[1]) else { return nil }
            return .trace(files: files, bytes: bytes)
        case "missing":
            return .missing(rest)
        case "upload":
            let parts = rest.split(separator: "/")
            guard parts.count == 2, let done = Int64(parts[0]), let total = Int64(parts[1]) else { return nil }
            return .upload(done: done, total: total)
        case "checkout":
            return .checkout(rest)
        case "blend":
            return .blend(rest)
        default:
            return nil
        }
    }
}

/// Collects the helper's lines and turns its exit into a result or an error.
struct PackOutcome {
    private(set) var missing: [String] = []
    private(set) var checkout: String?
    private(set) var blend: String?
    private(set) var errorText: String?
    private(set) var tail: [String] = []

    mutating func ingest(_ line: String) {
        if !line.isEmpty {
            tail.append(line)
            if tail.count > 6 { tail.removeFirst(tail.count - 6) }
        }
        switch PackLine.parse(line) {
        case .missing(let path): missing.append(path)
        case .checkout(let path): checkout = path
        case .blend(let path): blend = path
        case .error(let text): errorText = text
        default: break
        }
    }

    /// `stopped`: the helper was terminated (by the user or the time-out) rather than exiting by itself.
    func result(exitCode: Int32, stopped: Bool) throws -> PackResult {
        if stopped { throw RenderQueueError.uploadInterrupted }
        if let errorText, errorText.hasPrefix("Can't reach") { throw RenderQueueError.uploadInterrupted }
        if exitCode == 0, let checkout, let blend {
            return PackResult(checkoutPath: checkout, blendInCheckout: blend, missingFiles: missing)
        }
        let detail = errorText ?? tail.joined(separator: " | ")
        throw RenderQueueError.blenderExited(code: exitCode == 0 ? 1 : exitCode, detail: detail)
    }
}

// MARK: - Runner

/// Runs `Tools/pack_for_render_pc.py` in a headless Blender and reads its `[shotreview]` lines.
public struct BlenderPackRunner: RenderPCPacking {
    static let wheelName = "vendor/blender_asset_tracer-2.1.0-py3-none-any.whl"

    private let paths: AppPaths
    private let inactivityLimit: Duration

    /// `inactivityLimit`: the helper waits for its own second Blender without a limit, so it is stopped
    /// once it prints nothing for this long. There is no total limit: a first upload of a big scene over a
    /// slow link takes as long as it takes, printing progress all the while.
    public init(paths: AppPaths = .default, inactivityLimit: Duration = .seconds(10 * 60)) {
        self.paths = paths
        self.inactivityLimit = inactivityLimit
    }

    var hashCacheURL: URL {
        paths.appSupportDir.appendingPathComponent("render-pc-hash-cache.json")
    }

    static func arguments(for request: PackRequest, script: URL, wheel: URL, hashCache: URL) -> [String] {
        var args = [
            "-b", "--factory-startup", "--python", script.path, "--",
            "--blend", request.blendPath,
            "--project", request.projectFolder,
            "--manager", request.managerURL,
            "--checkout", request.checkoutName,
            "--bat-wheel", wheel.path,
            "--hash-cache", hashCache.path,
        ]
        for extra in request.extras {
            args += ["--extra", "\(extra.local.path)=\(extra.inCheckout)"]
        }
        return args
    }

    public func pack(
        _ request: PackRequest,
        onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
        onProgress: @escaping @Sendable (_ done: Int64, _ total: Int64) -> Void
    ) async throws -> PackResult {
        guard FileManager.default.isExecutableFile(atPath: request.blenderPath) else {
            throw RenderQueueError.blenderNotFound(request.blenderPath)
        }
        guard let script = AppPaths.scriptURL(named: "pack_for_render_pc.py"),
              let wheel = AppPaths.scriptURL(named: Self.wheelName) else {
            throw RenderQueueError.renderScriptNotFound
        }
        try? FileManager.default.createDirectory(at: paths.appSupportDir, withIntermediateDirectories: true)
        let arguments = Self.arguments(for: request, script: script, wheel: wheel, hashCache: hashCacheURL)

        let log = JobLogFile(url: request.logURL)
        log.append("[shotreview] Packing for the render PC: \(request.blenderPath) \(arguments.joined(separator: " "))")
        let collector = PackCollector(log: log, onProgress: onProgress)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: request.blenderPath)
        process.arguments = arguments
        process.environment = ProcessRunner.blenderEnvironment()
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let handle = PackProcessHandle(process)
        let watchdog = Task.detached { [inactivityLimit] in
            while !Task.isCancelled {
                let quiet = collector.quietFor()
                if quiet >= inactivityLimit {
                    log.append("[shotreview] The pack helper printed nothing for \(inactivityLimit); stopped it.")
                    handle.terminate()
                    return
                }
                try? await Task.sleep(for: inactivityLimit - quiet)
            }
        }
        defer { watchdog.cancel() }

        // The result is decided only once the helper has exited AND its output has reached its end: every
        // chunk goes through the one readability handler, in order, so the last lines are never lost.
        let exitCode: Int32 = try await withCheckedThrowingContinuation { continuation in
            let reader = pipe.fileHandleForReading
            let join = PackExitJoin { result in
                reader.readabilityHandler = nil
                if case .success = result { collector.finish() }
                continuation.resume(with: result)
            }
            reader.readabilityHandler = { h in
                let data = h.availableData
                if data.isEmpty {
                    h.readabilityHandler = nil
                    join.outputEnded()
                } else {
                    collector.append(data)
                }
            }
            process.terminationHandler = { proc in
                join.exited(proc.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                join.failed(error)
                return
            }
            onStarted(handle)
        }
        return try collector.result(exitCode: exitCode, stopped: handle.wasTerminated)
    }
}

/// Resumes once, when the helper has exited and its output has ended (or it couldn't start). A process
/// whose output never ends after it exited (a child kept the pipe open) is let go after `outputGrace`.
private final class PackExitJoin: @unchecked Sendable {
    static let outputGrace: TimeInterval = 5
    private let lock = OSAllocatedUnfairLock()
    private var exitCode: Int32?
    private var ended = false
    private var done = false
    private let finish: @Sendable (Result<Int32, any Error>) -> Void

    init(finish: @escaping @Sendable (Result<Int32, any Error>) -> Void) {
        self.finish = finish
    }

    func outputEnded() {
        complete(code: nil, ended: true)
    }

    func exited(_ code: Int32) {
        complete(code: code, ended: false)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.outputGrace) { [self] in
            complete(code: nil, ended: true)
        }
    }

    func failed(_ error: any Error) {
        let go: Bool = lock.withLock {
            guard !done else { return false }
            done = true
            return true
        }
        if go { finish(.failure(error)) }
    }

    private func complete(code: Int32?, ended newlyEnded: Bool) {
        let result: Int32? = lock.withLock {
            if let code { exitCode = code }
            if newlyEnded { ended = true }
            guard !done, ended, let exitCode else { return nil }
            done = true
            return exitCode
        }
        if let result { finish(.success(result)) }
    }
}

/// Terminates the pack helper once; remembers that it did.
private final class PackProcessHandle: RenderRunningProcess, @unchecked Sendable {
    private let process: Process
    private let lock = OSAllocatedUnfairLock()
    private var terminated = false

    init(_ process: Process) { self.process = process }

    var wasTerminated: Bool { lock.withLock { terminated } }

    func terminate() {
        lock.withLock {
            guard !terminated else { return }
            terminated = true
            if process.isRunning { process.terminate() }
        }
    }
}

/// Splits the helper's output into lines, logs them and reports upload progress.
private final class PackCollector: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private let log: JobLogFile
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private var buffer = Data()
    private var outcome = PackOutcome()
    private var lastOutput = ContinuousClock.now

    init(log: JobLogFile, onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.log = log
        self.onProgress = onProgress
    }

    /// How long since the helper last printed anything (or since it was started).
    func quietFor() -> Duration {
        lock.withLock { lastOutput.duration(to: .now) }
    }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        log.appendRaw(chunk)
        let lines: [String] = lock.withLock {
            lastOutput = .now
            buffer.append(chunk)
            var lines: [String] = []
            while let newline = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                lines.append(String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self))
                buffer.removeSubrange(buffer.startIndex...newline)
            }
            return lines
        }
        lines.forEach(handle)
    }

    func finish() {
        let rest: String? = lock.withLock {
            defer { buffer.removeAll() }
            return buffer.isEmpty ? nil : String(decoding: buffer, as: UTF8.self)
        }
        if let rest { handle(rest) }
    }

    func result(exitCode: Int32, stopped: Bool) throws -> PackResult {
        try lock.withLock { outcome }.result(exitCode: exitCode, stopped: stopped)
    }

    private func handle(_ line: String) {
        lock.withLock { outcome.ingest(line) }
        if case .upload(let done, let total) = PackLine.parse(line) {
            onProgress(done, total)
        }
    }
}
