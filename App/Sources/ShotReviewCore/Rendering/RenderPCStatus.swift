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

    /// The status for `state` with its own text: what is wrong, then what to do (or just "Ready to render.").
    public init(_ state: RenderPCState) {
        self.init(state: state, detail: state.nextStep.map { "\(state.reason) \($0)" } ?? state.reason)
    }

    static let unreachable = RenderPCStatus(.unreachable)
}

public extension RenderPCState {
    /// One short sentence: what is wrong (the first half of `RenderPCStatus.detail`, and of a fallback notice).
    var reason: String {
        switch self {
        case .ready: "Ready to render."
        case .busy: "The render PC is busy with another render."
        case .unreachable: "Can't reach the render PC."
        case .workerAsleep: "The render PC can't take renders yet."
        case .needsSetup: "The render PC needs a one-time setup."
        case .shamanOff: "File sharing is off in Flamenco on the render PC."
        case .shareNotConnected: "This Mac isn't connected to the render PC's Renders folder."
        }
    }

    /// What to do about it; nil when there is nothing to do.
    var nextStep: String? {
        switch self {
        case .ready: nil
        case .busy: "Finals wait in line there; previews render on this Mac."
        case .unreachable: "Check that it's on and that Tailscale is running on both computers."
        case .workerAsleep: "Start Flamenco on it, then press Check Again."
        case .needsSetup: "Copy the setup folder to it and double-click Install Shot Review Jobs."
        case .shamanOff: "Turn on file sharing in Flamenco's settings there, then press Check Again."
        case .shareNotConnected: "Press Connect."
        }
    }
}

// MARK: - Share mounting

public protocol ShareMounting: Sendable {
    /// True when the share is mounted afterwards (at `sharePath` or wherever `mountPoint` finds it). Never shows UI.
    func ensureMounted(sharePath: String, shareURL: String) async -> Bool
    /// Where the share is mounted now: `sharePath`, or another mount point of the same server share
    /// (`/Volumes/Renders-1`); nil when it isn't mounted.
    func mountPoint(sharePath: String, shareURL: String) -> String?
}

extension ShareMounting {
    public func mountPoint(sharePath: String, shareURL: String) -> String? { sharePath }
}

/// Mounts the frames share with NetFS, without any UI: only a login saved in the keychain is used.
public struct NetFSShareMounter: ShareMounting {
    private let mounts: @Sendable () -> [Mount]

    public init() { self.init(mounts: { NetFSShareMounter.currentMounts() }) }

    /// `mounts`: the mounted volumes (a test passes its own table).
    init(mounts: @escaping @Sendable () -> [Mount]) { self.mounts = mounts }

    struct Mount: Equatable, Sendable {
        /// `f_mntfromname`, for SMB `//user@host/Share`.
        let source: String
        let mountPoint: String
        /// `f_fstypename`, `smbfs` for SMB.
        let type: String
    }

    /// Whether an SMB mount's source names the same host and share as `shareURL` (case-insensitive, any user,
    /// `.local` or not).
    static func sourceMatches(_ source: String, shareURL: String) -> Bool {
        guard let url = URL(string: shareURL), url.scheme?.lowercased() == "smb", let host = url.host,
              let share = url.path.split(separator: "/").first.map(String.init),
              source.hasPrefix("//") else { return false }
        let rest = source.dropFirst(2)
        guard let slash = rest.firstIndex(of: "/") else { return false }
        let authority = rest[..<slash]
        let sourceHost = authority.split(separator: "@").last.map(String.init) ?? ""
        let sourceShare = rest[rest.index(after: slash)...].split(separator: "/").first.map(String.init) ?? ""
        func plainHost(_ text: String) -> String {
            var h = text.lowercased()
            if let colon = h.firstIndex(of: ":") { h = String(h[..<colon]) }
            while h.hasSuffix(".") { h.removeLast() }
            if h.hasSuffix(".local") { h.removeLast(6) }
            return h
        }
        let decodedShare = (sourceShare.removingPercentEncoding ?? sourceShare).lowercased()
        return plainHost(sourceHost) == plainHost(host) && decodedShare == share.lowercased()
    }

    /// The configured path when the share is mounted there, else any other SMB mount of the same share, else
    /// the configured path when anything is mounted there (the share under another name for the server).
    /// Answered from the mount table only: `statfs` on a hung SMB mount would block.
    static func mountPoint(sharePath: String, shareURL: String, in mounts: [Mount]) -> String? {
        let wanted = (sharePath as NSString).standardizingPath
        let ours = mounts.filter { $0.type == "smbfs" && sourceMatches($0.source, shareURL: shareURL) }
        if ours.contains(where: { $0.mountPoint == wanted }) { return wanted }
        if let other = ours.first { return other.mountPoint }
        return mounts.contains { $0.mountPoint == wanted } ? wanted : nil
    }

    /// The mounted volumes, from the kernel's table (no network call).
    static func currentMounts() -> [Mount] {
        var table: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&table, MNT_NOWAIT)
        guard count > 0, let table else { return [] }
        return (0..<Int(count)).map { index in
            var info = table[index]
            func text<T>(_ field: inout T) -> String {
                withUnsafeBytes(of: &field) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
            }
            return Mount(source: text(&info.f_mntfromname), mountPoint: text(&info.f_mntonname), type: text(&info.f_fstypename))
        }
    }

    public func mountPoint(sharePath: String, shareURL: String) -> String? {
        Self.mountPoint(sharePath: sharePath, shareURL: shareURL, in: mounts())
    }

    public func ensureMounted(sharePath: String, shareURL: String) async -> Bool {
        if mountPoint(sharePath: sharePath, shareURL: shareURL) != nil { return true }
        guard let url = URL(string: shareURL), url.scheme?.lowercased() == "smb" else { return false }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                // kNAUIOptionKey / kNAUIOptionNoUI: fail instead of asking for a password.
                let openOptions = NSMutableDictionary(dictionary: ["UIOption": "NoUI"])
                var mountPoints: Unmanaged<CFArray>?
                let status = NetFSMountURLSync(url as CFURL, nil, nil, nil, openOptions, nil, &mountPoints)
                mountPoints?.release()
                continuation.resume(returning: status == 0 && self.mountPoint(sharePath: sharePath, shareURL: shareURL) != nil)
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
    private let retryDelay: Duration

    public init(
        makeClient: @escaping @Sendable (URL) -> any FlamencoAPI,
        mounter: any ShareMounting,
        limit: Duration = .seconds(5),
        retryDelay: Duration = .seconds(1)
    ) {
        self.makeClient = makeClient
        self.mounter = mounter
        self.limit = limit
        self.retryDelay = retryDelay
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
        let retryDelay = self.retryDelay
        let outcome = await RenderPCAsync.race(timeout: limit) {
            try await Self.check(client: client, mounter: mounter, settings: settings, retryDelay: retryDelay)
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
        settings: RenderPCSettings,
        retryDelay: Duration
    ) async throws -> (RenderPCStatus, [String]) {
        do {
            _ = try await client.version()
        } catch FlamencoError.unreachable {
            // The first request after launch often fails (the network or the Local Network permission
            // isn't ready yet): ask once more before saying "not reachable", inside the same overall limit.
            try await Task.sleep(for: retryDelay)
            do {
                _ = try await client.version()
            } catch {
                return (.unreachable, [])
            }
        } catch {
            return (.unreachable, [])
        }
        let workers = try await client.workers()
        guard workers.contains(where: { $0.status == "awake" }) else {
            return (RenderPCStatus(.workerAsleep), [])
        }
        let types = try await client.jobTypes()
        guard let render = types.first(where: { $0.name == FlamencoRenderExecutor.renderJobType }),
              render.scriptVersion == FlamencoRenderExecutor.jobScriptVersion else {
            return (RenderPCStatus(.needsSetup), [])
        }
        guard try await client.shamanEnabled() else {
            return (RenderPCStatus(.shamanOff), [])
        }
        guard await mounter.ensureMounted(sharePath: settings.sharePath, shareURL: settings.effectiveShareURL) else {
            return (RenderPCStatus(.shareNotConnected), [])
        }
        let jobs = try await client.jobs()
        let finishedCleanups = jobs.filter(FlamencoRenderExecutor.isFinishedCleanupOfOurs).map(\.id)
        let foreignWork = jobs.contains { job in
            (job.status == "active" || job.status == "queued")
                && job.metadata?["submitter"] != FlamencoRenderExecutor.submitter
        }
        if foreignWork {
            return (RenderPCStatus(.busy), finishedCleanups)
        }
        return (RenderPCStatus(.ready), finishedCleanups)
    }
}
