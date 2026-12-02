import AppKit
import Foundation
import Observation
import ShotReviewCore
import SwiftUI
import UniformTypeIdentifiers

enum SidebarDestination: Hashable {
    case film(UUID)
    case library
    case renders
}

@MainActor
@Observable
final class AppViewModel {
    let hub: HubService
    let playerController = PlayerController()
    /// Voice notes while playing: the mic button's state and the listening session.
    let voiceNotes: VoiceNoteController
    let notificationManager = NotificationManager()

    var films: [Film] = []
    var notesByFilm: [UUID: [Note]] = [:]
    /// Notes from older versions of a video that still matter on its newest version ("from v1"), by the
    /// newer video's id. They live in their own version's notes; here they are only shown.
    var carriedByFilm: [UUID: [CarriedNote]] = [:]
    /// Videos being reloaded because their file came back (so the 3-second check doesn't start another).
    @ObservationIgnored private var reloadingVideoIds: Set<UUID> = []
    /// Observers that bring back missing videos when a drive mounts or the app comes forward.
    @ObservationIgnored private var missingVideoObservers: [NSObjectProtocol] = []
    var channelsByFilm: [UUID: ChannelState] = [:]
    var claudeStateByFilm: [UUID: ClaudeConnectionState] = [:]
    var jobs: [RenderJob] = []
    var connectedBridges: [BridgeRegistration] = []
    var storageReports: [FilmStorageReport] = []
    var waitingOnFinalDescription: String?
    var selection: SidebarDestination? = .library {
        didSet {
            if selection != oldValue {
                showingArchivedNotes = false
                confirmArchiveAllRequested = false
            }
        }
    }
    /// Archived notes by film (the owner film of each note), loaded with the film's notes.
    var archivedNotesByFilm: [UUID: [Note]] = [:]
    /// Ids of notes Claude is working on right now, by film (they can't be archived or reopened).
    var heldNoteIdsByFilm: [UUID: Set<UUID>] = [:]
    /// The Notes panel shows the archive instead of the live notes.
    var showingArchivedNotes = false
    /// The Notes menu asked for "Archive Done Notes…"; the Notes panel opens its confirmation and resets this.
    var confirmArchiveAllRequested = false
    var settings: AppSettings = AppSettings()
    var hubDiscovery: HubDiscovery?
    /// The render PC's last known state; nil until checked, or when this hub has no render PC lane.
    var renderPCStatus: RenderPCStatus?
    /// A render PC check is running.
    var isCheckingRenderPC = false
    /// At least one check finished, so a nil `renderPCStatus` means "no render PC lane", not "not checked yet".
    var hasCheckedRenderPC = false
    @ObservationIgnored private var renderPCCheckGate = LatestRequestGate()
    var isBusy: Bool = false
    var busyMessage: String?
    /// The error banner over the detail area (what failed, what is safe, and the system error).
    var errorBanner: AppErrorBanner?
    var showingRenderFinalSheet: Bool = false
    var showingCheckFixesSheet: Bool = false
    var showingClaudeConnectSheet: Bool = false
    /// The film whose "Remove from Library" confirmation is showing (M6).
    var filmPendingRemoval: Film?
    /// True while the main window is key, has no sheet and no text field is being edited (M7).
    /// Kept up to date by `PlainKeyShortcutGate`; the plain-key menu items are disabled otherwise,
    /// so Space, arrows, n, 1-5, I, O and Esc reach the text field or sheet instead.
    var mainWindowAcceptsPlainKeys: Bool = true

    /// The main window's undo manager (M4): draft shapes, Cancel Drawing and deleted draft notes
    /// are undoable with ⌘Z / ⇧⌘Z.
    @ObservationIgnored weak var undoManager: UndoManager?
    /// Brings the single main window back if it was closed (M1). Set by the main window's view.
    @ObservationIgnored var showMainWindow: (() -> Void)?
    /// Watches the main window and keeps `mainWindowAcceptsPlainKeys` current (M7).
    @ObservationIgnored private(set) var plainKeyGate: PlainKeyShortcutGate?
    /// Undo targets, so saving a note or switching films clears only the drawing's undo steps.
    @ObservationIgnored private let drawingUndoTarget = NSObject()
    @ObservationIgnored private let noteUndoTarget = NSObject()
    /// Where "Set Range Start at Playhead" (I) was pressed: the shot and its Blender frame.
    var draftRangeStartMark: DraftRangeMark?

    // Active drawing & note composer state
    var activeDrawingTool: DrawingShapeKind = .pin
    var activeDrawingColor: DrawingColor = .accent
    var draftShapes: [DrawingShape] = []
    var draftNoteText: String = ""
    var draftRangeEnd: Int? = nil
    var selectedNoteId: UUID? = nil
    /// The draft whose text, drawing and range are in the composer to be changed; nil while the
    /// composer makes a new note.
    var editingNoteId: UUID? = nil
    var noteFieldFocusTrigger: Int = 0
    var copiedMessageFeedback: Bool = false
    /// A draft note is on its way to the hub; a second Return doesn't add it twice (B6).
    private(set) var isSavingDraftNote: Bool = false

    private var eventTask: Task<Void, Never>?
    private var hasStarted = false
    private var didSeedNotificationBaselines = false
    private var knownCompletedJobIds: Set<UUID> = []
    private var knownFixedNoteIdsByFilm: [UUID: Set<UUID>] = [:]
    private var knownQuestionIdsByFilm: [UUID: Set<UUID>] = [:]
    private var pendingSettingsPatches = 0
    private var settingsUpdateTask: Task<Void, Never>?
    /// `shotreview://open` links wait until the library is loaded, so a film that is already in
    /// it is recognised and opens without asking (S5).
    private var didLoadLibrary = false
    private var pendingLinkPaths: [String] = []
    /// True from launch until the library's films are loaded (only when it has films to load). The
    /// window then shows what it is waiting on instead of "No films yet".
    private(set) var isLoadingLibrary = false
    /// Set once loading has taken longer than `libraryStartupNoticeDelay`: usually macOS asking
    /// whether Shot Review may read the films' drive, which loading waits on.
    private(set) var libraryStartupNotice: LibraryStartupNotice?
    @ObservationIgnored var libraryStartupNoticeDelay: Duration = LibraryStartupNotice.delay
    /// Test hook: runs before the hub starts and holds loading back the way macOS's question about a
    /// drive does. In a running app, `SHOTREVIEW_TEST_STARTUP_HOLD=<seconds>` sets it.
    @ObservationIgnored var holdLibraryLoading: (@Sendable () async -> Void)? = {
        guard let text = ProcessInfo.processInfo.environment["SHOTREVIEW_TEST_STARTUP_HOLD"],
              let seconds = Double(text), seconds > 0
        else { return nil }
        return { try? await Task.sleep(for: .seconds(seconds)) }
    }()

    /// The hub the app runs: This Mac renders plus the render PC lane through Flamenco.
    static func makeHub() -> HubService {
        let makeClient: @Sendable (URL) -> any FlamencoAPI = { FlamencoClient(baseURL: $0) }
        let checker = RenderPCChecker(makeClient: makeClient, mounter: NetFSShareMounter())
        let remote = FlamencoRenderExecutor(
            packer: BlenderPackRunner(),
            checker: checker
        )
        return HubService(remoteExecutor: remote, renderPCChecker: checker)
    }

    init(hub: HubService = AppViewModel.makeHub()) {
        self.hub = hub
        voiceNotes = VoiceNoteController(player: playerController)
        plainKeyGate = PlainKeyShortcutGate { [weak self] accepts in
            guard let self, self.mainWindowAcceptsPlainKeys != accepts else { return }
            self.mainWindowAcceptsPlainKeys = accepts
        }
        voiceNotes.reactionDelay = { [weak self] in
            self?.settings.voiceNoteReactionDelay ?? VoiceNoteTiming.defaultReactionDelay
        }
        voiceNotes.onPhrase = { [weak self] placement, text, filmId in
            self?.addVoiceNote(placement: placement, text: text, filmId: filmId)
        }
        voiceNotes.onProblem = { [weak self] message in
            self?.errorBanner = AppErrorBanner(message: message, detail: nil)
        }
    }

    var selectedFilm: Film? {
        guard case .film(let id) = selection else { return nil }
        return films.first { $0.id == id }
    }

    /// A sheet or the remove-film confirmation is up in the main window.
    var isPresentingSheet: Bool {
        showingRenderFinalSheet || showingCheckFixesSheet || showingClaudeConnectSheet || filmPendingRemoval != nil
    }

    /// The plain-key menu shortcuts act only on a film, in the key main window, with no sheet up
    /// and no text field being edited (M7). Otherwise their menu items are disabled and the key
    /// goes to the text field or sheet.
    var plainKeyShortcutsEnabled: Bool {
        selectedFilm != nil && mainWindowAcceptsPlainKeys && !isPresentingSheet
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

    /// The film's own notes plus, for a newer video version, the carried-over ones placed on this
    /// video's matching frame (same note id; the copy only moves its frame and shot).
    func displayNotes(for filmId: UUID) -> [Note] {
        let own = notes(for: filmId)
        guard let film = films.first(where: { $0.id == filmId }), film.isVideo,
              let carried = carriedByFilm[filmId], !carried.isEmpty
        else { return own }
        return own + carried.map { Self.displayCopy(of: $0, on: film) }
    }

    /// Carried-over notes shown on `filmId`, by note id.
    func carriedNotesById(for filmId: UUID) -> [UUID: CarriedNote] {
        Dictionary((carriedByFilm[filmId] ?? []).map { ($0.note.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private static func displayCopy(of carried: CarriedNote, on film: Film) -> Note {
        var note = carried.note
        let frame = carried.displayVideoFrame
        let delta = frame - note.blendFrame
        note.blendFrame = frame
        note.filmFrame = max(0, frame - 1)
        note.rangeEnd = note.rangeEnd.map { $0 + delta }
        if let shot = film.shots.first(where: { $0.frameStart <= frame && frame <= $0.frameEnd }) {
            note.shotId = shot.id
        }
        return note
    }

    /// The archive shown in this film's Notes panel: its own archived notes plus, on the newest version
    /// of a video, those of its older versions (carried notes are archived on the film they live on),
    /// each placed on this video's matching frame like a live carried note.
    func archivedNotes(for filmId: UUID) -> [Note] {
        let own = archivedNotesByFilm[filmId] ?? []
        let older = archivedFromOlderVersions(for: filmId)
        guard !older.isEmpty, let film = films.first(where: { $0.id == filmId }) else { return own }
        return own + older.map { Self.displayCopy(of: $0, on: film) }
    }

    /// Archived notes of the older versions shown on `filmId`, by note id (for the "from vN" badge and
    /// to send restore and delete to the film each note lives on).
    func archivedCarriedNotesById(for filmId: UUID) -> [UUID: CarriedNote] {
        Dictionary(archivedFromOlderVersions(for: filmId).map { ($0.note.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Only the newest version of a video shows the older versions' archives, as with the live carry.
    private func archivedFromOlderVersions(for filmId: UUID) -> [CarriedNote] {
        guard let film = films.first(where: { $0.id == filmId }), film.isVideo,
              !films.contains(where: { $0.id != filmId && $0.isVideo && $0.video?.previousFilmId == filmId })
        else { return [] }
        return VideoVersions.olderVersions(of: film, films: films).reversed().flatMap { owner -> [CarriedNote] in
            let label = VideoVersions.label(of: owner)
            return (archivedNotesByFilm[owner.id] ?? []).map { note in
                let match = VideoVersions.match(for: note, in: film)
                return CarriedNote(
                    note: note, ownerFilmId: owner.id, displayVideoFrame: match.frame, fromLabel: label, matched: match.matched
                )
            }
        }
    }

    /// The film an archived note shown on `filmId` lives on.
    private func archivedOwnerFilmId(of noteId: UUID, shownOn filmId: UUID) -> UUID {
        if archivedNotesByFilm[filmId]?.contains(where: { $0.id == noteId }) == true { return filmId }
        return archivedCarriedNotesById(for: filmId)[noteId]?.ownerFilmId ?? filmId
    }

    /// The film a note lives on: its own version, or the older one a carried note was made on.
    private func ownerFilmId(of noteId: UUID, shownOn filmId: UUID) -> UUID {
        carriedNotesById(for: filmId)[noteId]?.ownerFilmId ?? filmId
    }

    /// Claude is working on this note right now, so it can't be archived or reopened.
    func isHeldByClaude(_ note: Note, filmId: UUID) -> Bool {
        heldNoteIdsByFilm[ownerFilmId(of: note.id, shownOn: filmId)]?.contains(note.id) ?? false
    }

    func canArchiveNote(_ note: Note, filmId: UUID) -> Bool {
        note.canBeArchived(heldByClaude: isHeldByClaude(note, filmId: filmId))
    }

    func canReopenNote(_ note: Note, filmId: UUID) -> Bool {
        note.canBeReopened(heldByClaude: isHeldByClaude(note, filmId: filmId))
    }

    /// Done notes in this film's Notes panel (its own plus carried ones), with the film each lives on.
    func doneNotesShown(for filmId: UUID) -> [(ownerFilmId: UUID, noteId: UUID)] {
        displayNotes(for: filmId)
            .filter { $0.status.isDone && !$0.isUnconfirmedImport }
            .map { (ownerFilmId(of: $0.id, shownOn: filmId), $0.id) }
    }

    func channel(for filmId: UUID) -> ChannelState {
        channelsByFilm[filmId] ?? ChannelState()
    }

    func claudeState(for filmId: UUID) -> ClaudeConnectionState {
        claudeStateByFilm[filmId] ?? .disconnected
    }

    /// Open notes for the sidebar badge; a newer video version counts the open notes it carries too,
    /// matching its Notes panel.
    func openNoteCount(for filmId: UUID) -> Int {
        displayNotes(for: filmId).filter(\.status.isOpen).count
    }

    /// Notes the next Send delivers, the same ones the hub's `sendNotes` picks. Imported notes Duvan
    /// hasn't confirmed never count (S1). A note reopened on a newer video version counts only there,
    /// which is where it sends from.
    func pendingSendCount(for filmId: UUID) -> Int {
        notes(for: filmId).filter {
            $0.isAwaitingSend && !VideoVersions.isSentFromNewerVersion($0, ownerId: filmId, films: films)
        }.count
            + (carriedByFilm[filmId] ?? []).filter {
                $0.note.isAwaitingSend
                    && VideoVersions.isSentFromNewerVersion($0.note, ownerId: $0.ownerFilmId, films: films)
            }.count
    }

    /// Fixed notes for Check fixes. An unconfirmed imported note is left out: approving it would
    /// tell Claude about a note Duvan never confirmed (S1). A newer video version adds the fixed
    /// notes carried over from the previous one.
    func fixedNotes(for filmId: UUID) -> [Note] {
        displayNotes(for: filmId).filter { $0.status == .fixed && !$0.isUnconfirmedImport }
    }

    /// Before and after frames for a fixed note on a video. Before is the version the note was made on;
    /// After is the matching frame of `film` when the note was carried over to it (none on its own version).
    func videoFixPictures(note: Note, film: Film) async throws -> VideoFixPictures {
        if let carried = carriedNotesById(for: film.id)[note.id],
           let owner = films.first(where: { $0.id == carried.ownerFilmId }) {
            let images = try await VideoFixComparison.images(note: carried.note, owner: owner, shownOn: film)
            return VideoFixPictures(
                before: images.before,
                after: images.after,
                beforeLabel: "Before · \(carried.fromLabel) f \(carried.note.blendFrame)",
                afterLabel: "After · \(VideoVersions.label(of: film)) f \(carried.displayVideoFrame)"
            )
        }
        let own = notes(for: film.id).first { $0.id == note.id } ?? note
        let images = try await VideoFixComparison.images(note: own, owner: film, shownOn: nil)
        return VideoFixPictures(
            before: images.before,
            after: nil,
            beforeLabel: "Before · \(VideoVersions.label(of: film)) f \(own.blendFrame)",
            afterLabel: nil
        )
    }

    func startIfNeeded() {
        guard !hasStarted else { return }
        hasStarted = true
        notificationManager.requestAuthorizationIfNeeded()
        observeReturningVideos()
        showLibraryIsLoading()

        eventTask = Task { [weak self] in
            guard let self else { return }
            let stream = await hub.events()
            for await event in stream {
                self.handleHubEvent(event)
            }
        }

        Task { [weak self] in
            guard let self else { return }
            await self.holdLibraryLoading?()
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
                self.errorBanner = AppFailure.startHub.banner(error)
            }
            self.didLoadLibrary = true
            self.isLoadingLibrary = false
            self.libraryStartupNotice = nil
            let links = self.pendingLinkPaths
            self.pendingLinkPaths.removeAll()
            for path in links {
                self.openFilmFromLink(path: path)
            }
        }
    }

    /// Marks the library as loading, and after a moment says what it is waiting on. The film list
    /// (`films.json`) is on this Mac, so reading it here never waits on a drive; the films' own data
    /// is beside each film, and the hub's start waits there when macOS asks about the drive.
    private func showLibraryIsLoading() {
        let filmPaths = FilmStore(paths: hub.paths).loadFilmLibrary().map(\.mainBlendPath)
        guard !filmPaths.isEmpty else { return }
        isLoadingLibrary = true
        let delay = libraryStartupNoticeDelay
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, self.isLoadingLibrary else { return }
            self.libraryStartupNotice = LibraryStartupNotice(
                driveNames: LibraryVolumes.externalVolumeNames(ofFilesAt: filmPaths)
            )
        }
    }

    private func refreshNotesAndChannels(for films: [Film], seedBaselinesOnly: Bool = false) async {
        for film in films {
            let loadedNotes = await hub.getNotes(filmId: film.id)
            let loadedChannel = await hub.getChannel(filmId: film.id)
            notesByFilm[film.id] = loadedNotes
            archivedNotesByFilm[film.id] = await hub.archivedNotes(for: film.id)
            heldNoteIdsByFilm[film.id] = await hub.heldNoteIds(for: film.id)
            channelsByFilm[film.id] = loadedChannel
            carriedByFilm[film.id] = film.isVideo ? await hub.carriedNotes(for: film.id) : nil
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
        voiceNotes.turnOff()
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
            let remaining = Set(updated.map(\.id))
            self.notesByFilm = self.notesByFilm.filter { remaining.contains($0.key) }
            self.carriedByFilm = self.carriedByFilm.filter { remaining.contains($0.key) }
            self.channelsByFilm = self.channelsByFilm.filter { remaining.contains($0.key) }
            self.claudeStateByFilm = self.claudeStateByFilm.filter { remaining.contains($0.key) }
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
            // One film changed (P2): reload just its notes, channel and Claude state, instead of
            // every film as `.filmsChanged` does (that event is now only for added films).
            Task { [weak self] in
                await self?.refreshNotesAndChannels(for: [updatedFilm])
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
            self.showMainWindow?()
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
                self.archivedNotesByFilm[filmId] = await self.hub.archivedNotes(for: filmId)
                self.heldNoteIdsByFilm[filmId] = await self.hub.heldNoteIds(for: filmId)
                // The newest version of a chain shows this film's notes too ("from v1"): refresh what
                // every video carries, since the newest one may be several versions away.
                for film in self.films where film.isVideo {
                    self.carriedByFilm[film.id] = await self.hub.carriedNotes(for: film.id)
                }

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
                // A delivery just happened: which notes Claude holds may have changed.
                self.heldNoteIdsByFilm[filmId] = await self.hub.heldNoteIds(for: filmId)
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

    /// There is a drawing or text in the composer and a frame under the playhead to put it on.
    var canAddDraftNote: Bool {
        selectedFilm != nil && playerController.currentLocation != nil && !isSavingDraftNote
            && (!draftShapes.isEmpty || !draftNoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    func focusNewNoteField() {
        guard selectedFilm != nil else { return }
        playerController.pause()
        noteFieldFocusTrigger += 1
    }

    func selectDrawingTool(_ tool: DrawingShapeKind) {
        activeDrawingTool = tool
    }

    /// Adds a shape drawn on the canvas; ⌘Z takes it away again (M4).
    func addDraftShape(_ shape: DrawingShape) {
        applyDraftDrawing(shapes: draftShapes + [shape], rangeEnd: draftRangeEnd, actionName: "Draw Shape")
    }

    /// The composer's "Undo last shape" button. The removal itself is undoable too.
    func undoLastDraftShape() {
        guard !draftShapes.isEmpty else { return }
        applyDraftDrawing(shapes: Array(draftShapes.dropLast()), rangeEnd: draftRangeEnd, actionName: "Remove Shape")
    }

    /// Esc / "Cancel Drawing" / the composer's clear button: clears the shapes and the frame range,
    /// undoable with ⌘Z (M4).
    func clearDraftDrawing() {
        // While a draft is being changed, the shapes in the composer are that note's own: this
        // stops the editing and leaves the note as it was.
        if editingNoteId != nil {
            cancelEditingNote()
            return
        }
        draftRangeStartMark = nil
        applyDraftDrawing(shapes: [], rangeEnd: nil, actionName: "Cancel Drawing")
    }

    /// Clears the composer without an undo step, and forgets the drawing's undo history: used when
    /// another film is selected, so ⌘Z can't bring a drawing back onto a different film.
    func resetDraftComposer() {
        undoManager?.removeAllActions(withTarget: drawingUndoTarget)
        draftShapes.removeAll()
        draftRangeEnd = nil
        draftRangeStartMark = nil
        draftNoteText = ""
        selectedNoteId = nil
        editingNoteId = nil
    }

    // MARK: Changing a draft note

    /// The draft that is in the composer to be changed, while it is still a draft of this film.
    var editingNote: Note? {
        guard let editingNoteId, let film = selectedFilm else { return nil }
        return notes(for: film.id).first { $0.id == editingNoteId && $0.canBeEdited }
    }

    /// Only the film's own drafts can be changed (not sent notes, imports, or notes carried over
    /// from another version of a video).
    func canEditNote(_ note: Note, filmId: UUID) -> Bool {
        note.canBeEdited && notes(for: filmId).contains { $0.id == note.id }
    }

    /// Puts a draft's text, drawing and range into the composer, on the draft's own frame, so
    /// Duvan can fix a misheard word, draw on it or change its range. Return saves the changes.
    func beginEditingNote(_ note: Note) {
        guard let film = selectedFilm, canEditNote(note, filmId: film.id) else { return }
        undoManager?.removeAllActions(withTarget: drawingUndoTarget)
        selectedNoteId = note.id
        playerController.pause()
        playerController.seek(toFilmFrame: note.filmFrame)
        editingNoteId = note.id
        draftNoteText = note.text
        draftShapes = note.drawing
        draftRangeEnd = note.rangeEnd
        draftRangeStartMark = nil
        noteFieldFocusTrigger += 1
    }

    /// Stops changing the draft and empties the composer; the note stays as it was saved.
    func cancelEditingNote() {
        guard editingNoteId != nil else { return }
        undoManager?.removeAllActions(withTarget: drawingUndoTarget)
        editingNoteId = nil
        draftShapes = []
        draftRangeEnd = nil
        draftRangeStartMark = nil
        draftNoteText = ""
    }

    /// The playhead moved to another shot. A range belongs to one shot, so the composer's range is
    /// dropped; a draft being changed stops being changed once the playhead leaves its shot.
    func playheadChangedShot() {
        if let note = editingNote {
            if playerController.currentShotId != note.shotId {
                cancelEditingNote()
            }
            return
        }
        draftRangeEnd = nil
    }

    private func saveEditedNote(_ note: Note, filmId: UUID, text: String, shapes: [DrawingShape]) {
        let rangeEnd = draftRangeEnd.flatMap { $0 > note.blendFrame ? $0 : nil }
        isSavingDraftNote = true
        Task {
            defer { self.isSavingDraftNote = false }
            do {
                _ = try await hub.updateNote(
                    filmId: filmId,
                    noteId: note.id,
                    request: UpdateNoteRequest(
                        text: text,
                        drawing: shapes,
                        rangeEnd: rangeEnd,
                        clearRangeEnd: rangeEnd == nil ? true : nil
                    )
                )
                // Leave the composer alone if Duvan has moved on to something else meanwhile.
                if self.editingNoteId == note.id {
                    self.cancelEditingNote()
                }
                self.selectedNoteId = note.id
            } catch {
                self.errorBanner = AppFailure.updateNote.banner(error)
            }
        }
    }

    // MARK: Voice notes

    /// The mic button and V: turns voice notes on or off for the film on screen.
    func toggleVoiceNotes() {
        guard selectedFilm != nil || voiceNotes.isOn else { return }
        voiceNotes.toggle()
    }

    /// A phrase Duvan said while the film played becomes a draft like any other: he reads it,
    /// changes or deletes it, and it reaches Claude only when he presses Send.
    private func addVoiceNote(placement: VoiceNotePlacement, text: String, filmId: UUID) {
        guard let film = films.first(where: { $0.id == filmId }) else { return }
        let shot = film.shots.first { $0.id == placement.shotId }
        let madeOnRev = shot?.previewRev ?? film.revision
        perform(.saveVoiceNote) { [self] in
            _ = try await hub.createNote(
                filmId: filmId,
                shotId: placement.shotId,
                blendFrame: placement.blendFrame,
                filmFrame: placement.filmFrame,
                rangeEnd: placement.rangeEnd,
                text: text,
                madeOnRev: madeOnRev,
                madeByVoice: true
            )
        }
    }

    /// Sets the draft shapes and range and registers the reverse change with the window's undo
    /// manager. Because the undo step calls this again, the reverse lands on the redo stack.
    private func applyDraftDrawing(shapes: [DrawingShape], rangeEnd: Int?, actionName: String) {
        let oldShapes = draftShapes
        let oldRangeEnd = draftRangeEnd
        let rangeShotId = playerController.currentShotId
        guard oldShapes != shapes || oldRangeEnd != rangeEnd else { return }
        draftShapes = shapes
        draftRangeEnd = rangeEnd

        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: drawingUndoTarget) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // A range belongs to one shot: don't bring it back after the playhead left that shot.
                let restoredRange = self.playerController.currentShotId == rangeShotId ? oldRangeEnd : nil
                self.applyDraftDrawing(shapes: oldShapes, rangeEnd: restoredRange, actionName: actionName)
            }
        }
        undoManager.setActionName(actionName)
    }

    // MARK: Frame range from the keyboard (A2)

    var canMarkRangeStart: Bool {
        playerController.currentLocation != nil
    }

    /// The Blender frame "Set Range End at Playhead" would use, or nil when it can't: the start
    /// mark must be in the playhead's shot and before it.
    var rangeEndCandidate: Int? {
        guard let mark = draftRangeStartMark,
              let loc = playerController.currentLocation,
              loc.shotId == mark.shotId,
              loc.blendFrame > mark.blendFrame
        else { return nil }
        return loc.blendFrame
    }

    /// "Set Range Start at Playhead" (I): remembers where the range starts.
    func markRangeStartAtPlayhead() {
        guard let loc = playerController.currentLocation else { return }
        playerController.pause()
        draftRangeStartMark = DraftRangeMark(shotId: loc.shotId, blendFrame: loc.blendFrame, filmFrame: loc.filmFrame)
        AccessibilityNotification.Announcement("Range starts at frame \(loc.blendFrame)").post()
        // A range end from before that is no longer after the new start is dropped.
        if let end = draftRangeEnd, end <= loc.blendFrame {
            applyDraftDrawing(shapes: draftShapes, rangeEnd: nil, actionName: "Set Range Start")
        }
    }

    /// "Set Range End at Playhead" (O): the range runs from the start mark to here, and the
    /// playhead goes back to the start, where the note will be added.
    func setRangeEndAtPlayhead() {
        guard let end = rangeEndCandidate, let mark = draftRangeStartMark else { return }
        playerController.pause()
        playerController.seek(toFilmFrame: mark.filmFrame)
        applyDraftDrawing(shapes: draftShapes, rangeEnd: end, actionName: "Set Range End")
        AccessibilityNotification.Announcement("Range set to frames \(mark.blendFrame) to \(end)").post()
    }

    func selectAndJumpToNote(_ note: Note) {
        // Picking another note ends the changing of the one in the composer.
        if editingNoteId != nil, editingNoteId != note.id {
            cancelEditingNote()
        }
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

        guard !isSavingDraftNote else { return }

        // The composer holds a draft that is being changed: save the changes to that note.
        if let editing = editingNote {
            saveEditedNote(editing, filmId: film.id, text: text, shapes: shapes)
            return
        }
        // The note being changed was sent or deleted meanwhile: what is in the composer becomes a new note.
        editingNoteId = nil

        let rangeEnd = draftRangeEnd
        let shot = film.shots.first { $0.id == loc.shotId }
        let madeOnRev = shot?.previewRev ?? film.revision

        // The text, drawing and range stay in the composer until the hub has saved the note (B6),
        // so a failed save loses nothing.
        isSavingDraftNote = true
        Task {
            defer { self.isSavingDraftNote = false }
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
                // Clear only what was saved; anything Duvan changed meanwhile stays.
                if self.draftNoteText.trimmingCharacters(in: .whitespacesAndNewlines) == text {
                    self.draftNoteText = ""
                }
                if self.draftShapes == shapes {
                    self.draftShapes = []
                }
                if self.draftRangeEnd == rangeEnd {
                    self.draftRangeEnd = nil
                    self.draftRangeStartMark = nil
                }
                // The drawing now lives in the note: ⌘Z must not bring it back into the composer.
                self.undoManager?.removeAllActions(withTarget: self.drawingUndoTarget)
                self.selectedNoteId = created.id
            } catch {
                self.errorBanner = AppFailure.saveNote.banner(error)
            }
        }
    }

    func deleteNote(filmId: UUID, noteId: UUID) {
        if selectedNoteId == noteId {
            selectedNoteId = nil
        }
        if editingNoteId == noteId {
            cancelEditingNote()
        }
        // Only Duvan's own drafts can be brought back with ⌘Z (an imported note would come back
        // as his own draft, which would skip the S1 confirmation).
        let restorable = notes(for: filmId).first { $0.id == noteId && $0.status == .draft && !$0.isUnconfirmedImport }
        perform(.deleteNote) { [self] in
            try await hub.deleteNote(filmId: filmId, noteId: noteId)
            if let restorable {
                self.registerUndoDeleteNote(restorable, filmId: filmId)
            }
        }
    }

    /// ⌘Z after deleting a draft note adds it back (M4). The hub gives it a new id, so redo
    /// deletes whichever note the undo created.
    private func registerUndoDeleteNote(_ note: Note, filmId: UUID) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: noteUndoTarget) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.restoreDeletedDraftNote(note, filmId: filmId)
            }
        }
        undoManager.setActionName("Delete Note")
    }

    private func restoreDeletedDraftNote(_ note: Note, filmId: UUID) {
        let restoredId = RestoredNoteId()
        undoManager?.registerUndo(withTarget: noteUndoTarget) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let id = restoredId.value else { return }
                self.deleteNote(filmId: filmId, noteId: id)
            }
        }
        undoManager?.setActionName("Delete Note")
        perform(.restoreDeletedNote) { [self] in
            let created = try await hub.createNote(
                filmId: filmId,
                shotId: note.shotId,
                blendFrame: note.blendFrame,
                filmFrame: note.filmFrame,
                rangeEnd: note.rangeEnd,
                text: note.text,
                drawing: note.drawing,
                madeOnRev: note.madeOnRev,
                madeByVoice: note.isVoiceNote
            )
            restoredId.value = created.id
            self.selectedNoteId = created.id
        }
    }

    /// Confirms an imported note as Duvan's own (S1), or all of the film's when `noteId` is nil.
    /// Confirmed notes become drafts; they reach Claude only when he presses Send.
    func confirmImportedNotes(filmId: UUID, noteId: UUID?) {
        perform(.confirmImportedNotes) { [self] in
            _ = try await hub.confirmImportedNotes(filmId: filmId, noteIds: noteId.map { [$0] })
        }
    }

    func approveNote(filmId: UUID, noteId: UUID) {
        // A carried-over note is approved where it lives: on the version it was made on.
        let ownerId = carriedNotesById(for: filmId)[noteId]?.ownerFilmId ?? filmId
        perform(.approveNote) { [self] in
            _ = try await hub.updateNote(
                filmId: ownerId,
                noteId: noteId,
                request: UpdateNoteRequest(status: .approved)
            )
        }
    }

    /// Approves each note in turn on the film it lives on. Stops at the first failure and says how
    /// many went through.
    func approveNotes(filmId: UUID, noteIds: [UUID]) {
        let targets = noteIds.map { (ownerFilmId(of: $0, shownOn: filmId), $0) }
        Task {
            var approved = 0
            for (ownerId, noteId) in targets {
                do {
                    _ = try await hub.updateNote(
                        filmId: ownerId,
                        noteId: noteId,
                        request: UpdateNoteRequest(status: .approved)
                    )
                    approved += 1
                } catch {
                    let banner = AppFailure.approveNote.banner(error)
                    self.errorBanner = AppErrorBanner(
                        message: "Approved \(approved) of \(targets.count). \(banner.message)",
                        detail: banner.detail
                    )
                    return
                }
            }
        }
    }

    func archiveNote(filmId: UUID, noteId: UUID) {
        let ownerId = ownerFilmId(of: noteId, shownOn: filmId)
        if selectedNoteId == noteId { selectedNoteId = nil }
        perform(.archiveNote) { [self] in
            _ = try await hub.archiveNotes(filmId: ownerId, noteIds: [noteId])
            registerUndoArchive([(ownerId, [noteId])], actionName: "Archive Note")
        }
    }

    /// Archives every done note shown here, one hub call per film they live on, as one undo step.
    func archiveAllDone(filmId: UUID) {
        var idsByOwner: [UUID: [UUID]] = [:]
        var owners: [UUID] = []
        for (ownerId, noteId) in doneNotesShown(for: filmId) {
            if idsByOwner[ownerId] == nil { owners.append(ownerId) }
            idsByOwner[ownerId, default: []].append(noteId)
        }
        let groups = owners.map { (ownerFilmId: $0, noteIds: idsByOwner[$0] ?? []) }
        guard !groups.isEmpty else { return }
        if let selected = selectedNoteId, groups.contains(where: { $0.noteIds.contains(selected) }) {
            selectedNoteId = nil
        }
        perform(.archiveNotes) { [self] in
            var archivedGroups: [(ownerFilmId: UUID, noteIds: [UUID])] = []
            defer {
                if !archivedGroups.isEmpty {
                    registerUndoArchive(archivedGroups, actionName: "Archive Notes")
                }
            }
            for group in groups {
                _ = try await hub.archiveNotes(filmId: group.ownerFilmId, noteIds: group.noteIds)
                archivedGroups.append(group)
            }
        }
    }

    /// Restores archived notes shown on `filmId`, one hub call per film they live on, as one undo step.
    func restoreArchivedNotes(filmId: UUID, noteIds: [UUID]) {
        var idsByOwner: [UUID: [UUID]] = [:]
        var owners: [UUID] = []
        for noteId in noteIds {
            let ownerId = archivedOwnerFilmId(of: noteId, shownOn: filmId)
            if idsByOwner[ownerId] == nil { owners.append(ownerId) }
            idsByOwner[ownerId, default: []].append(noteId)
        }
        let groups = owners.map { (ownerFilmId: $0, noteIds: idsByOwner[$0] ?? []) }
        guard !groups.isEmpty else { return }
        perform(.restoreArchivedNote) { [self] in
            var restoredGroups: [(ownerFilmId: UUID, noteIds: [UUID])] = []
            defer {
                if !restoredGroups.isEmpty {
                    registerUndoRestore(restoredGroups, actionName: noteIds.count == 1 ? "Restore Note" : "Restore Notes")
                }
            }
            for group in groups {
                _ = try await hub.unarchiveNotes(filmId: group.ownerFilmId, noteIds: group.noteIds)
                restoredGroups.append(group)
            }
        }
    }

    func deleteArchivedNote(filmId: UUID, noteId: UUID) {
        let ownerId = archivedOwnerFilmId(of: noteId, shownOn: filmId)
        perform(.deleteArchivedNote) { [self] in
            try await hub.deleteArchivedNote(filmId: ownerId, noteId: noteId)
        }
    }

    /// ⌘Z after archiving brings the notes back; redo archives them again.
    private func registerUndoArchive(_ groups: [(ownerFilmId: UUID, noteIds: [UUID])], actionName: String) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: noteUndoTarget) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.undoArchive(groups, actionName: actionName)
            }
        }
        undoManager.setActionName(actionName)
    }

    private func undoArchive(_ groups: [(ownerFilmId: UUID, noteIds: [UUID])], actionName: String) {
        undoManager?.registerUndo(withTarget: noteUndoTarget) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.redoArchive(groups, actionName: actionName)
            }
        }
        undoManager?.setActionName(actionName)
        perform(.restoreArchivedNote) { [self] in
            for group in groups {
                _ = try await hub.unarchiveNotes(filmId: group.ownerFilmId, noteIds: group.noteIds)
            }
        }
    }

    private func redoArchive(_ groups: [(ownerFilmId: UUID, noteIds: [UUID])], actionName: String) {
        undoManager?.registerUndo(withTarget: noteUndoTarget) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.undoArchive(groups, actionName: actionName)
            }
        }
        undoManager?.setActionName(actionName)
        perform(.archiveNotes) { [self] in
            for group in groups {
                _ = try await hub.archiveNotes(filmId: group.ownerFilmId, noteIds: group.noteIds)
            }
        }
    }

    /// ⌘Z after restoring from the archive puts the notes back in it; redo restores them again. Undoing
    /// a restore is archiving the same groups again, so it reuses the archive's redo/undo pair.
    private func registerUndoRestore(_ groups: [(ownerFilmId: UUID, noteIds: [UUID])], actionName: String) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: noteUndoTarget) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.redoArchive(groups, actionName: actionName)
            }
        }
        undoManager.setActionName(actionName)
    }

    func reopenNote(filmId: UUID, noteId: UUID, reply: String) {
        if carriedNotesById(for: filmId)[noteId] != nil {
            // Reopened from the newer version: Claude gets this version's frame.
            perform(.reopenNote) { [self] in
                _ = try await hub.reopenCarriedNote(noteId: noteId, onFilmId: filmId, reply: reply.isEmpty ? nil : reply)
            }
            return
        }
        perform(.reopenNote) { [self] in
            _ = try await hub.updateNote(
                filmId: filmId,
                noteId: noteId,
                request: UpdateNoteRequest(
                    status: .reopened,
                    reply: reply.isEmpty ? nil : reply
                )
            )
        }
    }

    func sendNotes(for filmId: UUID) {
        guard pendingSendCount(for: filmId) > 0 else { return }
        perform(.sendNotes) { [self] in
            _ = try await hub.sendNotes(filmId: filmId)
        }
    }

    func answerQuestion(filmId: UUID, questionId: UUID, selectedOptionIds: [String]) {
        perform(.answerQuestion) { [self] in
            _ = try await hub.answerQuestion(
                filmId: filmId,
                questionId: questionId,
                selectedOptionIds: selectedOptionIds
            )
        }
    }

    func copyNotesAsMessage(for film: Film) {
        let filmNotes = notes(for: film.id)
        let pending = filmNotes.filter { $0.status.isUnsent || $0.status == .sent }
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
        panel.message = "Choose a Blender .blend file or an exported film video (.mp4, .mov, .m4v)."
        panel.prompt = "Open"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = Self.filmContentTypes
        if panel.runModal() == .OK, let url = panel.url {
            openFilm(at: url)
        }
    }

    /// "Remove from Library" (M6), after Duvan confirmed it. The hub forgets the film; the .blend
    /// files and the film's Shot Review data stay on disk, so opening the .blend brings it back.
    func removeFilmFromLibrary(_ film: Film) {
        perform(.removeFilm) { [self] in
            try await hub.removeFilm(filmId: film.id)
            if case .film(let id) = self.selection, id == film.id {
                self.selection = self.films.first.map { .film($0.id) } ?? .library
            }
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

    /// What Open Film accepts: a .blend, or an exported video of the film.
    private static var filmContentTypes: [UTType] {
        (["blend"] + VideoProbe.videoExtensions.sorted()).compactMap { UTType(filenameExtension: $0) }
    }

    private static func isBlend(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "blend"
    }

    private static func isFilmFile(_ url: URL) -> Bool {
        url.isFileURL && (isBlend(url) || VideoProbe.isVideoPath(url.path))
    }

    func openFilm(at url: URL) {
        guard Self.isFilmFile(url) else {
            errorBanner = AppFailure.notABlendFile.banner()
            return
        }
        if VideoProbe.isVideoPath(url.path) {
            // No map is passed: the hub reads the video's .shotmap.json sidecar if there is one.
            runAsync(message: "Opening \(url.lastPathComponent)…", failure: .openFilm) { [hub] in
                let film = try await hub.openFilm(at: url.path, focusUI: true)
                await MainActor.run {
                    self.selection = .film(film.id)
                    self.playerController.sync(film: film)
                }
            }
            return
        }
        runAsync(message: "Detecting shots in \(url.lastPathComponent)…", failure: .openFilm) { [hub] in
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
        runAsync(message: "Detecting shots in \(url.lastPathComponent)…", failure: .addExtraBlend) { [hub] in
            let updated = try await hub.addExtraBlend(filmId: filmId, rawPath: url.path)
            if updated.enabledShots.contains(where: { $0.previewRev == nil }) {
                _ = try? await hub.queuePreviews(filmId: filmId)
            }
        }
    }

    func redetectShots(for filmId: UUID) {
        runAsync(message: "Detecting shots again…", failure: .redetectShots) { [hub] in
            _ = try await hub.redetectShots(filmId: filmId)
        }
    }

    // MARK: - Shot Mutations

    func toggleShotEnabled(filmId: UUID, shot: Shot) {
        perform(.changeShot) { [self] in
            _ = try await hub.patchShot(
                filmId: filmId,
                shotId: shot.id,
                patch: PatchShotRequest(enabled: !shot.enabled)
            )
        }
    }

    func markShotChanged(filmId: UUID, shot: Shot) {
        perform(.changeShot) { [self] in
            _ = try await hub.patchShot(
                filmId: filmId,
                shotId: shot.id,
                patch: PatchShotRequest(
                    dirtyPreview: true,
                    dirtyFinal: true,
                    dirtyReason: "Marked changed manually"
                )
            )
        }
    }

    func renameShot(filmId: UUID, shot: Shot, newName: String) {
        perform(.renameShot) { [self] in
            _ = try await hub.patchShot(
                filmId: filmId,
                shotId: shot.id,
                patch: PatchShotRequest(name: newName)
            )
        }
    }

    func splitShot(filmId: UUID, shot: Shot, atFrame frame: Int) {
        perform(.splitShot) { [self] in
            _ = try await hub.patchShot(
                filmId: filmId,
                shotId: shot.id,
                patch: PatchShotRequest(splitAtFrame: frame)
            )
        }
    }

    // MARK: - Render Queue Actions

    func queuePreviews(for filmId: UUID, shotIds: [UUID]? = nil) {
        let identifiers = shotIds?.map(\.uuidString)
        perform(.queuePreviews) { [self] in
            _ = try await hub.queuePreviews(filmId: filmId, shotIdentifiers: identifiers)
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
        perform(.rerenderAllShots) { [self] in
            _ = try await hub.markAllShotsDirtyAndPreview(filmId: filmId)
        }
    }

    func dismissSharedDatablocks(for filmId: UUID) {
        perform(.dismissSharedDatablocks) { [self] in
            _ = try await hub.dismissSharedDatablocks(filmId: filmId)
        }
    }

    func queueFinals(for filmId: UUID, shotIds: [UUID]? = nil, all: Bool = false) {
        let identifiers = shotIds?.map(\.uuidString)
        perform(.queueFinals) { [self] in
            _ = try await hub.queueFinals(filmId: filmId, shotIdentifiers: identifiers, all: all)
        }
    }

    func confirmFinalRender(
        for filmId: UUID,
        all: Bool,
        customRendersFolder: String?,
        renderWithUserAddons: Bool,
        renderOn: RenderTarget? = nil
    ) {
        perform(.queueFinals) { [self] in
            _ = try await hub.updateFilmSettings(
                filmId: filmId,
                rendersFolder: customRendersFolder,
                clearRendersFolder: customRendersFolder == nil,
                renderWithUserAddons: renderWithUserAddons
            )
            _ = try await hub.queueFinals(filmId: filmId, all: all, renderOn: renderOn)
        }
    }

    func assembleFinalFilm(for filmId: UUID) {
        runAsync(message: "Assembling final ProRes film…", failure: .assembleFinalFilm) { [hub] in
            _ = try await hub.assembleFinalFilm(filmId: filmId)
        }
    }

    func pauseRunningFinal() {
        perform(.pauseRender) { [self] in
            _ = try await hub.pauseRunningFinal()
        }
    }

    func pauseJob(id: UUID) {
        perform(.pauseRender) { [self] in
            _ = try await hub.pauseJob(id: id)
        }
    }

    func resumeJob(id: UUID) {
        perform(.resumeRender) { [self] in
            _ = try await hub.resumeJob(id: id)
        }
    }

    func cancelJob(id: UUID) {
        perform(.cancelRender) { [self] in
            _ = try await hub.cancelJob(id: id)
        }
    }

    /// Cancels a render PC job there and queues its missing frames on this Mac. Nothing is lost.
    func moveJobToThisMac(id: UUID) {
        perform(.moveToThisMac) { [self] in
            _ = try await hub.moveJobToThisMac(id: id)
        }
    }

    // MARK: - Render PC

    /// Checks the render PC now (Settings opening, Check Again, a changed address, the Render Final sheet).
    /// Never runs on a timer. Only the newest check's answer is shown: an older one that answers late
    /// (say, a dead address timing out) is dropped and doesn't end "checking" for the newer one.
    func refreshRenderPCStatus() {
        let token = renderPCCheckGate.begin()
        isCheckingRenderPC = true
        Task {
            let status = await hub.renderPCStatus(refresh: true)
            guard self.renderPCCheckGate.isLatest(token) else { return }
            self.renderPCStatus = status
            self.hasCheckedRenderPC = true
            self.isCheckingRenderPC = false
        }
    }

    /// What a render PC connection save left behind: the hub's saved render PC settings (the old ones
    /// when the change was rejected) and, for a rejected value, the message to show under the field.
    struct RenderPCSaveOutcome {
        let saved: RenderPCSettings
        let message: String?
    }

    /// Saves the render PC's address or frames share. Not applied ahead of the hub: the field shows what
    /// the hub saved, and a rejected address returns the hub's message. A saved change checks the PC again.
    func saveRenderPCConnection(_ patch: PatchSettingsRequest) async -> RenderPCSaveOutcome {
        let previous = settingsUpdateTask
        pendingSettingsPatches += 1
        let save = Task { () -> RenderPCSaveOutcome in
            await previous?.value
            defer { self.pendingSettingsPatches -= 1 }
            do {
                let updated = try await hub.updateSettings(patch)
                if self.pendingSettingsPatches == 1 {
                    self.settings = updated
                }
                return RenderPCSaveOutcome(saved: updated.renderPC, message: nil)
            } catch HubServiceError.invalidSettings(let message) {
                return RenderPCSaveOutcome(saved: await hub.getSettings().renderPC, message: message)
            } catch {
                // The banner says what failed; the field just goes back to the saved value.
                self.errorBanner = AppFailure.saveSettings.banner(error)
                return RenderPCSaveOutcome(saved: await hub.getSettings().renderPC, message: nil)
            }
        }
        settingsUpdateTask = Task { _ = await save.value }
        let outcome = await save.value
        if outcome.message == nil {
            refreshRenderPCStatus()
        }
        return outcome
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
        panel.title = film.isVideo ? "Locate \(film.name)" : "Relink \(film.name)"
        panel.message = film.isVideo
            ? "Select the moved or renamed video file for \(film.name)."
            : "Select the moved or renamed .blend file for \(film.name)."
        panel.prompt = film.isVideo ? "Locate" : "Relink"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if FileManager.default.fileExists(atPath: film.folder) {
            panel.directoryURL = URL(fileURLWithPath: film.folder, isDirectory: true)
        }
        panel.allowedContentTypes = film.isVideo
            ? VideoProbe.videoExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
            : [UTType(filenameExtension: "blend")].compactMap { $0 }
        if panel.runModal() == .OK, let url = panel.url {
            relinkFilm(filmId: film.id, to: url)
        }
    }

    /// The video's file is there again after its drive was unplugged: reload it through the hub so its
    /// shots, map, version link and notes come back. Does nothing for a video that isn't missing.
    func reloadVideoIfBack(filmId: UUID) {
        guard let film = films.first(where: { $0.id == filmId }), film.isVideo, film.video?.missing == true,
              !reloadingVideoIds.contains(filmId)
        else { return }
        reloadingVideoIds.insert(filmId)
        perform(.reloadVideo) { [self] in
            defer { reloadingVideoIds.remove(filmId) }
            _ = try await hub.reloadVideoIfBack(filmId: filmId)
        }
    }

    /// A video whose drive was unplugged comes back by itself, selected or not: checked when a volume
    /// mounts and when Shot Review comes forward (events only, no timer).
    private func observeReturningVideos() {
        let reload: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor in self?.reloadMissingVideos() }
        }
        missingVideoObservers = [
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didMountNotification, object: nil, queue: .main, using: reload),
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main, using: reload),
        ]
    }

    private func reloadMissingVideos() {
        guard films.contains(where: { $0.isVideo && $0.video?.missing == true }) else { return }
        Task { [hub] in await hub.reloadMissingVideos() }
    }

    func relinkFilm(filmId: UUID, to url: URL) {
        let isVideo = films.first { $0.id == filmId }?.isVideo == true
        guard url.isFileURL, isVideo ? VideoProbe.isVideoPath(url.path) : Self.isBlend(url) else {
            errorBanner = (isVideo ? AppFailure.notAVideoFile : AppFailure.notABlendFile).banner()
            return
        }
        perform(isVideo ? .relinkVideo : .relinkFilm) { [self] in
            let updated = try await hub.relinkFilm(filmId: filmId, newBlendPath: url.path)
            self.playerController.sync(film: updated)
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
                self.errorBanner = AppFailure.saveSettings.banner(error)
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
        if let previewTarget = patch.previewTarget {
            updated.previewTarget = previewTarget
        }
        if let finalTarget = patch.finalTarget {
            updated.finalTarget = finalTarget
        }
        // The render PC fields are validated by the hub and applied from its answer (`saveRenderPCConnection`).
        if let voiceReactionDelay = patch.voiceReactionDelay {
            updated.voiceReactionDelay = VoiceNoteTiming.clampedReactionDelay(voiceReactionDelay)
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
        guard let fileURL = urls.first(where: Self.isFilmFile) else {
            return false
        }
        // A .blend dropped on a .blend film adds its shots; anything else opens on its own.
        if let targetFilmId, Self.isBlend(fileURL),
           films.first(where: { $0.id == targetFilmId })?.isVideo == false {
            addExtraBlend(url: fileURL, to: targetFilmId)
        } else {
            openFilm(at: fileURL)
        }
        return true
    }

    func handleIncomingURL(_ url: URL) {
        showMainWindow?()
        if url.scheme?.lowercased() == ShotReviewInfo.urlScheme {
            guard url.host?.lowercased() == "open" || url.path == "/open",
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let path = components.queryItems?.first(where: { $0.name == "path" })?.value,
                  !path.isEmpty
            else {
                return
            }
            openFilmFromLink(path: path)
            return
        }

        if Self.isFilmFile(url) {
            openFilm(at: url)
        }
    }

    /// Opens a film asked for by a `shotreview://open?path=` link (S5). Any app or web page can
    /// send such a link, so a film that isn't in the library yet opens only after Duvan says yes.
    private func openFilmFromLink(path: String) {
        guard didLoadLibrary else {
            pendingLinkPaths.append(path)
            return
        }
        let url = URL(fileURLWithPath: path)
        let target = url.standardizedFileURL.path
        let inLibrary = films.contains {
            URL(fileURLWithPath: $0.mainBlendPath).standardizedFileURL.path == target
        }
        guard !inLibrary, Self.isFilmFile(url) else {
            openFilm(at: url)
            return
        }

        NSApplication.shared.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Open \(url.lastPathComponent) in Shot Review?"
        alert.informativeText = """
            A link asked Shot Review to open a film that isn't in your library yet:

            \(target)

            Open it only if you expected this, for example after clicking Open in Shot Review in Blender.
            """
        alert.addButton(withTitle: "Open Film")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            openFilm(at: url)
        }
    }

    /// Runs a hub call without blocking the UI; if it throws, shows `failure`'s banner.
    private func perform(_ failure: AppFailure, _ operation: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await operation()
            } catch {
                self.errorBanner = failure.banner(error)
            }
        }
    }

    private func runAsync(message: String, failure: AppFailure, operation: @escaping @Sendable () async throws -> Void) {
        isBusy = true
        busyMessage = message
        errorBanner = nil

        Task {
            defer {
                self.isBusy = false
                self.busyMessage = nil
            }
            do {
                try await operation()
            } catch {
                self.errorBanner = failure.banner(error)
            }
        }
    }
}
