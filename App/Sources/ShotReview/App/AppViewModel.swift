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

    var films: [Film] = []
    var notesByFilm: [UUID: [Note]] = [:]
    var channelsByFilm: [UUID: ChannelState] = [:]
    var claudeStateByFilm: [UUID: ClaudeConnectionState] = [:]
    var jobs: [RenderJob] = []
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
                await self.refreshNotesAndChannels(for: loadedFilms)
                self.settings = await hub.getSettings()
                self.jobs = await hub.getJobs()
                self.waitingOnFinalDescription = await hub.waitingOnFinalDescription()
                if case .library = self.selection, let first = loadedFilms.first {
                    self.selection = .film(first.id)
                    self.playerController.sync(film: first)
                }
            } catch {
                self.errorMessage = "Could not start local Hub: \(error.localizedDescription)"
            }
        }
    }

    private func refreshNotesAndChannels(for films: [Film]) async {
        for film in films {
            notesByFilm[film.id] = await hub.getNotes(filmId: film.id)
            channelsByFilm[film.id] = await hub.getChannel(filmId: film.id)
            claudeStateByFilm[film.id] = await hub.claudeConnectionState(for: film.id)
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
            self.settings = updated
        case .jobsChanged(let updatedJobs, let waiting):
            self.jobs = updatedJobs
            self.waitingOnFinalDescription = waiting
        case .notesChanged(let filmId):
            Task { [weak self] in
                guard let self else { return }
                self.notesByFilm[filmId] = await self.hub.getNotes(filmId: filmId)
            }
        case .channelChanged(let filmId):
            Task { [weak self] in
                guard let self else { return }
                self.channelsByFilm[filmId] = await self.hub.getChannel(filmId: filmId)
                self.claudeStateByFilm[filmId] = await self.hub.claudeConnectionState(for: filmId)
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
