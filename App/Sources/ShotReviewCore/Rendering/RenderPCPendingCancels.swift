import Foundation
import os

/// A stop Shot Review couldn't send because the render PC was out of reach, or a job that may exist
/// without Shot Review knowing its id (a submit whose answer was lost: a "watch" entry).
struct PendingCancel: Codable, Equatable, Sendable {
    var id: UUID
    /// The Flamenco job; nil for a watch entry (only the Shot Review job and attempt are known).
    var jobId: String?
    /// The Shot Review job id (lower-case uuid) and attempt: they name the frames folder.
    var shotreviewJob: String
    var attempt: Int
    var rendersRoot: String
    var recordedAt: Date
    /// Whether the frames folder is removed too (false when it holds the only copy of rendered frames).
    var cleanFolder: Bool

    init(
        id: UUID = UUID(), jobId: String?, shotreviewJob: String, attempt: Int, rendersRoot: String,
        recordedAt: Date = Date(), cleanFolder: Bool = true
    ) {
        self.id = id
        self.jobId = jobId
        self.shotreviewJob = shotreviewJob
        self.attempt = attempt
        self.rendersRoot = rendersRoot
        self.recordedAt = recordedAt
        self.cleanFolder = cleanFolder
    }

    private enum CodingKeys: String, CodingKey {
        case id, jobId, shotreviewJob, attempt, rendersRoot, recordedAt, cleanFolder
    }

    /// Lists written before `recordedAt` or `cleanFolder` existed still load (recorded now, folder cleaned).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        jobId = try c.decodeIfPresent(String.self, forKey: .jobId)
        shotreviewJob = try c.decode(String.self, forKey: .shotreviewJob)
        attempt = try c.decode(Int.self, forKey: .attempt)
        rendersRoot = try c.decode(String.self, forKey: .rendersRoot)
        recordedAt = try c.decodeIfPresent(Date.self, forKey: .recordedAt) ?? Date()
        cleanFolder = try c.decodeIfPresent(Bool.self, forKey: .cleanFolder) ?? true
    }

    var folder: String { "\(shotreviewJob)-\(attempt)" }
    var isWatch: Bool { jobId == nil }
}

/// Stops waiting for the render PC, kept in `<app support>/render-pc-pending-cancels.json`.
struct PendingCancelStore: Sendable {
    /// A watch entry whose job never shows up is dropped after this long.
    static let watchLifetime: TimeInterval = 24 * 60 * 60

    let url: URL
    private let logger: RotatingLogger

    /// One lock for every store in the process: they may share the file.
    private static let fileLock = OSAllocatedUnfairLock()
    private struct DrainState {
        var running: [URL: (token: Int, task: Task<Void, Never>)] = [:]
        var nextToken = 0
        /// Shot Review jobs an `execute` is handling right now: their fate is decided there, not by a drain.
        var claimed: Set<String> = []
    }
    private static let state = OSAllocatedUnfairLock(initialState: DrainState())

    init(paths: AppPaths) {
        url = paths.appSupportDir.appendingPathComponent("render-pc-pending-cancels.json")
        logger = RotatingLogger(logsDir: paths.logsDir)
    }

    // MARK: Entries

    func load() -> [PendingCancel] {
        Self.fileLock.withLock { read() }
    }

    func add(_ entry: PendingCancel) {
        Self.fileLock.withLock {
            var entries = read()
            entries.append(entry)
            write(entries)
        }
    }

    func remove(id: UUID) {
        Self.fileLock.withLock {
            write(read().filter { $0.id != id })
        }
    }

    /// Forgets the entries (saved stops and watches) of the attempts `startFresh` just adopted or swept.
    /// Every other entry stays, so a job the Manager lists even later is still cancelled.
    func removeSettled(shotreviewJob: String, attempts: Set<Int>) {
        Self.fileLock.withLock {
            let entries = read()
            let kept = entries.filter { $0.shotreviewJob != shotreviewJob || !attempts.contains($0.attempt) }
            if kept.count != entries.count { write(kept) }
        }
    }

    private func read() -> [PendingCancel] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        do {
            return try ShotReviewJSON.makeDecoder().decode([PendingCancel].self, from: data)
        } catch {
            // Never let the next write silently drop saved stops: keep the unreadable file beside it.
            let stamp = Int(Date().timeIntervalSince1970)
            let aside = url.deletingLastPathComponent()
                .appendingPathComponent("render-pc-pending-cancels.corrupt-\(stamp).json")
            try? FileManager.default.moveItem(at: url, to: aside)
            logger.log("Unreadable render PC stop list moved to \(aside.lastPathComponent)", category: "render")
            return []
        }
    }

    private func write(_ entries: [PendingCancel]) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? AtomicStore.encodeAndWriteAtomic(entries, to: url)
    }

    // MARK: Claims

    func claim(_ shotreviewJob: String) {
        _ = Self.state.withLock { $0.claimed.insert(shotreviewJob) }
    }

    func release(_ shotreviewJob: String) {
        _ = Self.state.withLock { $0.claimed.remove(shotreviewJob) }
    }

    private static func isClaimed(_ shotreviewJob: String) -> Bool {
        state.withLock { $0.claimed.contains(shotreviewJob) }
    }

    // MARK: Drain

    /// Waits for a drain of this file that is already running (none: returns at once).
    func waitForDrain() async {
        let running = Self.state.withLock { $0.running[url]?.task }
        await running?.value
    }

    /// Sends the saved stops in the background, unless a drain of this file is already running.
    @discardableResult
    /// `sparing`: a Shot Review job whose entries this drain leaves alone (it is about to run).
    func startDrain(client: any FlamencoAPI, timeout: Duration, sparing: String? = nil) -> Task<Void, Never>? {
        guard !load().isEmpty else { return nil }
        let url = self.url
        return Self.state.withLock { state in
            if let running = state.running[url] { return running.task }
            state.nextToken += 1
            let token = state.nextToken
            let task = Task.detached {
                await self.runDrain(client: client, timeout: timeout, sparing: sparing)
                Self.state.withLock { state in
                    if state.running[url]?.token == token { state.running[url] = nil }
                }
            }
            state.running[url] = (token, task)
            return task
        }
    }

    /// Sends the saved stops and waits for them (never longer than `timeout`, never throws).
    func drain(client: any FlamencoAPI, timeout: Duration) async {
        await startDrain(client: client, timeout: timeout)?.value
    }

    /// `unusableRoot`: settled, but its frames folder can't be cleaned (the renders root isn't a plain drive path).
    private enum Resolution { case done, keep, expired, unusableRoot }

    /// Cancel, delete, then the frames-folder cleanup for each entry. An entry is removed only once
    /// the PC answered for it; an entry that can't be settled now is skipped, not a reason to stop.
    private func runDrain(client: any FlamencoAPI, timeout: Duration, sparing: String?) async {
        let entries = load()
        guard !entries.isEmpty else { return }
        // One overall limit; each call gets a share of it, so one stuck entry can't use it all up.
        let callLimit = timeout / 4
        _ = await RenderPCAsync.race(timeout: timeout) {
            var listing: [FlamencoJob]?
            var listed = false
            for entry in entries {
                if entry.shotreviewJob == sparing || Self.isClaimed(entry.shotreviewJob) { continue }
                if entry.isWatch && !listed {
                    listed = true
                    if case .value(let jobs) = await RenderPCAsync.race(timeout: callLimit, { try await client.jobs() }) {
                        listing = jobs
                    }
                }
                switch await Self.resolve(entry, listing: listing, client: client, timeout: callLimit) {
                case .done:
                    self.remove(id: entry.id)
                case .expired:
                    self.remove(id: entry.id)
                    self.logger.log("Gave up watching for render PC job \(entry.folder): it never showed up.", category: "render")
                case .unusableRoot:
                    self.remove(id: entry.id)
                    self.logger.log(
                        "Didn't clean up \(entry.folder) on the render PC: the renders folder \(entry.rendersRoot) isn't a plain drive path.",
                        category: "render"
                    )
                case .keep:
                    continue
                }
            }
        }
    }

    private static func resolve(
        _ entry: PendingCancel, listing: [FlamencoJob]?, client: any FlamencoAPI, timeout: Duration
    ) async -> Resolution {
        var jobs: [(id: String, live: Bool)] = []
        if let jobId = entry.jobId {
            jobs = [(jobId, true)]
        } else {
            guard let listing else { return .keep }
            jobs = listing.filter {
                $0.type == FlamencoRenderExecutor.renderJobType
                    && $0.metadata?["submitter"] == FlamencoRenderExecutor.submitter
                    && $0.metadata?["shotreview_job"] == entry.shotreviewJob
                    && FlamencoRenderExecutor.attempt(of: $0) == entry.attempt
            }.map { ($0.id, FlamencoRenderExecutor.liveStatuses.contains($0.status)) }
            if jobs.isEmpty {
                // Not listed (yet): the Manager may list it late. Keep watching for a day.
                return Date().timeIntervalSince(entry.recordedAt) > watchLifetime ? .expired : .keep
            }
        }
        for job in jobs {
            if job.live {
                let cancel = await RenderPCAsync.race(timeout: timeout) {
                    try await client.setStatus(jobId: job.id, status: "cancel-requested", reason: FlamencoRenderExecutor.stopReason)
                }
                if FlamencoRenderExecutor.isUnreachable(cancel) { return .keep }  // a 404 or a refusal is an answer
            }
            let delete = await RenderPCAsync.race(timeout: timeout) { try await client.deleteJob(id: job.id) }
            if FlamencoRenderExecutor.isUnreachable(delete) { return .keep }
        }
        // The folder holds the only copy of frames that never reached the Mac: keep it.
        guard entry.cleanFolder else { return .done }
        guard let cleanup = FlamencoRenderExecutor.cleanupSubmission(
            folder: entry.folder,
            rendersRoot: entry.rendersRoot,
            metadata: ["submitter": FlamencoRenderExecutor.submitter, "shotreview_job": entry.shotreviewJob,
                       "attempt": String(entry.attempt)]
        ) else { return .unusableRoot }
        let submit = await RenderPCAsync.race(timeout: timeout) { try await client.submit(cleanup) }
        return FlamencoRenderExecutor.isUnreachable(submit) ? .keep : .done
    }
}
