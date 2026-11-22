import AppKit
import Foundation
import Observation
import ShotReviewCore
import UniformTypeIdentifiers

enum SidebarDestination: Hashable {
    case film(UUID)
    case library
    case renders
    case settings
}

@MainActor
@Observable
final class AppViewModel {
    let hub: HubService
    let playerController = PlayerController()
    let notificationManager = NotificationManager()

    var films: [Film] = []
    var notesByFilm: [UUID: [Note]] = [:]
    var channelsByFilm: [UUID: ChannelState] = [:]
    var claudeStateByFilm: [UUID: ClaudeConnectionState] = [:]
    var jobs: [RenderJob] = []
    var connectedBridges: [BridgeRegistration] = []
    var storageReports: [FilmStorageReport] = []
    var waitingOnFinalDescription: String?
    var selection: SidebarDestination? = .library
    var settings: AppSettings = AppSettings()
    var hubDiscovery: HubDiscovery?
    var isBusy: Bool = false
    var busyMessage: String?
    var errorMessage: String?
    var showingRenderFinalSheet: Bool = false
    var showingCheckFixesSheet: Bool = false
    var showingClaudeConnectSheet: Bool = false

    // Active drawing & note composer state
    var activeDrawingTool: DrawingShapeKind = .pin
    var activeDrawingColor: DrawingColor = .accent
    var draftShapes: [DrawingShape] = []
    var draftNoteText: String = ""
    var draftRangeEnd: Int? = nil
    var selectedNoteId: UUID? = nil
    var noteFieldFocusTrigger: Int = 0
    var copiedMessageFeedback: Bool = false

    private var eventTask: Task<Void, Never>?
    private var hasStarted = false
    private var didSeedNotificationBaselines = false
    private var knownCompletedJobIds: Set<UUID> = []
    private var knownFixedNoteIdsByFilm: [UUID: Set<UUID>] = [:]
    private var knownQuestionIdsByFilm: [UUID: Set<UUID>] = [:]
    private var pendingSettingsPatches = 0
    private var settingsUpdateTask: Task<Void, Never>?

    init(hub: HubService = HubService()) {
        self.hub = hub
    }

    var selectedFilm: Film? {
        guard case .film(let id) = selection else { return nil }
        return films.first { $0.id == id }
    }

    var activeAndQueuedJobCount: Int {
        jobs.filter { $0.status == .running || $0.status == .queued }.count
    }

    func activeJob(for filmId: UUID) -> RenderJob? {
        jobs.first { $0.filmId == filmId && $0.status == .running }
    }

    func notes(for filmId: UUID) -> [Note] {
        notesByFilm[filmId] ?? []
    }

    func channel(for filmId: UUID) -> ChannelState {
        channelsByFilm[filmId] ?? ChannelState()
    }

    func claudeState(for filmId: UUID) -> ClaudeConnectionState {
        claudeStateByFilm[filmId] ?? .disconnected
    }

    func openNoteCount(for filmId: UUID) -> Int {
        notes(for: filmId).filter {
            $0.status == .draft || $0.status == .sent || $0.status == .working || $0.status == .reopened || $0.status == .question
        }.count
    }

    func pendingSendCount(for filmId: UUID) -> Int {
        notes(for: filmId).filter { $0.status == .draft || $0.status == .reopened }.count
    }

    func fixedNotes(for filmId: UUID) -> [Note] {
        notes(for: filmId).filter { $0.status == .fixed }
    }

    func startIfNeeded() {
        guard !hasStarted else { return }
        hasStarted = true
        notificationManager.requestAuthorizationIfNeeded()

        eventTask = Task { [weak self] in
            guard let self else { return }
            let stream = await hub.events()
            for await event in stream {
                self.handleHubEvent(event)
            }
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                let discovery = try await hub.start()
                self.hubDiscovery = discovery
                let loadedFilms = await hub.getFilms()
                self.films = loadedFilms
                await self.refreshNotesAndChannels(for: loadedFilms, seedBaselinesOnly: true)
                self.settings = await hub.getSettings()
                let loadedJobs = await hub.getJobs()
                self.jobs = loadedJobs
                self.knownCompletedJobIds = Set(loadedJobs.filter { $0.status == .completed }.map(\.id))
                self.didSeedNotificationBaselines = true
                self.waitingOnFinalDescription = await hub.waitingOnFinalDescription()
                self.connectedBridges = await hub.status().bridges
                if case .library = self.selection, let first = loadedFilms.first {
                    self.selection = .film(first.id)
                    self.playerController.sync(film: first)
                }
            } catch {
                self.errorMessage = "Could not start local Hub: \(error.localizedDescription)"
            }
        }
    }

    private func refreshNotesAndChannels(for films: [Film], seedBaselinesOnly: Bool = false) async {
        for film in films {
            let loadedNotes = await hub.getNotes(filmId: film.id)
            let loadedChannel = await hub.getChannel(filmId: film.id)
            notesByFilm[film.id] = loadedNotes
            channelsByFilm[film.id] = loadedChannel
            claudeStateByFilm[film.id] = await hub.claudeConnectionState(for: film.id)
            if seedBaselinesOnly || knownFixedNoteIdsByFilm[film.id] == nil {
                knownFixedNoteIdsByFilm[film.id] = Set(loadedNotes.filter { $0.status == .fixed }.map(\.id))
            }
            if seedBaselinesOnly || knownQuestionIdsByFilm[film.id] == nil {
                knownQuestionIdsByFilm[film.id] = Set(loadedChannel.questions.map(\.id))
            }
        }
    }

    func shutdown() {
        playerController.pause()
        eventTask?.cancel()
        eventTask = nil
        let hubRef = hub
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            await hubRef.stop()
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 2.0)
    }

    private func handleHubEvent(_ event: HubEvent) {
        switch event {
        case .started(let discovery):
            self.hubDiscovery = discovery
        case .filmsChanged(let updated):
            self.films = updated
            Task { [weak self] in
                await self?.refreshNotesAndChannels(for: updated)
            }
            if case .film(let id) = self.selection {
                if let current = updated.first(where: { $0.id == id }) {
                    self.playerController.sync(film: current)
                } else {
                    self.selection = updated.first.map { .film($0.id) } ?? .library
                }
            }
        case .filmUpdated(let updatedFilm):
            if let idx = self.films.firstIndex(where: { $0.id == updatedFilm.id }) {
                self.films[idx] = updatedFilm
            } else {
                self.films.insert(updatedFilm, at: 0)
            }
            if case .film(let id) = self.selection, id == updatedFilm.id {
                self.playerController.sync(film: updatedFilm)
            }
        case .filmFocused(let film):
            if !self.films.contains(where: { $0.id == film.id }) {
                self.films.insert(film, at: 0)
            }
            self.selection = .film(film.id)
            self.playerController.sync(film: film)
            Task { [weak self] in
                await self?.refreshNotesAndChannels(for: [film])
            }
            NSApplication.shared.activate(ignoringOtherApps: true)
        case .settingsChanged(let updated):
            if pendingSettingsPatches == 0 {
                self.settings = updated
            }
        case .jobsChanged(let updatedJobs, let waiting):
            self.jobs = updatedJobs
            self.waitingOnFinalDescription = waiting
            if didSeedNotificationBaselines {
                for job in updatedJobs where job.status == .completed {
                    if knownCompletedJobIds.insert(job.id).inserted {
                        let filmName = films.first(where: { $0.id == job.filmId })?.name ?? "Film"
                        switch job.kind {
                        case .preview:
                            notificationManager.notifyPreviewReady(filmName: filmName, shotName: job.shotName)
                        case .final:
                            notificationManager.notifyFinalRenderDone(filmName: filmName, shotName: job.shotName)
                        }
                    }
                }
            }
        case .notesChanged(let filmId):
            Task { [weak self] in
                guard let self else { return }
                let updatedNotes = await self.hub.getNotes(filmId: filmId)
                self.notesByFilm[filmId] = updatedNotes

                let currentFixedIds = Set(updatedNotes.filter { $0.status == .fixed }.map(\.id))
                if self.didSeedNotificationBaselines,
                   let priorFixed = self.knownFixedNoteIdsByFilm[filmId] {
                    let newlyFixed = currentFixedIds.subtracting(priorFixed)
                    if !newlyFixed.isEmpty {
                        let filmName = self.films.first(where: { $0.id == filmId })?.name ?? "Film"
                        self.notificationManager.notifyNotesFixed(
                            filmId: filmId,
                            filmName: filmName,
                            count: newlyFixed.count
                        )
                    }
                }
                self.knownFixedNoteIdsByFilm[filmId] = currentFixedIds
            }
        case .channelChanged(let filmId):
            Task { [weak self] in
                guard let self else { return }
                let updatedChannel = await self.hub.getChannel(filmId: filmId)
                self.channelsByFilm[filmId] = updatedChannel
                self.claudeStateByFilm[filmId] = await self.hub.claudeConnectionState(for: filmId)

                let allQuestionIds = Set(updatedChannel.questions.map(\.id))
                if self.didSeedNotificationBaselines,
                   let priorQuestions = self.knownQuestionIdsByFilm[filmId] {
                    let newQuestions = updatedChannel.questions.filter {
                        $0.answeredAt == nil && !priorQuestions.contains($0.id)
                    }
                    let filmName = self.films.first(where: { $0.id == filmId })?.name ?? "Film"
                    for q in newQuestions {
                        self.notificationManager.notifyQuestionAsked(filmName: filmName, questionText: q.question)
                    }
                }
                self.knownQuestionIdsByFilm[filmId] = allQuestionIds
            }
        case .claudeStateChanged(let filmId, _):
            Task { [weak self] in
                guard let self else { return }
                if let filmId {
                    self.claudeStateByFilm[filmId] = await self.hub.claudeConnectionState(for: filmId)
                } else {
                    for film in self.films {
                        self.claudeStateByFilm[film.id] = await self.hub.claudeConnectionState(for: film.id)
                    }
                }
            }
        }
    }

    // MARK: - Notes, Drawing & Send Actions

    func focusNewNoteField() {
        guard selectedFilm != nil else { return }
        playerController.pause()
        noteFieldFocusTrigger += 1
    }

    func selectDrawingTool(_ tool: DrawingShapeKind) {
        activeDrawingTool = tool
    }

    func undoLastDraftShape() {
        if !draftShapes.isEmpty {
            draftShapes.removeLast()
        }
    }

    func clearDraftDrawing() {
        draftShapes.removeAll()
        draftRangeEnd = nil
    }

    func selectAndJumpToNote(_ note: Note) {
        selectedNoteId = note.id
        playerController.pause()
        playerController.seek(toFilmFrame: note.filmFrame)
    }

    func addDraftNote() {
        guard let film = selectedFilm,
              let loc = playerController.currentLocation
        else {
            return
        }
        let text = draftNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
        let shapes = draftShapes
        guard !text.isEmpty || !shapes.isEmpty else { return }

        let rangeEnd = draftRangeEnd
        let shot = film.shots.first { $0.id == loc.shotId }
        let madeOnRev = shot?.previewRev ?? film.revision

        draftNoteText = ""
        draftShapes = []
        draftRangeEnd = nil

        Task {
            do {
                let created = try await hub.createNote(
                    filmId: film.id,
                    shotId: loc.shotId,
                    blendFrame: loc.blendFrame,
                    filmFrame: loc.filmFrame,
                    rangeEnd: rangeEnd,
                    text: text,
                    drawing: shapes,
                    madeOnRev: madeOnRev
                )
                self.selectedNoteId = created.id
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func deleteNote(filmId: UUID, noteId: UUID) {
        if selectedNoteId == noteId {
            selectedNoteId = nil
        }
        Task {
            do {
                try await hub.deleteNote(filmId: filmId, noteId: noteId)
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func approveNote(filmId: UUID, noteId: UUID) {
        Task {
            do {
                _ = try await hub.updateNote(
                    filmId: filmId,
                    noteId: noteId,
                    request: UpdateNoteRequest(status: .approved)
                )
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func reopenNote(filmId: UUID, noteId: UUID, reply: String) {
        Task {
            do {
                _ = try await hub.updateNote(
                    filmId: filmId,
                    noteId: noteId,
                    request: UpdateNoteRequest(
                        status: .reopened,
                        reply: reply.isEmpty ? nil : reply
                    )
                )
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func sendNotes(for filmId: UUID) {
        guard pendingSendCount(for: filmId) > 0 else { return }
        Task {
            do {
                _ = try await hub.sendNotes(filmId: filmId)
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func answerQuestion(filmId: UUID, questionId: UUID, selectedOptionIds: [String]) {
        Task {
            do {
                _ = try await hub.answerQuestion(
                    filmId: filmId,
                    questionId: questionId,
                    selectedOptionIds: selectedOptionIds
                )
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func copyNotesAsMessage(for film: Film) {
        let filmNotes = notes(for: film.id)
        let pending = filmNotes.filter { $0.status == .draft || $0.status == .reopened || $0.status == .sent }
        let targetNotes = pending.isEmpty ? filmNotes : pending
        let message = NoteMessageFormatter.formatCopyAsMessage(film: film, notes: targetNotes)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(message, forType: .string)
        copiedMessageFeedback = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            self.copiedMessageFeedback = false
        }
    }

    // MARK: - Film Operations

    func openFilmPanel() {
        let panel = NSOpenPanel()
        panel.title = "Open Film"
        panel.prompt = "Open"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if let blendType = UTType(filenameExtension: "blend") {
            panel.allowedContentTypes = [blendType]
        }
        if panel.runModal() == .OK, let url = panel.url {
            openFilm(at: url)
        }
    }

    func addExtraBlendPanel(for film: Film) {
        let panel = NSOpenPanel()
        panel.title = "Add Extra .blend to \(film.name)"
        panel.prompt = "Add Shots"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: film.folder, isDirectory: true)
        if let blendType = UTType(filenameExtension: "blend") {
            panel.allowedContentTypes = [blendType]
        }
        if panel.runModal() == .OK, let url = panel.url {
            addExtraBlend(url: url, to: film.id)
        }
    }

    func openFilm(at url: URL) {
        guard url.isFileURL, url.pathExtension.lowercased() == "blend" else {
            errorMessage = "Please choose a .blend file."
            return
        }
        runAsync(message: "Detecting shots in \(url.lastPathComponent)…") { [hub] in
            let film = try await hub.openFilm(at: url.path, focusUI: true)
            let needsInitialPreviews = film.enabledShots.contains { $0.previewRev == nil }
            if needsInitialPreviews {
                _ = try? await hub.queuePreviews(filmId: film.id)
            }
            await MainActor.run {
                self.selection = .film(film.id)
                self.playerController.sync(film: film)
            }
        }
    }

    func addExtraBlend(url: URL, to filmId: UUID) {
        guard url.isFileURL, url.pathExtension.lowercased() == "blend" else { return }
        runAsync(message: "Detecting shots in \(url.lastPathComponent)…") { [hub] in
            let updated = try await hub.addExtraBlend(filmId: filmId, rawPath: url.path)
            if updated.enabledShots.contains(where: { $0.previewRev == nil }) {
                _ = try? await hub.queuePreviews(filmId: filmId)
            }
        }
    }

    func redetectShots(for filmId: UUID) {
        runAsync(message: "Re-detecting shots…") { [hub] in
            _ = try await hub.redetectShots(filmId: filmId)
        }
    }

    // MARK: - Shot Mutations

    func toggleShotEnabled(filmId: UUID, shot: Shot) {
        Task {
            do {
                _ = try await hub.patchShot(
                    filmId: filmId,
                    shotId: shot.id,
                    patch: PatchShotRequest(enabled: !shot.enabled)
                )
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func markShotChanged(filmId: UUID, shot: Shot) {
        Task {
            do {
                _ = try await hub.patchShot(
                    filmId: filmId,
                    shotId: shot.id,
                    patch: PatchShotRequest(
                        dirtyPreview: true,
                        dirtyFinal: true,
                        dirtyReason: "Marked changed manually"
                    )
                )
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func renameShot(filmId: UUID, shot: Shot, newName: String) {
        Task {
            do {
                _ = try await hub.patchShot(
                    filmId: filmId,
                    shotId: shot.id,
                    patch: PatchShotRequest(name: newName)
                )
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func splitShot(filmId: UUID, shot: Shot, atFrame frame: Int) {
        Task {
            do {
                _ = try await hub.patchShot(
                    filmId: filmId,
                    shotId: shot.id,
                    patch: PatchShotRequest(splitAtFrame: frame)
                )
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Render Queue Actions

    func queuePreviews(for filmId: UUID, shotIds: [UUID]? = nil) {
        let identifiers = shotIds?.map(\.uuidString)
        Task {
            do {
                _ = try await hub.queuePreviews(filmId: filmId, shotIdentifiers: identifiers)
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func queuePreviewForCurrentShot() {
        guard let film = selectedFilm else { return }
        if let currentShotId = playerController.currentShotId {
            queuePreviews(for: film.id, shotIds: [currentShotId])
        } else {
            queuePreviews(for: film.id)
        }
    }

    func renderPreviewForShot(filmId: UUID, shotId: UUID) {
        queuePreviews(for: filmId, shotIds: [shotId])
    }

    func rerenderAllShots(for filmId: UUID) {
        Task {
            do {
                _ = try await hub.markAllShotsDirtyAndPreview(filmId: filmId)
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func dismissSharedDatablocks(for filmId: UUID) {
        Task {
            do {
                _ = try await hub.dismissSharedDatablocks(filmId: filmId)
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func queueFinals(for filmId: UUID, shotIds: [UUID]? = nil, all: Bool = false) {
        let identifiers = shotIds?.map(\.uuidString)
        Task {
            do {
                _ = try await hub.queueFinals(filmId: filmId, shotIdentifiers: identifiers, all: all)
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func confirmFinalRender(
        for filmId: UUID,
        all: Bool,
        customRendersFolder: String?,
        renderWithUserAddons: Bool
    ) {
        Task {
            do {
                _ = try await hub.updateFilmSettings(
                    filmId: filmId,
                    rendersFolder: customRendersFolder,
                    clearRendersFolder: customRendersFolder == nil,
                    renderWithUserAddons: renderWithUserAddons
                )
                _ = try await hub.queueFinals(filmId: filmId, all: all)
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func assembleFinalFilm(for filmId: UUID) {
        runAsync(message: "Assembling final ProRes film…") { [hub] in
            _ = try await hub.assembleFinalFilm(filmId: filmId)
        }
    }

    func pauseRunningFinal() {
        Task {
            do {
                _ = try await hub.pauseRunningFinal()
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func pauseJob(id: UUID) {
        Task {
            do {
                _ = try await hub.pauseJob(id: id)
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func resumeJob(id: UUID) {
        Task {
            do {
                _ = try await hub.resumeJob(id: id)
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func cancelJob(id: UUID) {
        Task {
            do {
                _ = try await hub.cancelJob(id: id)
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Finder Reveal Helpers

    func revealShotFrames(film: Film, shot: Shot) {
        let fm = FileManager.default
        if let finalRev = shot.finalRev {
            let dir = AppPaths.shotFramesDir(
                forMainBlendPath: film.mainBlendPath,
                shotId: shot.id,
                kind: .final,
                revision: finalRev
            )
            if fm.fileExists(atPath: dir.path) {
                NSWorkspace.shared.activateFileViewerSelecting([dir])
                return
            }
        }
        if let previewRev = shot.previewRev {
            let dir = AppPaths.shotFramesDir(
                forMainBlendPath: film.mainBlendPath,
                shotId: shot.id,
                kind: .preview,
                revision: previewRev
            )
            if fm.fileExists(atPath: dir.path) {
                NSWorkspace.shared.activateFileViewerSelecting([dir])
                return
            }
        }
        let filmDir = AppPaths.filmDataDir(forMainBlendPath: film.mainBlendPath)
        if fm.fileExists(atPath: filmDir.path) {
            NSWorkspace.shared.activateFileViewerSelecting([filmDir])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: film.mainBlendPath)])
        }
    }

    func revealJobOutput(_ job: RenderJob) {
        let fm = FileManager.default
        if let exportPath = job.finalExportPath, !exportPath.isEmpty, fm.fileExists(atPath: exportPath) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: exportPath)])
            return
        }
        if let movPath = job.outputMovPath, fm.fileExists(atPath: movPath) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: movPath)])
            return
        }
        if let film = films.first(where: { $0.id == job.filmId }) {
            let dir = AppPaths.shotFramesDir(
                forMainBlendPath: film.mainBlendPath,
                shotId: job.shotId,
                kind: job.kind,
                revision: job.revision
            )
            if fm.fileExists(atPath: dir.path) {
                NSWorkspace.shared.activateFileViewerSelecting([dir])
                return
            }
        }
        if let logPath = job.logPath, fm.fileExists(atPath: logPath) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: logPath)])
        }
    }

    func revealPathInFinder(_ path: String) {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: path)
        if fm.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return
        }
        let parent = url.deletingLastPathComponent()
        if fm.fileExists(atPath: parent.path) {
            NSWorkspace.shared.activateFileViewerSelecting([parent])
        }
    }

    func revealRendersFolder(for film: Film) {
        let fm = FileManager.default
        let dir = AppPaths.rendersDir(for: film)
        if fm.fileExists(atPath: dir.path) {
            NSWorkspace.shared.activateFileViewerSelecting([dir])
        } else {
            let folderURL = URL(fileURLWithPath: film.folder, isDirectory: true)
            NSWorkspace.shared.activateFileViewerSelecting([folderURL])
        }
    }

    func revealLogsFolder() {
        let dir = hub.paths.logsDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }

    // MARK: - Film Relink, Settings, Storage & Diagnostics

    func relinkFilmPanel(for film: Film) {
        let panel = NSOpenPanel()
        panel.title = "Relink \(film.name)"
        panel.message = "Select the moved or renamed .blend file for \(film.name)."
        panel.prompt = "Relink"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if FileManager.default.fileExists(atPath: film.folder) {
            panel.directoryURL = URL(fileURLWithPath: film.folder, isDirectory: true)
        }
        if let blendType = UTType(filenameExtension: "blend") {
            panel.allowedContentTypes = [blendType]
        }
        if panel.runModal() == .OK, let url = panel.url {
            relinkFilm(filmId: film.id, to: url)
        }
    }

    func relinkFilm(filmId: UUID, to url: URL) {
        guard url.isFileURL, url.pathExtension.lowercased() == "blend" else {
            errorMessage = "Please choose a .blend file."
            return
        }
        Task {
            do {
                let updated = try await hub.relinkFilm(filmId: filmId, newBlendPath: url.path)
                self.playerController.sync(film: updated)
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    /// Applies a settings change right away (so quick stepper/picker clicks build on each other),
    /// then sends the patches to the hub one at a time, in order. Hub responses and broadcasts only
    /// replace the local settings once no newer local change is still on its way.
    func updateSettings(_ patch: PatchSettingsRequest) {
        settings = Self.applying(patch, to: settings)
        pendingSettingsPatches += 1

        let previous = settingsUpdateTask
        settingsUpdateTask = Task {
            await previous?.value
            defer { self.pendingSettingsPatches -= 1 }
            do {
                let updated = try await hub.updateSettings(patch)
                if self.pendingSettingsPatches == 1 {
                    self.settings = updated
                }
            } catch {
                self.errorMessage = error.localizedDescription
                if self.pendingSettingsPatches == 1 {
                    self.settings = await hub.getSettings()
                }
            }
        }
    }

    private static func applying(_ patch: PatchSettingsRequest, to current: AppSettings) -> AppSettings {
        var updated = current
        if let blenderPath = patch.blenderPath, !blenderPath.isEmpty {
            updated.blenderPath = blenderPath
        }
        if let preview = patch.defaultPreviewSettings {
            updated.defaultPreviewSettings = preview
        }
        if let previewPriority = patch.previewPriority {
            updated.previewPriority = previewPriority
        }
        if let finalPriority = patch.finalPriority {
            updated.finalPriority = finalPriority
        }
        return updated
    }

    func refreshBridges() {
        Task {
            let status = await hub.status()
            self.connectedBridges = status.bridges
        }
    }

    func refreshStorageReports() {
        let currentFilms = films
        let currentNotes = notesByFilm
        let currentJobs = jobs
        Task {
            let reports = await Task.detached(priority: .utility) {
                let manager = CleanupManager()
                return currentFilms.map { film in
                    manager.analyze(film: film, notes: currentNotes[film.id] ?? [], jobs: currentJobs)
                }
            }.value
            self.storageReports = reports
        }
    }

    /// Moves the chosen items to the Trash, but only those that are still reclaimable right now:
    /// the confirmation sheet may have been open while a render started or a note was added.
    func cleanupFilmItems(_ items: [CleanupItem]) async -> CleanupResult {
        let currentFilms = films
        let currentNotes = notesByFilm
        let currentJobs = await hub.getJobs()
        let result = await Task.detached(priority: .userInitiated) {
            let manager = CleanupManager()
            let stillReclaimable = Set(
                currentFilms.flatMap { film in
                    manager.analyze(film: film, notes: currentNotes[film.id] ?? [], jobs: currentJobs)
                        .reclaimableItems
                        .map { $0.url.standardizedFileURL.path }
                }
            )
            let safeItems = items.filter { stillReclaimable.contains($0.url.standardizedFileURL.path) }
            return manager.executeCleanup(items: safeItems)
        }.value
        refreshStorageReports()
        return result
    }

    // MARK: - Drag/Drop & URL Handling

    @discardableResult
    func handleDroppedFileURLs(_ urls: [URL], ontoFilmId targetFilmId: UUID? = nil) -> Bool {
        guard let blendURL = urls.first(where: { $0.pathExtension.lowercased() == "blend" }) else {
            return false
        }
        if let targetFilmId {
            addExtraBlend(url: blendURL, to: targetFilmId)
        } else {
            openFilm(at: blendURL)
        }
        return true
    }

    func handleIncomingURL(_ url: URL) {
        if url.scheme?.lowercased() == ShotReviewInfo.urlScheme {
            guard url.host?.lowercased() == "open" || url.path == "/open",
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let path = components.queryItems?.first(where: { $0.name == "path" })?.value,
                  !path.isEmpty
            else {
                return
            }
            openFilm(at: URL(fileURLWithPath: path))
            return
        }

        if url.isFileURL && url.pathExtension.lowercased() == "blend" {
            openFilm(at: url)
        }
    }

    private func runAsync(message: String, operation: @escaping @Sendable () async throws -> Void) {
        isBusy = true
        busyMessage = message
        errorMessage = nil

        Task {
            defer {
                self.isBusy = false
                self.busyMessage = nil
            }
            do {
                try await operation()
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }
}
