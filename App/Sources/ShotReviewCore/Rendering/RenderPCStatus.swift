import Darwin
import Foundation
import NetFS

// MARK: - Status

public enum RenderPCState: String, Codable, Sendable {
    case ready, busy, unreachable, workerAsleep, needsSetup, shamanOff, shareNotConnected
}

public struct RenderPCStatus: Codable, Equatable, Sendable {
    public let state: RenderPCState
    /// User-facing.
    public let detail: String

    public init(state: RenderPCState, detail: String) {
        self.state = state
        self.detail = detail
    }

    static let unreachable = RenderPCStatus(state: .unreachable, detail: "Render PC not reachable.")
}

// MARK: - Share mounting

public protocol ShareMounting: Sendable {
    /// True when `sharePath` is a mounted volume afterwards. Never shows UI.
    func ensureMounted(sharePath: String, shareURL: String) async -> Bool
}

/// Mounts the frames share with NetFS, without any UI: only a login saved in the keychain is used.
public struct NetFSShareMounter: ShareMounting {
    public init() {}

    public func ensureMounted(sharePath: String, shareURL: String) async -> Bool {
        if Self.isMountPoint(sharePath) { return true }
        guard let url = URL(string: shareURL), url.scheme?.lowercased() == "smb" else { return false }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                // kNAUIOptionKey / kNAUIOptionNoUI: fail instead of asking for a password.
                let openOptions = NSMutableDictionary(dictionary: ["UIOption": "NoUI"])
                var mountPoints: Unmanaged<CFArray>?
                let status = NetFSMountURLSync(url as CFURL, nil, nil, nil, openOptions, nil, &mountPoints)
                mountPoints?.release()
                continuation.resume(returning: status == 0 && Self.isMountPoint(sharePath))
            }
        }
    }

    static func isMountPoint(_ path: String) -> Bool {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return false }
        let mountedOn = withUnsafeBytes(of: &info.f_mntonname) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return mountedOn == (path as NSString).standardizingPath
    }
}

// MARK: - Checker

public struct RenderPCChecker: Sendable {
    private let makeClient: @Sendable (URL) -> any FlamencoAPI
    let mounter: any ShareMounting
    private let limit: Duration

    public init(
        makeClient: @escaping @Sendable (URL) -> any FlamencoAPI,
        mounter: any ShareMounting,
        limit: Duration = .seconds(5)
    ) {
        self.makeClient = makeClient
        self.mounter = mounter
        self.limit = limit
    }

    func client(for settings: RenderPCSettings) -> (any FlamencoAPI)? {
        guard let address = RenderPCSettings.normalizedAddress(settings.address),
              let url = URL(string: address) else { return nil }
        return makeClient(url)
    }

    /// Checks, in order: Manager answers, a worker is awake, the job type is installed at the expected
    /// version, Shaman is on, the share is mounted, nobody else's job is active or queued. At most `limit`.
    public func status(settings: RenderPCSettings) async -> RenderPCStatus {
        guard let client = client(for: settings) else { return .unreachable }
        let mounter = self.mounter
        let outcome = await RenderPCAsync.race(timeout: limit) {
            try await Self.check(client: client, mounter: mounter, settings: settings)
        }
        guard case .value(let (status, finishedCleanups)) = outcome else { return .unreachable }
        if !finishedCleanups.isEmpty {
            // Finished cleanup jobs of ours are removed on the side; the status doesn't wait for it.
            Task.detached {
                for id in finishedCleanups { try? await client.deleteJob(id: id) }
            }
        }
        return status
    }

    private static func check(
        client: any FlamencoAPI,
        mounter: any ShareMounting,
        settings: RenderPCSettings
    ) async throws -> (RenderPCStatus, [String]) {
        do {
            _ = try await client.version()
        } catch {
            return (.unreachable, [])
        }
        let workers = try await client.workers()
        guard workers.contains(where: { $0.status == "awake" }) else {
            return (RenderPCStatus(state: .workerAsleep, detail: "The render PC's worker isn't running."), [])
        }
        let types = try await client.jobTypes()
        guard let render = types.first(where: { $0.name == FlamencoRenderExecutor.renderJobType }),
              render.scriptVersion == FlamencoRenderExecutor.jobScriptVersion else {
            return (RenderPCStatus(state: .needsSetup, detail: "The render PC needs its one-time setup."), [])
        }
        guard try await client.shamanEnabled() else {
            return (RenderPCStatus(state: .shamanOff, detail: "Shaman storage is off on the render PC. Turn it on in the Flamenco Manager's settings."), [])
        }
        guard await mounter.ensureMounted(sharePath: settings.sharePath, shareURL: settings.shareURL) else {
            return (RenderPCStatus(state: .shareNotConnected, detail: "The Renders share isn't connected."), [])
        }
        let jobs = try await client.jobs()
        let finishedCleanups = jobs.filter(FlamencoRenderExecutor.isFinishedCleanupOfOurs).map(\.id)
        let foreignWork = jobs.contains { job in
            (job.status == "active" || job.status == "queued")
                && job.metadata?["submitter"] != FlamencoRenderExecutor.submitter
        }
        if foreignWork {
            return (RenderPCStatus(state: .busy, detail: "Render PC is busy with another render."), finishedCleanups)
        }
        let ready = RenderPCStatus(
            state: .ready,
            detail: "Ready. The worker is awake and the job script is up to date."
        )
        return (ready, finishedCleanups)
    }
}
