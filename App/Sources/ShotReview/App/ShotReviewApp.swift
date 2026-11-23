import AppKit
import Observation
import ShotReviewCore
import SwiftUI

// MARK: - App Delegate

@MainActor
final class ShotReviewAppDelegate: NSObject, NSApplicationDelegate {
    weak var viewModel: AppViewModel?
    private var queuedURLs: [URL] = []

    func bind(viewModel: AppViewModel) {
        self.viewModel = viewModel
        if !queuedURLs.isEmpty {
            let pending = queuedURLs
            queuedURLs.removeAll()
            for url in pending {
                viewModel.handleIncomingURL(url)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let viewModel else {
            queuedURLs.append(contentsOf: urls)
            return
        }
        for url in urls {
            viewModel.handleIncomingURL(url)
        }
    }

    /// Clicking the Dock icon with the main window closed brings it back (M1).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            viewModel?.showMainWindow?()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel?.shutdown()
    }
}

// MARK: - App Entrypoint

@main
struct ShotReviewApp: App {
    @NSApplicationDelegateAdaptor(ShotReviewAppDelegate.self) private var appDelegate
    @State private var viewModel = AppViewModel()

    var body: some Scene {
        // One main window (M1): one view model, one set of sheets. Closing it keeps the app
        // running; the Window menu, the Dock icon, ⌘O and incoming links bring it back.
        Window(ShotReviewInfo.appName, id: ShotReviewWindowID.main) {
            ContentView(viewModel: viewModel)
                .tint(Brand.Colors.accent)
                .onAppear {
                    appDelegate.bind(viewModel: viewModel)
                    viewModel.startIfNeeded()
                }
                .onOpenURL { url in
                    viewModel.handleIncomingURL(url)
                }
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            ShotReviewCommands(viewModel: viewModel)
        }

        // A real Settings window, opened by Shot Review > Settings… (⌘,) (M2).
        Settings {
            SettingsView(viewModel: viewModel)
                .tint(Brand.Colors.accent)
                .onAppear {
                    viewModel.startIfNeeded()
                }
        }
    }
}

// MARK: - Main Shell

struct ContentView: View {
    @Bindable var viewModel: AppViewModel
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(viewModel: viewModel)
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
        } detail: {
            ZStack(alignment: .top) {
                DetailRouterView(viewModel: viewModel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Brand.Colors.bg)

                if let error = viewModel.errorBanner {
                    ErrorBannerView(banner: error) {
                        viewModel.errorBanner = nil
                    }
                    .padding(Brand.Space.s16)
                }
            }
            .dropDestination(for: URL.self) { items, _ in
                viewModel.handleDroppedFileURLs(items)
            }
        }
        .frame(minWidth: 1080, minHeight: 660)
        .background {
            WindowReader { [viewModel] window in
                viewModel.plainKeyGate?.attach(to: window)
            }
        }
        .onAppear {
            viewModel.undoManager = undoManager
            viewModel.showMainWindow = { [openWindow] in
                openWindow(id: ShotReviewWindowID.main)
            }
        }
        .onChange(of: undoManager) { _, newValue in
            viewModel.undoManager = newValue
        }
        .onChange(of: viewModel.selection) { _, newSelection in
            viewModel.resetDraftComposer()
            if case .film(let id) = newSelection,
               let film = viewModel.films.first(where: { $0.id == id }) {
                viewModel.playerController.sync(film: film)
            } else {
                viewModel.playerController.pause()
            }
        }
        .confirmationDialog(
            removalTitle,
            isPresented: Binding(
                get: { viewModel.filmPendingRemoval != nil },
                set: { if !$0 { viewModel.filmPendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: viewModel.filmPendingRemoval
        ) { film in
            Button("Remove from Library", role: .destructive) {
                viewModel.filmPendingRemoval = nil
                viewModel.removeFilmFromLibrary(film)
            }
            Button("Cancel", role: .cancel) {
                viewModel.filmPendingRemoval = nil
            }
        } message: { film in
            if film.isVideo {
                Text("The video and its notes stay on disk. Open the video again to bring it back with its notes.")
            } else {
                Text("\(film.name).blend, its renders and its notes stay on disk. Open the .blend again to bring it back with its notes.")
            }
        }
    }

    private var removalTitle: String {
        if let film = viewModel.filmPendingRemoval {
            return "Remove \u{201C}\(film.name)\u{201D} from the library?"
        }
        return "Remove film from the library?"
    }
}

// MARK: - Sidebar

private struct SidebarView: View {
    @Bindable var viewModel: AppViewModel
    /// Version groups Duvan folded away (by the oldest version's id); groups start open.
    @State private var collapsedGroups: Set<UUID> = []

    private enum Item: Identifiable {
        case film(Film)
        case versions(name: String, films: [Film])

        var id: String {
            switch self {
            case .film(let film): film.id.uuidString
            case .versions(_, let films): "versions-" + films[0].id.uuidString
            }
        }
    }

    /// Films in library order; a group of linked video versions takes the place of its first member.
    private var sidebarItems: [Item] {
        let groups = VideoVersions.groups(viewModel.films).filter { $0.count > 1 }
        let groupByMember = Dictionary(
            groups.flatMap { group in group.map { ($0.id, group) } },
            uniquingKeysWith: { first, _ in first }
        )
        var placed: Set<UUID> = []
        var items: [Item] = []
        for film in viewModel.films {
            if let group = groupByMember[film.id] {
                guard placed.insert(group[0].id).inserted else { continue }
                items.append(.versions(name: VideoVersions.displayName(group), films: group))
            } else {
                items.append(.film(film))
            }
        }
        return items
    }

    private func expansionBinding(for id: UUID) -> Binding<Bool> {
        Binding(
            get: { !collapsedGroups.contains(id) },
            set: { open in
                if open { collapsedGroups.remove(id) } else { collapsedGroups.insert(id) }
            }
        )
    }

    private func subtitle(for film: Film) -> String {
        guard film.isVideo else {
            return film.shots.count == 1 ? "1 shot" : "\(film.shots.count) shots"
        }
        if film.video?.missing == true { return "Video · missing" }
        let mapped = film.shots.filter { $0.name != "Unmapped" && film.video?.map != nil }.count
        return mapped == 0 ? "Video" : (mapped == 1 ? "Video · 1 segment" : "Video · \(mapped) segments")
    }

    @ViewBuilder
    private func coverThumbnail(for film: Film) -> some View {
        if film.isVideo, let frames = film.video?.info.frameCount, frames > 0 {
            VideoFrameThumbnail(film: film, videoFrame: max(1, frames / 3), maxPixelSize: 120)
        } else {
            AsyncThumbnailImage(
                url: AppPaths.filmCoverThumbnailURL(for: film),
                maxPixelSize: 120,
                placeholderSymbol: "film"
            )
        }
    }

    @ViewBuilder
    private func filmRow(_ film: Film) -> some View {
        let openCount = viewModel.openNoteCount(for: film.id)
        let isClaudeWorking = viewModel.claudeState(for: film.id) == .working

        HStack(spacing: Brand.Space.s8) {
            coverThumbnail(for: film)
            .frame(width: 40, height: 24)
            .clipShape(BrandChrome.badgeShape())
            .overlay(
                BrandChrome.badgeShape()
                    .strokeBorder(Brand.Colors.line, lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Brand.Space.s4) {
                    Text(film.name)
                        .lineLimit(1)
                        .foregroundStyle(Brand.Colors.text)
                    if isClaudeWorking {
                        Circle()
                            .fill(Brand.Colors.accent)
                            .frame(width: 6, height: 6)
                            .help("Claude is working on this film")
                            .accessibilityLabel("Claude is working on this film")
                    }
                }
                Text(subtitle(for: film))
                    .font(.caption)
                    .foregroundStyle(Brand.Colors.text2)
            }
            Spacer()
            if openCount > 0 {
                Text("\(openCount)")
                    .font(Brand.Font.mono(11, weight: .medium))
                    .foregroundStyle(Brand.Colors.accent)
                    .padding(BrandChrome.Inset.badge)
                    .brandBadge(fill: Brand.Colors.accentSoft)
            }
        }
        .tag(SidebarDestination.film(film.id))
        .dropDestination(for: URL.self) { items, _ in
            viewModel.handleDroppedFileURLs(items, ontoFilmId: film.id)
        }
        .contextMenu {
            Button(film.isVideo ? "Reveal Video in Finder" : "Reveal in Finder", systemImage: "folder") {
                viewModel.revealPathInFinder(film.mainBlendPath)
            }
            Divider()
            // Leaves every file on disk; asks first (M6).
            Button("Remove from Library…", systemImage: "minus.circle") {
                viewModel.filmPendingRemoval = film
            }
        }
    }

    var body: some View {
        List(selection: $viewModel.selection) {
            Section("Films") {
                if viewModel.films.isEmpty {
                    Label("Library", systemImage: "film")
                        .tag(SidebarDestination.library)
                } else {
                    ForEach(sidebarItems) { item in
                        switch item {
                        case .film(let film):
                            filmRow(film)
                        case .versions(let name, let versions):
                            // Versions linked by `previous` sit under one name, oldest first.
                            DisclosureGroup(isExpanded: expansionBinding(for: versions[0].id)) {
                                ForEach(versions) { film in
                                    filmRow(film)
                                }
                            } label: {
                                Label(name, systemImage: "film.stack")
                                    .lineLimit(1)
                                    .foregroundStyle(Brand.Colors.text)
                                    .help(name)
                            }
                        }
                    }
                }
            }

            Section {
                Label("Renders", systemImage: "rectangle.stack")
                    .badge(viewModel.activeAndQueuedJobCount)
                    .tag(SidebarDestination.renders)
            }
        }
        .listStyle(.sidebar)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    viewModel.openFilmPanel()
                } label: {
                    Label("Open Film…", systemImage: "plus")
                }
                .help("Open a .blend film or an exported film video (⌘O)")
            }
        }
    }
}

// MARK: - Detail Router

private struct DetailRouterView: View {
    @Bindable var viewModel: AppViewModel

    var body: some View {
        switch viewModel.selection ?? .library {
        case .film(let id):
            if let film = viewModel.films.first(where: { $0.id == id }) {
                FilmDetailView(film: film, viewModel: viewModel)
            } else {
                EmptyLibraryView(
                    isBusy: viewModel.isBusy,
                    busyMessage: viewModel.busyMessage,
                    onOpenFilm: { viewModel.openFilmPanel() },
                    onDropURLs: { viewModel.handleDroppedFileURLs($0) }
                )
                .navigationTitle(ShotReviewInfo.appName)
            }
        case .library:
            EmptyLibraryView(
                isBusy: viewModel.isBusy,
                busyMessage: viewModel.busyMessage,
                onOpenFilm: { viewModel.openFilmPanel() },
                onDropURLs: { viewModel.handleDroppedFileURLs($0) }
            )
            .navigationTitle(ShotReviewInfo.appName)
        case .renders:
            RendersView(
                jobs: viewModel.jobs,
                films: viewModel.films,
                waitingOnFinalDescription: viewModel.waitingOnFinalDescription,
                onPauseJob: { viewModel.pauseJob(id: $0) },
                onResumeJob: { viewModel.resumeJob(id: $0) },
                onCancelJob: { viewModel.cancelJob(id: $0) },
                onRevealJobOutput: { viewModel.revealJobOutput($0) },
                onRevealPath: { viewModel.revealPathInFinder($0) },
                onAssembleFilm: { viewModel.assembleFinalFilm(for: $0) }
            )
            .navigationTitle("Renders")
        }
    }
}

// MARK: - Film Detail View (Player + Drawing Canvas + Shot Strip + Notes Panel)

private struct FilmDetailView: View {
    let film: Film
    @Bindable var viewModel: AppViewModel
    @State private var isMainBlendMissing = false

    private var dirtyPreviewCount: Int {
        film.enabledShots.filter(\.needsPreview).count
    }

    /// Own notes plus, on a newer video version, the ones carried over from the previous version.
    private var displayedNotes: [Note] {
        viewModel.displayNotes(for: film.id)
    }

    /// "from v1" for the carried-over notes, by note id.
    private var carriedBadges: [UUID: CarriedNoteBadge] {
        viewModel.carriedNotesById(for: film.id).mapValues { carried in
            CarriedNoteBadge(
                fromLabel: carried.fromLabel,
                ownerFilm: viewModel.films.first { $0.id == carried.ownerFilmId }
            )
        }
    }

    private var filmChannel: ChannelState {
        viewModel.channel(for: film.id)
    }

    private var filmClaudeState: ClaudeConnectionState {
        viewModel.claudeState(for: film.id)
    }

    private var playbackModeBinding: Binding<PlaybackMode> {
        Binding(
            get: { viewModel.playerController.playbackMode },
            set: { newMode in
                viewModel.playerController.sync(film: film, mode: newMode)
            }
        )
    }

    private var shotCountSubtitle: String {
        if film.isVideo, let info = film.video?.info {
            return "Video · \(info.frameCount) frames · \(film.frameRate.displayLabel)"
        }
        let count = film.enabledShots.count
        return count == 1 ? "1 shot" : "\(count) shots"
    }

    /// A video renders nothing in Shot Review: its menu only reveals the file or removes it.
    private var videoOptionsMenu: some View {
        Menu {
            Button {
                viewModel.revealPathInFinder(film.mainBlendPath)
            } label: {
                Label("Reveal Video in Finder", systemImage: "folder")
            }

            Divider()

            Button {
                viewModel.filmPendingRemoval = film
            } label: {
                Label("Remove from Library…", systemImage: "minus.circle")
            }
        } label: {
            Label("Video Options", systemImage: "ellipsis")
        }
        .help("Video options")
        .accessibilityLabel("Video options")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s16) {
            if film.isVideo {
                VideoStatusBanners(
                    film: film,
                    isMissing: isMainBlendMissing,
                    onLocate: { viewModel.relinkFilmPanel(for: film) }
                )
            } else if isMainBlendMissing {
                MissingBlendBannerView(
                    path: film.mainBlendPath,
                    onRelink: {
                        viewModel.relinkFilmPanel(for: film)
                    }
                )
            }

            if !film.pendingSharedDatablocks.isEmpty {
                SharedDatablocksBannerView(
                    datablocks: film.pendingSharedDatablocks,
                    onRerenderAllShots: {
                        viewModel.rerenderAllShots(for: film.id)
                    },
                    onDismiss: {
                        viewModel.dismissSharedDatablocks(for: film.id)
                    }
                )
            }

            // Main Workspace: Player + Shot Strip on left, Notes Inspector on right
            HStack(alignment: .top, spacing: Brand.Space.s16) {
                VStack(alignment: .leading, spacing: Brand.Space.s12) {
                    PlayerAndCanvasView(
                        film: film,
                        playerController: viewModel.playerController,
                        notes: displayedNotes,
                        selectedNoteId: viewModel.selectedNoteId,
                        activeTool: $viewModel.activeDrawingTool,
                        activeColor: $viewModel.activeDrawingColor,
                        draftShapes: viewModel.draftShapes,
                        draftNoteText: $viewModel.draftNoteText,
                        draftRangeEnd: $viewModel.draftRangeEnd,
                        noteFieldFocusTrigger: viewModel.noteFieldFocusTrigger,
                        activeJobForFilm: viewModel.activeJob(for: film.id),
                        waitingOnFinalDescription: viewModel.waitingOnFinalDescription,
                        onPauseFinal: {
                            viewModel.pauseRunningFinal()
                        },
                        onRenderPreviews: {
                            viewModel.queuePreviews(for: film.id)
                        },
                        onAddDraftNote: {
                            viewModel.addDraftNote()
                        },
                        onSelectNote: { note in
                            viewModel.selectAndJumpToNote(note)
                        },
                        onCommitShape: { shape in
                            viewModel.addDraftShape(shape)
                        },
                        onUndoShape: {
                            viewModel.undoLastDraftShape()
                        },
                        onClearShapes: {
                            viewModel.clearDraftDrawing()
                        }
                    )

                    ShotStripView(
                        film: film,
                        playerController: viewModel.playerController,
                        jobs: viewModel.jobs,
                        onSelectShot: { shot in
                            viewModel.playerController.jumpToShot(shot.id)
                        },
                        onRerenderPreview: { shot in
                            viewModel.queuePreviews(for: film.id, shotIds: [shot.id])
                        },
                        onRenderFinal: { shot in
                            viewModel.queueFinals(for: film.id, shotIds: [shot.id])
                        },
                        onMarkChanged: { shot in
                            viewModel.markShotChanged(filmId: film.id, shot: shot)
                        },
                        onRenameShot: { shot, newName in
                            viewModel.renameShot(filmId: film.id, shot: shot, newName: newName)
                        },
                        onSplitShot: { shot, frame in
                            viewModel.splitShot(filmId: film.id, shot: shot, atFrame: frame)
                        },
                        onToggleEnabled: { shot in
                            viewModel.toggleShotEnabled(filmId: film.id, shot: shot)
                        },
                        onRevealFrames: { shot in
                            if film.isVideo {
                                viewModel.revealPathInFinder(film.mainBlendPath)
                            } else {
                                viewModel.revealShotFrames(film: film, shot: shot)
                            }
                        }
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                NotesPanelView(
                    film: film,
                    notes: displayedNotes,
                    carried: carriedBadges,
                    pendingSendCount: viewModel.pendingSendCount(for: film.id),
                    channel: filmChannel,
                    selectedNoteId: viewModel.selectedNoteId,
                    copiedFeedback: viewModel.copiedMessageFeedback,
                    onSelectNote: { note in
                        viewModel.selectAndJumpToNote(note)
                    },
                    onDeleteNote: { note in
                        viewModel.deleteNote(filmId: film.id, noteId: note.id)
                    },
                    onApproveNote: { note in
                        viewModel.approveNote(filmId: film.id, noteId: note.id)
                    },
                    onReopenNote: { note, reply in
                        viewModel.reopenNote(filmId: film.id, noteId: note.id, reply: reply)
                    },
                    onConfirmImported: { note in
                        viewModel.confirmImportedNotes(filmId: film.id, noteId: note?.id)
                    },
                    onAnswerQuestion: { question, optionIds in
                        viewModel.answerQuestion(filmId: film.id, questionId: question.id, selectedOptionIds: optionIds)
                    },
                    onSendToClaude: {
                        viewModel.sendNotes(for: film.id)
                    },
                    onCopyAsMessage: {
                        viewModel.copyNotesAsMessage(for: film)
                    },
                    onCheckFixes: {
                        viewModel.showingCheckFixesSheet = true
                    }
                )
                .frame(width: 320)
                .frame(maxHeight: .infinity)
            }
        }
        .padding(Brand.Space.s24)
        // The film's controls live in the window toolbar (M3): the title bar shows the film name,
        // and items that don't fit a narrow window move into the toolbar's overflow menu.
        .navigationTitle(film.name)
        .navigationSubtitle(shotCountSubtitle)
        .toolbar {
            // A video has no Preview and Final renders: the switch is hidden, not greyed.
            if !film.isVideo {
                ToolbarItem(placement: .principal) {
                    Picker("Playback Mode", selection: playbackModeBinding) {
                        ForEach(PlaybackMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .help("Switch between Preview and Final shot movies")
                }
            }

            ToolbarItem(placement: .navigation) {
                ClaudeStatePillView(state: filmClaudeState) {
                    viewModel.showingClaudeConnectSheet = true
                }
            }
            .sharedBackgroundVisibility(.hidden)

            if viewModel.isBusy, let busyMessage = viewModel.busyMessage {
                ToolbarItem(placement: .primaryAction) {
                    HStack(spacing: Brand.Space.s8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(busyMessage)
                            .font(.callout)
                            .foregroundStyle(Brand.Colors.text2)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                }
                .sharedBackgroundVisibility(.hidden)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                if film.isVideo {
                    videoOptionsMenu
                } else {
                    if dirtyPreviewCount > 0 {
                        Button {
                            viewModel.queuePreviews(for: film.id)
                        } label: {
                            Label("Render Previews (\(dirtyPreviewCount))", systemImage: "play.square.stack")
                                .labelStyle(.titleAndIcon)
                        }
                        .help(dirtyPreviewCount == 1
                            ? "Render a preview of the 1 shot that changed"
                            : "Render previews of the \(dirtyPreviewCount) shots that changed")
                        .disabled(viewModel.isBusy)
                    }

                    Button {
                        viewModel.showingRenderFinalSheet = true
                    } label: {
                        Label("Render Final…", systemImage: "film.stack")
                            .labelStyle(.titleAndIcon)
                    }
                    .help("Render final ProRes shots (⇧⌘R)")
                    .disabled(viewModel.isBusy || film.enabledShots.isEmpty)

                    Menu {
                        Button {
                            viewModel.addExtraBlendPanel(for: film)
                        } label: {
                            Label("Add Extra .blend…", systemImage: "plus.rectangle.on.folder")
                        }

                        Button {
                            viewModel.redetectShots(for: film.id)
                        } label: {
                            Label("Re-detect Shots", systemImage: "arrow.triangle.2.circlepath")
                        }

                        Divider()

                        Button {
                            viewModel.queuePreviews(for: film.id, shotIds: film.enabledShots.map(\.id))
                        } label: {
                            Label("Re-render All Previews", systemImage: "arrow.clockwise")
                        }

                        Divider()

                        Button {
                            viewModel.assembleFinalFilm(for: film.id)
                        } label: {
                            Label("Assemble Final Film (ProRes)", systemImage: "film.stack")
                        }
                        .disabled(!film.canAssembleFinal || viewModel.isBusy)

                        Button {
                            viewModel.revealRendersFolder(for: film)
                        } label: {
                            Label("Reveal Renders Folder", systemImage: "folder")
                        }

                        Divider()

                        Button {
                            viewModel.filmPendingRemoval = film
                        } label: {
                            Label("Remove from Library…", systemImage: "minus.circle")
                        }
                    } label: {
                        Label("Film Options", systemImage: "ellipsis")
                    }
                    .help("Film options")
                    .accessibilityLabel("Film options")
                }
            }
        }
        .task(id: film.mainBlendPath) {
            // Re-check every few seconds so the banner follows a drive being unplugged or reconnected,
            // without touching the disk on every redraw.
            let path = film.mainBlendPath
            let filmId = film.id
            var wasMissing: Bool?
            while !Task.isCancelled {
                let missing = await Task.detached(priority: .utility) {
                    !FileManager.default.fileExists(atPath: path)
                }.value
                if missing != isMainBlendMissing {
                    isMainBlendMissing = missing
                }
                // A video loaded while its drive was unplugged has no shots or notes yet: once its file
                // is there (on first look or when the drive comes back), reload it.
                if !missing, wasMissing != false {
                    viewModel.reloadVideoIfBack(filmId: filmId)
                }
                wasMissing = missing
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .onAppear {
            viewModel.playerController.sync(film: film)
        }
        .sheet(isPresented: $viewModel.showingRenderFinalSheet) {
            RenderFinalSheetView(
                film: film,
                onCancel: { viewModel.showingRenderFinalSheet = false },
                onConfirm: { renderAll, customRendersFolder, renderWithUserAddons in
                    viewModel.showingRenderFinalSheet = false
                    viewModel.confirmFinalRender(
                        for: film.id,
                        all: renderAll,
                        customRendersFolder: customRendersFolder,
                        renderWithUserAddons: renderWithUserAddons
                    )
                }
            )
        }
        .sheet(isPresented: $viewModel.showingClaudeConnectSheet) {
            ClaudeConnectSheet(
                film: film,
                state: filmClaudeState,
                onDismiss: { viewModel.showingClaudeConnectSheet = false }
            )
        }
        .sheet(isPresented: $viewModel.showingCheckFixesSheet) {
            CheckFixesView(
                film: film,
                fixedNotes: viewModel.fixedNotes(for: film.id),
                activeJobs: viewModel.jobs,
                onApprove: { note in
                    viewModel.approveNote(filmId: film.id, noteId: note.id)
                },
                onReopen: { note, reply in
                    viewModel.reopenNote(filmId: film.id, noteId: note.id, reply: reply)
                },
                onRenderPreview: { shotId in
                    viewModel.renderPreviewForShot(filmId: film.id, shotId: shotId)
                },
                onJumpToNote: { note in
                    viewModel.selectAndJumpToNote(note)
                },
                videoPictures: film.isVideo ? { [viewModel, film] note in
                    try await viewModel.videoFixPictures(note: note, film: film)
                } : nil,
                onDismiss: { viewModel.showingCheckFixesSheet = false }
            )
        }
    }
}

// MARK: - Missing Film Relink Banner

private struct MissingBlendBannerView: View {
    let path: String
    let onRelink: () -> Void

    var body: some View {
        HStack(spacing: Brand.Space.s12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(BrandChrome.Status.destructive)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Can't find this film's .blend file")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Brand.Colors.text)
                Text("It was moved, renamed or is on a drive that isn't connected. Relink it to keep working; notes and renders are kept.")
                    .font(.caption)
                    .foregroundStyle(Brand.Colors.text2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(path)
                    .font(Brand.Font.mono(11))
                    .foregroundStyle(Brand.Colors.text2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Button("Relink…", action: onRelink)
                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                .controlSize(.small)
        }
        .padding(.horizontal, Brand.Space.s12)
        .padding(.vertical, Brand.Space.s8)
        .brandPanel(fill: Brand.Colors.raised)
    }
}

// MARK: - Empty Library State & Error Banner

struct EmptyLibraryView: View {
    let isBusy: Bool
    let busyMessage: String?
    let onOpenFilm: () -> Void
    let onDropURLs: ([URL]) -> Bool

    @State private var isDropTargeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: Brand.Space.s16) {
            if isBusy {
                ProgressView()
                    .controlSize(.large)
                if let busyMessage {
                    Text(busyMessage)
                        .font(.body)
                        .foregroundStyle(Brand.Colors.text2)
                }
            } else {
                Image(systemName: "film.stack")
                    .font(.system(size: 40, weight: .regular))
                    .foregroundStyle(isDropTargeted ? Brand.Colors.accent : Brand.Colors.text2)
                    .accessibilityHidden(true)

                Text("No films yet")
                    .font(.headline)
                    .foregroundStyle(Brand.Colors.text)

                Text("Drop a Blender .blend file or an exported film video here, or open one (⌘O), to watch it and leave notes for Claude.")
                    .font(.body)
                    .foregroundStyle(Brand.Colors.text2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)

                Button("Open Film…", action: onOpenFilm)
                    .buttonStyle(BrandGlassPrimaryButtonStyle())
                    .padding(.top, Brand.Space.s4)
            }
        }
        .padding(Brand.Space.s32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if isDropTargeted {
                BrandChrome.panelShape()
                    .strokeBorder(Brand.Colors.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(Brand.Space.s24)
            }
        }
        .animation(BrandMotion.panel(reduceMotion: reduceMotion), value: isDropTargeted)
        .dropDestination(for: URL.self) { items, _ in
            onDropURLs(items)
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
    }
}

private struct ErrorBannerView: View {
    let banner: AppErrorBanner
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Brand.Space.s12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(BrandChrome.Status.destructive)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Brand.Space.s4) {
                Text(banner.message)
                    .font(.callout)
                    .foregroundStyle(Brand.Colors.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = banner.detail, !detail.isEmpty {
                    // The system's own error, for when Duvan or Claude need to dig in.
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Brand.Colors.text2)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .textSelection(.enabled)
                        .help(detail)
                }
            }
            Spacer(minLength: 0)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(BrandCircleIconButtonStyle(size: 24))
            .help("Dismiss this message")
            .accessibilityLabel("Dismiss error message")
        }
        .accessibilityElement(children: .contain)
        .padding(.horizontal, Brand.Space.s16)
        .padding(.vertical, Brand.Space.s12)
        .brandPanel(fill: Brand.Colors.raised)
    }
}
