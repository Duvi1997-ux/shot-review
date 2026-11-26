import Foundation
import os

// MARK: - Executor

/// Renders a job on the render PC: packs the scene into a Shaman checkout, submits a `shotreview-render`
/// Flamenco job, copies finished frames from the share into the local frames folder, then tidies the PC.
/// Network trouble after submitting never fails a job: it shows "Reconnecting…" and keeps trying.
public struct FlamencoRenderExecutor: RenderExecutor {
    public static let jobScriptVersion = 1
    static let renderJobType = "shotreview-render"
    static let cleanupJobType = "shotreview-cleanup"
    static let submitter = "shot-review"
    static let flamencoPriority = 80
    static let stopReason = "Stopped in Shot Review"
    static let liveStatuses: Set<String> = ["queued", "active", "requeueing", "paused", "pause-requested", "under-construction"]

    let packer: any RenderPCPacking
    let checker: RenderPCChecker
    let pollInterval: Duration
    let listTimeout: Duration
    let reconnectDelay: Duration
    let maxReconnectDelay: Duration
    let share: any RenderPCShareAccess
    let blenderVersion: @Sendable (String) -> String?
    let pendingCancels: PendingCancelStore
    /// How long after `completed` frames are still looked for (macOS's SMB listing can be a minute stale)
    /// before the job fails. Only usable time counts (the Manager answered, the share was listed); time spent
    /// "Reconnecting…" doesn't.
    let missingFramesGrace: Duration
    /// How long a listed frame that couldn't be opened or read is left alone before it is tried again.
    let failedNameBackoff: Duration
    /// How long a listed frame that copied as an incomplete PNG is left alone before it is copied again.
    let truncatedNameBackoff: Duration
    private let logger: RotatingLogger

    /// Clients come from `checker.client(for:)`, so the check and the render use the same address rules.
    public init(
        packer: any RenderPCPacking,
        checker: RenderPCChecker,
        pollInterval: Duration = .seconds(2),
        listTimeout: Duration = .seconds(5),
        reconnectDelay: Duration = .seconds(2),
        maxReconnectDelay: Duration = .seconds(30),
        share: any RenderPCShareAccess = FileShareAccess(),
        blenderVersion: @escaping @Sendable (String) -> String? = BlenderVersionProbe.version(blenderPath:),
        paths: AppPaths = .default,
        missingFramesGrace: Duration = .seconds(180),
        failedNameBackoff: Duration = .seconds(30),
        truncatedNameBackoff: Duration = .seconds(5)
    ) {
        self.packer = packer
        self.checker = checker
        self.pollInterval = pollInterval
        self.listTimeout = listTimeout
        self.reconnectDelay = reconnectDelay
        self.maxReconnectDelay = maxReconnectDelay
        self.share = share
        self.blenderVersion = blenderVersion
        self.pendingCancels = PendingCancelStore(paths: paths)
        self.missingFramesGrace = missingFramesGrace
        self.failedNameBackoff = failedNameBackoff
        self.truncatedNameBackoff = truncatedNameBackoff
        self.logger = RotatingLogger(logsDir: paths.logsDir)
    }

    // MARK: RenderExecutor

    /// One line in the app log for a key moment of following a job (never per pass or per frame).
    func event(_ text: String) {
        logger.log(text, category: "render-pc")
    }

    public func availability(kind: RenderJobKind, settings: AppSettings) async -> RenderAvailability {
        await availability(kind: kind, sparing: nil, settings: settings)
    }

    /// Asked right before `job` starts on the PC: the drain leaves `job`'s own saved stops and watches to
    /// its `execute` (a Resume after a lost answer adopts the job the PC accepted instead of cancelling it).
    public func availability(job: RenderJob, settings: AppSettings) async -> RenderAvailability {
        await availability(kind: job.kind, sparing: job.id.uuidString.lowercased(), settings: settings)
    }

    private func availability(kind: RenderJobKind, sparing: String?, settings: AppSettings) async -> RenderAvailability {
        let status = await checker.status(settings: settings.renderPC)
        if status.state != .unreachable, let client = checker.client(for: settings.renderPC) {
            // In the background: the answer never waits for saved stops.
            pendingCancels.startDrain(client: client, timeout: listTimeout, sparing: sparing)
        }
        return Self.availability(for: status, kind: kind)
    }

    static func availability(for status: RenderPCStatus, kind: RenderJobKind) -> RenderAvailability {
        switch status.state {
        case .ready:
            return .available
        case .busy where kind == .final:
            // A final waits in line at priority 80; a preview renders here rather than wait.
            return .available
        default:
            // The reason only: what to do about it is in Settings → Render On.
            return .unavailable(notice: "\(status.state.reason) Rendering on this Mac.")
        }
    }

    /// Sends the saved stops in the background (all of them: no job is about to start here).
    public func housekeeping(settings: AppSettings) async {
        guard let client = checker.client(for: settings.renderPC) else { return }
        pendingCancels.startDrain(client: client, timeout: listTimeout)
    }

    public func cancelRemoteJob(id: String, settings: AppSettings) async {
        await cancelRemote(id: id, owner: nil, settings: settings)
    }

    public func cancelRemoteJob(id: String, job: RenderJob, settings: AppSettings) async {
        await cancelRemote(id: id, owner: (job.id.uuidString.lowercased(), job.remoteAttempt), settings: settings)
    }

    /// Cancels and deletes the job, then cleans its frames folder (named by the job's own metadata, else by
    /// `owner`). When the PC can't be reached the stop is saved and sent later.
    private func cancelRemote(id: String, owner fallback: (job: String, attempt: Int)?, settings: AppSettings) async {
        let root = Self.rendersRoot(settings.renderPC)
        var owner = fallback
        func saveForLater() {
            guard let owner else {
                logger.log("Couldn't reach the render PC to cancel job \(id)", category: "render")
                return
            }
            pendingCancels.add(PendingCancel(jobId: id, shotreviewJob: owner.job, attempt: owner.attempt, rendersRoot: root))
            logger.log("Couldn't reach the render PC to cancel job \(id); it will be cancelled when the PC is back", category: "render")
        }
        guard let client = checker.client(for: settings.renderPC) else {
            saveForLater()
            return
        }
        let read = await RenderPCAsync.race(timeout: listTimeout) { try await client.job(id: id) }
        if Self.isUnreachable(read) {
            saveForLater()
            return
        }
        if case .value(let job) = read, let uuid = job.metadata?["shotreview_job"], let attempt = Self.attempt(of: job) {
            owner = (uuid, attempt)
        }
        var gone = false
        if case .failure(FlamencoError.notFound) = read { gone = true }
        let result = await Self.retire(
            jobs: gone ? [] : [(id, true)],
            cleanup: owner.map {
                RetireCleanup(folder: "\($0.job)-\($0.attempt)", rendersRoot: root,
                              metadata: Self.cleanupMetadata(shotreviewJob: $0.job, attempt: $0.attempt))
            },
            client: client, timeout: listTimeout,
            problem: { logger.log($0, category: "render") }
        )
        if result == .unreachable { saveForLater() }
    }

    public func execute(
        request: RenderExecutionRequest,
        onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
        onOutputLine: @escaping @Sendable (String) -> Void
    ) async throws {
        let control = RemoteRunControl()
        // An app quit cancels this task together with `detach()`: both mean "let go, touch nothing".
        try await withTaskCancellationHandler {
            try await run(request: request, control: control, onStarted: onStarted, onOutputLine: onOutputLine)
        } onCancel: {
            control.detach()
        }
    }

    private func run(
        request: RenderExecutionRequest,
        control: RemoteRunControl,
        onStarted: @escaping @Sendable (any RenderRunningProcess) -> Void,
        onOutputLine: @escaping @Sendable (String) -> Void
    ) async throws {
        let localDir = URL(fileURLWithPath: request.config.outputDir, isDirectory: true)
        // A job already on the PC never fails for a local reason: re-attaching waits for its frames
        // folder (and the PC) inside the follow loop instead.
        if request.job.remoteJobId == nil {
            try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        }
        let log = JobLogFile(url: request.logURL)
        let present = Self.localFrames(in: localDir)

        var frames: [Int] = []
        if request.job.remoteJobId == nil {
            let shotFrames = Self.shotFrames(request.config)
            frames = request.job.kind == .final ? shotFrames.filter { !present.contains($0) } : shotFrames
            // A preview whose PC job already finished (the app quit during the encode) has every frame of
            // its own revision here: nothing to send again.
            if request.job.remoteAttempt > 0, shotFrames.allSatisfy(present.contains) { frames = [] }
            guard !frames.isEmpty else {
                log.append("[shotreview] Every frame is already on this Mac.")
                return
            }
        }
        onStarted(control)
        let client: any FlamencoAPI
        if let built = checker.client(for: request.settings.renderPC) {
            client = built
        } else if let existing = request.job.remoteJobId {
            client = try await clientWhenReachable(request: request, remoteId: existing, control: control, log: log)
        } else {
            throw FlamencoError.unreachable(RenderPCState.unreachable.reason)
        }
        // Stops saved earlier go out first (bounded; they never hold up the render). This Shot Review
        // job's own entries are left to `startFresh` (it may want an accepted job back), so it is claimed
        // first and any drain already running is waited out.
        let uuid = Self.jobUUID(request)
        pendingCancels.claim(uuid)
        defer { pendingCancels.release(uuid) }
        await pendingCancels.waitForDrain()
        await pendingCancels.drain(client: client, timeout: listTimeout)

        let remote: (id: String, attempt: Int)
        if let existing = request.job.remoteJobId {
            remote = (existing, request.job.remoteAttempt)
            log.append("[shotreview] Re-attaching to render PC job \(existing).")
        } else {
            remote = try await startFresh(request: request, frames: frames, client: client, control: control, log: log)
        }

        let follow = RemoteFollow(
            executor: self, client: client, control: control, request: request,
            remoteId: remote.id, attempt: remote.attempt, localDir: localDir,
            // Finals keep their earlier frames (the queue already counts them); previews take every frame.
            announced: request.job.kind == .final ? Set(present.map(Self.frameFileName)) : [],
            log: log, onOutputLine: onOutputLine
        )
        do {
            try await follow.run()
            // The PC is tidied: the queue forgets the Flamenco job before it encodes, so a quit during the
            // encode never re-attaches to a job that is gone.
            request.onRemoteJob?(nil, remote.attempt)
        } catch {
            // The job log keeps the whole story (a refusal's own text never goes into the job's error message).
            if !(error is CancellationError) { log.append("[shotreview] Ended with: \(String(describing: error))") }
            // Contract with the queue: a failure that isn't a stop leaves no live job on the PC (it is
            // ended, or its stop is saved), and the queue is told so with a nil id.
            if !(error is CancellationError) {
                if !follow.settled {
                    await follow.stopRemote()
                }
                request.onRemoteJob?(nil, remote.attempt)
            }
            throw error
        }
    }

    /// A re-attaching job whose address gives no client is treated like an unreachable PC: it shows
    /// "Reconnecting…" until it is stopped (a stop is saved for when the PC can be reached) or let go.
    private func clientWhenReachable(
        request: RenderExecutionRequest, remoteId: String, control: RemoteRunControl, log: JobLogFile
    ) async throws -> any FlamencoAPI {
        var backoff = reconnectDelay
        var announced = false
        while true {
            switch control.stop {
            case .detach:
                throw CancellationError()
            case .terminate:
                pendingCancels.add(PendingCancel(
                    jobId: remoteId, shotreviewJob: Self.jobUUID(request), attempt: request.job.remoteAttempt,
                    rendersRoot: Self.rendersRoot(request.settings.renderPC)
                ))
                log.append("[shotreview] Couldn't reach the render PC to cancel job \(remoteId); it will be cancelled when the PC is back.")
                throw CancellationError()
            case nil:
                break
            }
            if let client = checker.client(for: request.settings.renderPC) { return client }
            if !announced {
                announced = true
                request.onStage?(RenderStage.reconnecting)
            }
            await control.nap(backoff)
            backoff = min(backoff * 2, maxReconnectDelay)
        }
    }

    // MARK: Pack, adopt or submit

    /// Packs the scene, then either adopts a live Flamenco job this Shot Review job already has (a submit
    /// whose answer was lost, or an id lost at quit) or submits a new attempt. Returns the job to follow.
    private func startFresh(
        request: RenderExecutionRequest,
        frames: [Int],
        client: any FlamencoAPI,
        control: RemoteRunControl,
        log: JobLogFile
    ) async throws -> (id: String, attempt: Int) {
        guard let address = RenderPCSettings.normalizedAddress(request.settings.renderPC.address) else {
            throw FlamencoError.unreachable(RenderPCState.unreachable.reason)
        }
        var notices: [String] = []
        func notice(_ text: String) {
            notices.append(text)
            request.onNotice?(notices.joined(separator: " "))
        }
        if request.film.renderWithUserAddons {
            notice("This film uses your Blender add-ons. The render PC needs the same add-ons installed.")
        }

        var config = request.config
        config.expectBlender = blenderVersion(request.blenderPath)
        if config.expectBlender == nil {
            log.append("[shotreview] Couldn't read this Mac's Blender version; the render PC won't be checked against it.")
        }
        let configURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("shotreview-pc-config-\(request.job.id.uuidString).json")
        try AtomicStore.encodeAndWriteAtomic(config, to: configURL)
        defer { try? FileManager.default.removeItem(at: configURL) }

        let pack = PackRequest(
            blendPath: request.blendPath,
            projectFolder: request.film.folder,
            managerURL: address,
            checkoutName: "shotreview/\(Self.jobUUID(request))",
            extras: [
                (local: request.scriptURL, inCheckout: "_shotreview/render_shot.py"),
                (local: configURL, inCheckout: "_shotreview/config.json"),
            ],
            blenderPath: request.blenderPath,
            logURL: request.logURL
        )
        let lastPercent = OSAllocatedUnfairLock(initialState: -1)
        let onStage = request.onStage
        if control.stop != nil { throw CancellationError() }
        onStage?(RenderStage.sendingScene(percent: 0))
        let packed = try await packer.pack(
            pack,
            onStarted: { control.packStarted($0) },
            onProgress: { done, total in
                let percent = total > 0 ? Int(min(100, max(0, done * 100 / total))) : 0
                let changed = lastPercent.withLock { last in
                    defer { last = percent }
                    return last != percent
                }
                if changed { onStage?(RenderStage.sendingScene(percent: percent)) }
            }
        )
        control.packEnded()
        if control.stop != nil { throw CancellationError() }

        if !packed.missingFiles.isEmpty {
            let names = packed.missingFiles.prefix(2).map { URL(fileURLWithPath: $0).lastPathComponent }
            let count = packed.missingFiles.count
            let listed = names.joined(separator: ", ") + (count > 2 ? ", and \(count - 2) more (the log lists them all)" : "")
            notice(count == 1
                ? "1 file the scene uses wasn't found on this Mac: \(listed). It will be missing in the render."
                : "\(count) files the scene uses weren't found on this Mac: \(listed). They will be missing in the render.")
        }

        // What does the PC already have for this Shot Review job? Only jobs this Mac sent are touched: anyone
        // on the PC's network can read and copy a job's labels.
        guard let labelled = await ourRenderJobs(request: request, client: client) else {
            throw RenderQueueError.uploadInterrupted
        }
        let uuid = Self.jobUUID(request)
        let recorded = recordedJobs(request: request)
        let earlier = labelled.filter { Self.wasSentByThisMac($0, request: request, recorded: recorded) }
        for job in labelled where !earlier.contains(where: { $0.id == job.id }) {
            log.append("[shotreview] Left render PC job \(job.id) alone: it carries this render's labels, but this Mac didn't send it.")
            event("Left job \(job.id) alone: labelled as \(uuid) but not sent by this Mac.")
        }
        // Live attempts of this revision: follow the newest, stop the others. Finished ones, and live
        // ones rendering another revision (an older scene): remove them.
        let live = earlier
            .filter { Self.liveStatuses.contains($0.status) && Self.isSameRevision($0, request) }
            .sorted { (Self.attempt(of: $0) ?? -1) > (Self.attempt(of: $1) ?? -1) }
        var settled = Set<Int>()
        for job in earlier where job.id != live.first?.id {
            let jobAttempt = Self.attempt(of: job)
            let reached = await removeEarlier(job, attempt: jobAttempt, request: request, client: client, log: log)
            guard let jobAttempt else { continue }
            if reached {
                settled.insert(jobAttempt)
            } else if Self.liveStatuses.contains(job.status) {
                // Still rendering and out of reach: a later drain stops it.
                pendingCancels.add(PendingCancel(
                    jobId: job.id, shotreviewJob: uuid, attempt: jobAttempt,
                    rendersRoot: Self.rendersRoot(request.settings.renderPC)
                ))
            }
        }
        if let newest = live.first {
            if let adoptedAttempt = Self.attempt(of: newest) { settled.insert(adoptedAttempt) }
            pendingCancels.removeSettled(shotreviewJob: uuid, attempts: settled)
            return adopt(newest, request: request, log: log)
        }
        pendingCancels.removeSettled(shotreviewJob: uuid, attempts: settled)
        // Every labelled attempt counts here, so a new attempt never shares a frames folder with one.
        var highest = request.job.remoteAttempt
        for job in labelled { highest = max(highest, min(Self.attempt(of: job) ?? 0, Self.maxAttempt)) }

        let attempt = highest + 1
        // Saved before submitting: a retry never reuses this attempt's folder, even if the answer is lost.
        request.onRemoteJob?(nil, attempt)

        let checkout = packed.checkoutPath
        let folder = Self.folderName(request: request, attempt: attempt)
        let submission = FlamencoSubmission(
            name: "Shot Review · \(request.film.name) · \(request.shot.name) · \(request.job.kind.rawValue) r\(request.job.revision)",
            type: Self.renderJobType,
            priority: Self.flamencoPriority,
            settings: [
                "blendfile": .string("{jobs}/\(checkout)/\(packed.blendInCheckout)"),
                "script": .string("{jobs}/\(checkout)/_shotreview/render_shot.py"),
                "config": .string("{jobs}/\(checkout)/_shotreview/config.json"),
                "output_dir": .string("\(Self.rendersRoot(request.settings.renderPC))/shotreview/\(folder)"),
                "frames": .string(Self.compactFrames(frames)),
                "factory_startup": .bool(!request.film.renderWithUserAddons),
                "script_version": .int(Self.jobScriptVersion),
            ],
            metadata: Self.metadata(request, attempt: attempt),
            shamanCheckoutId: checkout
        )
        let submitted = await RenderPCAsync.race(timeout: listTimeout) { try await client.submit(submission) }
        if case .value(let job) = submitted {
            log.append("[shotreview] Submitted render PC job \(job.id) for frames \(Self.compactFrames(frames)).")
            request.onRemoteJob?(job.id, attempt)
            return (job.id, attempt)
        }
        // An app quit: touch nothing. A relaunch adopts the job by its Shot Review id if it was accepted.
        if control.stop == .detach { throw CancellationError() }
        if case .failure(FlamencoError.server(let status, let message)) = submitted, (400..<500).contains(status) {
            // A clear refusal: nothing was created. Its reason lives only in the job log (never in the
            // job's error message).
            log.append("[shotreview] The render PC refused the job (\(status)): \(message)")
            throw FlamencoError.server(status: status, message: message)
        }
        // The answer was lost: the Manager may have accepted the job anyway (and may list it late).
        if let after = await ourRenderJobs(request: request, client: client),
           let live = after.first(where: {
               Self.attempt(of: $0) == attempt && Self.liveStatuses.contains($0.status) && Self.isSameRevision($0, request)
                   && Self.wasSentByThisMac($0, request: request, recorded: recorded)
           }) {
            return adopt(live, request: request, log: log)
        }
        // Watched until Resume adopts it or a later drain finds and cancels it (or a day passes).
        pendingCancels.add(PendingCancel(
            jobId: nil, shotreviewJob: Self.jobUUID(request), attempt: attempt,
            rendersRoot: Self.rendersRoot(request.settings.renderPC)
        ))
        log.append("[shotreview] Lost the render PC's answer while submitting; a job it may have accepted is watched and cancelled unless this render resumes.")
        throw RenderQueueError.uploadInterrupted
    }

    /// Cancels (when live), deletes and cleans an earlier attempt; false when the PC couldn't be reached.
    private func removeEarlier(
        _ job: FlamencoJob, attempt: Int?, request: RenderExecutionRequest, client: any FlamencoAPI, log: JobLogFile
    ) async -> Bool {
        let result = await Self.retire(
            jobs: [(job.id, Self.liveStatuses.contains(job.status))],
            cleanup: attempt.map {
                RetireCleanup(folder: Self.folderName(request: request, attempt: $0),
                              rendersRoot: Self.rendersRoot(request.settings.renderPC),
                              metadata: Self.metadata(request, attempt: $0))
            },
            client: client, timeout: listTimeout
        )
        if result == .unreachable { return false }
        log.append("[shotreview] Removed earlier render PC job \(job.id) (\(job.status)).")
        return true
    }

    private func adopt(_ job: FlamencoJob, request: RenderExecutionRequest, log: JobLogFile) -> (id: String, attempt: Int) {
        let attempt = Self.attempt(of: job) ?? request.job.remoteAttempt
        log.append("[shotreview] Following render PC job \(job.id) (attempt \(attempt)) that was already submitted.")
        request.onRemoteJob?(job.id, attempt)
        return (job.id, attempt)
    }

    /// The Flamenco jobs this Mac recorded for this Shot Review job: its saved id, the ids of its saved stops,
    /// and the attempts of its lost-answer watches.
    private func recordedJobs(request: RenderExecutionRequest) -> (ids: Set<String>, watchedAttempts: Set<Int>) {
        let uuid = Self.jobUUID(request)
        let entries = pendingCancels.load().filter { $0.shotreviewJob == uuid }
        var ids = Set(entries.compactMap(\.jobId))
        if let saved = request.job.remoteJobId { ids.insert(saved) }
        return (ids, Set(entries.filter(\.isWatch).map(\.attempt)))
    }

    /// Whether this Mac sent `job`: its id (or its attempt's lost-answer watch) was recorded here, or its
    /// `blendfile` points into this job's own checkout (`{jobs}/shotreview/<uuid>`, maybe with Shaman's suffix).
    static func wasSentByThisMac(
        _ job: FlamencoJob, request: RenderExecutionRequest, recorded: (ids: Set<String>, watchedAttempts: Set<Int>)
    ) -> Bool {
        if recorded.ids.contains(job.id) { return true }
        if let attempt = attempt(of: job), recorded.watchedAttempts.contains(attempt) { return true }
        guard let blendfile = job.settings?["blendfile"] else { return false }
        let checkout = "{jobs}/shotreview/\(jobUUID(request))"
        guard blendfile.hasPrefix(checkout) else { return false }
        let next = blendfile.dropFirst(checkout.count).first
        return next == "/" || next == "-"
    }

    /// Attempt numbers above this are not believed (they come from the PC's job list).
    static let maxAttempt = 1_000_000

    /// This Shot Review job's render jobs on the PC; nil when the Manager can't be reached.
    private func ourRenderJobs(request: RenderExecutionRequest, client: any FlamencoAPI) async -> [FlamencoJob]? {
        guard case .value(let jobs) = await RenderPCAsync.race(timeout: listTimeout, { try await client.jobs() }) else {
            return nil
        }
        let uuid = Self.jobUUID(request)
        return jobs.filter {
            $0.type == Self.renderJobType && $0.metadata?["submitter"] == Self.submitter
                && $0.metadata?["shotreview_job"] == uuid
        }
    }

    // MARK: Helpers

    static func isUnreachable<T>(_ outcome: RenderPCAsync.Outcome<T>) -> Bool {
        switch outcome {
        case .timedOut, .failure(FlamencoError.unreachable): return true
        default: return false
        }
    }

    static func jobUUID(_ request: RenderExecutionRequest) -> String {
        request.job.id.uuidString.lowercased()
    }

    static func metadata(_ request: RenderExecutionRequest, attempt: Int) -> [String: String] {
        [
            "submitter": submitter,
            "film": request.film.name,
            "shot": request.shot.name,
            "kind": request.job.kind.rawValue,
            "revision": String(request.job.revision),
            "shotreview_job": jobUUID(request),
            "attempt": String(attempt),
        ]
    }

    static func isSameRevision(_ job: FlamencoJob, _ request: RenderExecutionRequest) -> Bool {
        job.metadata?["revision"] == String(request.job.revision)
    }

    static func attempt(of job: FlamencoJob) -> Int? {
        job.metadata?["attempt"].flatMap { Int($0) }
    }

    static func folderName(request: RenderExecutionRequest, attempt: Int) -> String {
        "\(jobUUID(request))-\(attempt)"
    }

    static func rendersRoot(_ settings: RenderPCSettings) -> String {
        RenderPCSettings.normalizedRendersRoot(settings.rendersRoot)
    }

    /// Nil when `rendersRoot` isn't a plain drive path (`RenderPCSettings.isValidRendersRoot`): such a
    /// cleanup is never sent.
    static func cleanupSubmission(folder: String, rendersRoot: String, metadata: [String: String]) -> FlamencoSubmission? {
        guard RenderPCSettings.isValidRendersRoot(rendersRoot) else { return nil }
        return FlamencoSubmission(
            name: "Shot Review · cleanup · \(folder)",
            type: cleanupJobType,
            priority: flamencoPriority,
            settings: ["renders_root": .string(rendersRoot), "folder": .string(folder)],
            metadata: metadata,
            shamanCheckoutId: nil
        )
    }

    /// The metadata of a cleanup job named only by its Shot Review job and attempt.
    static func cleanupMetadata(shotreviewJob: String, attempt: Int) -> [String: String] {
        ["submitter": submitter, "shotreview_job": shotreviewJob, "attempt": String(attempt)]
    }

    /// What `retire` got done on the PC.
    enum RetireResult: Equatable, Sendable {
        /// Every job was cancelled (when live) and deleted, and the folder cleanup was sent (or not asked for).
        case done
        /// A step got no answer (a timeout, or no connection): the caller keeps the stop and sends it later.
        case unreachable
        /// The jobs are settled, but the frames folder can't be cleaned: the renders root isn't a plain drive path.
        case unusableRoot
    }

    /// The frames folder `retire` asks the PC to delete.
    struct RetireCleanup: Sendable {
        let folder: String
        let rendersRoot: String
        let metadata: [String: String]
    }

    /// The one "nothing may be left on the shared PC" sequence: for each job, ask to cancel it when it is
    /// live, then delete it; then send the frames-folder cleanup (when `cleanup` is given). It stops at the
    /// first step that gets no answer. Any other outcome (a 404, a refusal) is an answer; it goes to `problem`
    /// for the log.
    static func retire(
        jobs: [(id: String, live: Bool)],
        cleanup: RetireCleanup?,
        client: any FlamencoAPI,
        timeout: Duration,
        problem: (String) -> Void = { _ in }
    ) async -> RetireResult {
        for job in jobs {
            let id = job.id
            if job.live {
                let cancel = await RenderPCAsync.race(timeout: timeout) {
                    try await client.setStatus(jobId: id, status: "cancel-requested", reason: stopReason)
                }
                if isUnreachable(cancel) { return .unreachable }
                if case .value = cancel {} else { problem("Couldn't cancel render PC job \(id): \(cancel)") }
            }
            let delete = await RenderPCAsync.race(timeout: timeout) { try await client.deleteJob(id: id) }
            if isUnreachable(delete) { return .unreachable }
            if case .value = delete {} else { problem("Couldn't delete render PC job \(id): \(delete)") }
        }
        guard let cleanup else { return .done }
        guard let submission = cleanupSubmission(
            folder: cleanup.folder, rendersRoot: cleanup.rendersRoot, metadata: cleanup.metadata
        ) else { return .unusableRoot }
        let submit = await RenderPCAsync.race(timeout: timeout) { try await client.submit(submission) }
        if isUnreachable(submit) { return .unreachable }
        if case .value = submit {} else { problem("Couldn't clean up \(cleanup.folder) on the render PC: \(submit)") }
        return .done
    }

    static func isFinishedCleanupOfOurs(_ job: FlamencoJob) -> Bool {
        job.type == cleanupJobType && job.status == "completed" && job.metadata?["submitter"] == submitter
    }

    static func shotFrames(_ config: RenderExecutionConfig) -> [Int] {
        Array(config.frameStart...max(config.frameStart, config.frameEnd))
    }

    /// `[1,2,3,5,6,9]` → `"1-3,5-6,9"`.
    static func compactFrames(_ frames: [Int]) -> String {
        let sorted = Array(Set(frames)).sorted()
        var parts: [String] = []
        var index = 0
        while index < sorted.count {
            var end = index
            while end + 1 < sorted.count, sorted[end + 1] == sorted[end] + 1 { end += 1 }
            parts.append(end == index ? "\(sorted[index])" : "\(sorted[index])-\(sorted[end])")
            index = end + 1
        }
        return parts.joined(separator: ",")
    }

    static func frameFileName(_ frame: Int) -> String {
        String(format: "%04d.png", frame)
    }

    /// The frame a file is named for, only when the name is exactly `frameFileName` of it
    /// (`+002.png`, `2.png` or `00002.png` are not frames).
    static func frameNumber(_ fileName: String) -> Int? {
        guard fileName.lowercased().hasSuffix(".png"), let frame = Int(fileName.dropLast(4)),
              frameFileName(frame) == fileName else { return nil }
        return frame
    }

    /// Frames that have a non-empty PNG in `directory`.
    static func localFrames(in directory: URL) -> Set<Int> {
        Set(RenderQueue.completedPNGURLs(in: directory).compactMap { frameNumber($0.lastPathComponent) })
    }
}

// MARK: - Blender version

/// The Mac's Blender version for `expectBlender`, probed once per Blender path while the app runs.
public enum BlenderVersionProbe {
    private static let cache = OSAllocatedUnfairLock<[String: String?]>(initialState: [:])

    public static func version(blenderPath: String) -> String? {
        if let cached = cache.withLock({ $0[blenderPath] }) { return cached }
        let full = ClaudeSetup(env: .live(blenderPath: blenderPath)).detectBlenderVersionInfo()?.full
        let version = full.flatMap { ClaudeSetup.extractMajorMinor(from: $0) != nil ? $0 : nil }
        cache.withLock { $0[blenderPath] = .some(version) }
        return version
    }
}
