import Foundation
import os

/// A stop Shot Review couldn't send because the render PC was out of reach.
struct PendingCancel: Codable, Equatable, Sendable {
    var id: UUID
    /// The Flamenco job; nil when only the Shot Review job is known (a submit whose answer was lost).
    var jobId: String?
    /// The Shot Review job id (lower-case uuid) and attempt: they name the frames folder.
    var shotreviewJob: String
    var attempt: Int
    var rendersRoot: String

    init(id: UUID = UUID(), jobId: String?, shotreviewJob: String, attempt: Int, rendersRoot: String) {
        self.id = id
        self.jobId = jobId
        self.shotreviewJob = shotreviewJob
        self.attempt = attempt
        self.rendersRoot = rendersRoot
    }

    var folder: String { "\(shotreviewJob)-\(attempt)" }
}

/// Stops waiting for the render PC, kept in `<app support>/render-pc-pending-cancels.json`.
struct PendingCancelStore: Sendable {
    let url: URL
    /// One lock for every store in the process: they may share the file.
    private static let lock = OSAllocatedUnfairLock()

    init(paths: AppPaths) {
        url = paths.appSupportDir.appendingPathComponent("render-pc-pending-cancels.json")
    }

    func load() -> [PendingCancel] {
        Self.lock.withLock { read() }
    }

    func add(_ entry: PendingCancel) {
        Self.lock.withLock {
            var entries = read()
            entries.append(entry)
            write(entries)
        }
    }

    func remove(id: UUID) {
        Self.lock.withLock {
            write(read().filter { $0.id != id })
        }
    }

    private func read() -> [PendingCancel] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([PendingCancel].self, from: data)) ?? []
    }

    private func write(_ entries: [PendingCancel]) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? AtomicStore.encodeAndWriteAtomic(entries, to: url)
    }

    /// Sends the saved stops: cancel, delete, then the frames-folder cleanup. An entry is removed only
    /// once the PC answered; the first unreachable call ends the drain. Never longer than `timeout`
    /// in all, never throws.
    func drain(client: any FlamencoAPI, timeout: Duration) async {
        let entries = load()
        guard !entries.isEmpty else { return }
        _ = await RenderPCAsync.race(timeout: timeout) {
            for entry in entries {
                guard await Self.resolve(entry, client: client, timeout: timeout) else { return }
                self.remove(id: entry.id)
            }
        }
    }

    /// True when the PC answered for this entry (it is done with).
    private static func resolve(_ entry: PendingCancel, client: any FlamencoAPI, timeout: Duration) async -> Bool {
        var jobIds: [String] = []
        if let jobId = entry.jobId {
            jobIds = [jobId]
        } else {
            let listed = await RenderPCAsync.race(timeout: timeout) { try await client.jobs() }
            guard case .value(let jobs) = listed else { return false }
            jobIds = jobs.filter {
                $0.type == FlamencoRenderExecutor.renderJobType
                    && $0.metadata?["submitter"] == FlamencoRenderExecutor.submitter
                    && $0.metadata?["shotreview_job"] == entry.shotreviewJob
                    && FlamencoRenderExecutor.attempt(of: $0) == entry.attempt
            }.map(\.id)
        }
        for id in jobIds {
            let cancel = await RenderPCAsync.race(timeout: timeout) {
                try await client.setStatus(jobId: id, status: "cancel-requested", reason: FlamencoRenderExecutor.stopReason)
            }
            if FlamencoRenderExecutor.isUnreachable(cancel) { return false }  // a 404 or a refusal is an answer
            let delete = await RenderPCAsync.race(timeout: timeout) { try await client.deleteJob(id: id) }
            if FlamencoRenderExecutor.isUnreachable(delete) { return false }
        }
        if entry.jobId != nil || !jobIds.isEmpty {
            let cleanup = FlamencoRenderExecutor.cleanupSubmission(
                folder: entry.folder,
                rendersRoot: entry.rendersRoot,
                metadata: ["submitter": FlamencoRenderExecutor.submitter, "shotreview_job": entry.shotreviewJob,
                           "attempt": String(entry.attempt)]
            )
            _ = await RenderPCAsync.race(timeout: timeout) { try await client.submit(cleanup) }
        }
        return true
    }
}
