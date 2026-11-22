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
        WindowGroup(ShotReviewInfo.appName) {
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
            CommandGroup(replacing: .newItem) {
                Button("Open Film…") {
                    viewModel.openFilmPanel()
                }
                .keyboardShortcut("o", modifiers: .command)
            }

            CommandMenu("Playback") {
                Button(viewModel.playerController.isPlaying ? "Pause" : "Play") {
                    guard !isEditingTextField() else { return }
                    viewModel.playerController.togglePlayPause()
                }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(viewModel.selectedFilm == nil)

                Divider()

                Button("Step Back 1 Frame") {
                    guard !isEditingTextField() else { return }
                    viewModel.playerController.stepFrames(-1)
                }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(viewModel.selectedFilm == nil)

                Button("Step Forward 1 Frame") {
                    guard !isEditingTextField() else { return }
                    viewModel.playerController.stepFrames(1)
                }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(viewModel.selectedFilm == nil)

                Button("Step Back 10 Frames") {
                    guard !isEditingTextField() else { return }
                    viewModel.playerController.stepFrames(-10)
                }
                .keyboardShortcut(.leftArrow, modifiers: .shift)
                .disabled(viewModel.selectedFilm == nil)

                Button("Step Forward 10 Frames") {
                    guard !isEditingTextField() else { return }
                    viewModel.playerController.stepFrames(10)
                }
                .keyboardShortcut(.rightArrow, modifiers: .shift)
                .disabled(viewModel.selectedFilm == nil)

                Divider()

                Button("Previous Shot") {
                    guard !isEditingTextField() else { return }
                    viewModel.playerController.jumpToPreviousShot()
                }
                .keyboardShortcut(.upArrow, modifiers: [])
                .disabled(viewModel.selectedFilm == nil)

                Button("Next Shot") {
                    guard !isEditingTextField() else { return }
                    viewModel.playerController.jumpToNextShot()
                }
                .keyboardShortcut(.downArrow, modifiers: [])
                .disabled(viewModel.selectedFilm == nil)

                Divider()

                Button("Re-render Current Shot Preview") {
                    viewModel.queuePreviewForCurrentShot()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(viewModel.selectedFilm == nil)

                Button("Render Final…") {
                    viewModel.showingRenderFinalSheet = true
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(viewModel.selectedFilm == nil)
            }
        }
    }

    @MainActor
    private func isEditingTextField() -> Bool {
        NSApp.keyWindow?.firstResponder is NSTextView
    }
}

// MARK: - Main Shell

struct ContentView: View {
    @Bindable var viewModel: AppViewModel
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(viewModel: viewModel)
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
        } detail: {
            ZStack(alignment: .top) {
                DetailRouterView(viewModel: viewModel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Brand.Colors.bg)

                if let error = viewModel.errorMessage {
                    ErrorBannerView(message: error) {
                        viewModel.errorMessage = nil
                    }
                    .padding(Brand.Space.s16)
                }
            }
            .dropDestination(for: URL.self) { items, _ in
                viewModel.handleDroppedFileURLs(items)
            }
        }
        .frame(minWidth: 960, minHeight: 620)
        .onChange(of: viewModel.selection) { _, newSelection in
            if case .film(let id) = newSelection,
               let film = viewModel.films.first(where: { $0.id == id }) {
                viewModel.playerController.sync(film: film)
            } else {
                viewModel.playerController.pause()
            }
        }
    }
}

// MARK: - Sidebar

private struct SidebarView: View {
    @Bindable var viewModel: AppViewModel

    var body: some View {
        List(selection: $viewModel.selection) {
            Section("Films") {
                if viewModel.films.isEmpty {
                    Label("Library", systemImage: "film")
                        .tag(SidebarDestination.library)
                } else {
                    ForEach(viewModel.films) { film in
                        HStack(spacing: Brand.Space.s8) {
                            AsyncThumbnailImage(
                                url: AppPaths.filmCoverThumbnailURL(for: film),
                                maxPixelSize: 120,
                                placeholderSymbol: "film"
                            )
                            .frame(width: 40, height: 24)
                            .clipShape(BrandChrome.badgeShape())
                            .overlay(
                                BrandChrome.badgeShape()
                                    .strokeBorder(Brand.Colors.line, lineWidth: 1)
                            )

                            VStack(alignment: .leading, spacing: 2) {
                                Text(film.name)
                                    .lineLimit(1)
                                    .foregroundStyle(Brand.Colors.text)
                                Text("\(film.shots.count) shots")
                                    .font(.caption)
                                    .foregroundStyle(Brand.Colors.text2)
                            }
                            Spacer()
                        }
                        .tag(SidebarDestination.film(film.id))
                        .dropDestination(for: URL.self) { items, _ in
                            viewModel.handleDroppedFileURLs(items, ontoFilmId: film.id)
                        }
                    }
                }
            }

            Section {
                Label("Renders", systemImage: "rectangle.stack")
                    .badge(viewModel.activeAndQueuedJobCount)
                    .tag(SidebarDestination.renders)
                Label("Settings", systemImage: "gearshape")
                    .tag(SidebarDestination.settings)
            }
        }
        .listStyle(.sidebar)
        .navigationTitle(ShotReviewInfo.appName)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    viewModel.openFilmPanel()
                } label: {
                    Label("Open Film…", systemImage: "plus")
                }
                .help("Open a .blend film (⌘O)")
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
            }
        case .library:
            EmptyLibraryView(
                isBusy: viewModel.isBusy,
                busyMessage: viewModel.busyMessage,
                onOpenFilm: { viewModel.openFilmPanel() },
                onDropURLs: { viewModel.handleDroppedFileURLs($0) }
            )
        case .renders:
            RendersView(
                jobs: viewModel.jobs,
                films: viewModel.films,
                waitingOnFinalDescription: viewModel.waitingOnFinalDescription,
                onPauseJob: { viewModel.pauseJob(id: $0) },
                onResumeJob: { viewModel.resumeJob(id: $0) },
                onCancelJob: { viewModel.cancelJob(id: $0) },
                onRevealJobOutput: { viewModel.revealJobOutput($0) }
            )
        case .settings:
            SettingsOverviewView(viewModel: viewModel)
        }
    }
}

// MARK: - Film Detail View (M2 Player + Shot Strip)

private struct FilmDetailView: View {
    let film: Film
    @Bindable var viewModel: AppViewModel

    private var dirtyPreviewCount: Int {
        film.enabledShots.filter { $0.dirtyPreview || $0.previewRev == nil }.count
    }

    private var dirtyFinalCount: Int {
        film.enabledShots.filter { $0.dirtyFinal || $0.finalRev == nil }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s16) {
            // Film Toolbar Header
            HStack(alignment: .center, spacing: Brand.Space.s12) {
                Text(film.name)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Brand.Colors.text)
                    .lineLimit(1)

                Picker(
                    "Playback Mode",
                    selection: Binding(
                        get: { viewModel.playerController.playbackMode },
                        set: { newMode in
                            viewModel.playerController.sync(film: film, mode: newMode)
                        }
                    )
                ) {
                    ForEach(PlaybackMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 156)
                .help("Switch between Preview and Final shot movies")

                Spacer()

                if viewModel.isBusy, let busyMessage = viewModel.busyMessage {
                    HStack(spacing: Brand.Space.s8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(busyMessage)
                            .font(.callout)
                            .foregroundStyle(Brand.Colors.text2)
                    }
                }

                Button {
                    viewModel.queuePreviews(for: film.id)
                } label: {
                    Label(
                        dirtyPreviewCount > 0 ? "Render Previews (\(dirtyPreviewCount))" : "Previews Up to Date",
                        systemImage: "play.square.stack"
                    )
                }
                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                .disabled(viewModel.isBusy || dirtyPreviewCount == 0)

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
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .frame(width: 30, height: 30)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Brand.Colors.raised))
                .overlay(Circle().strokeBorder(Brand.Colors.line, lineWidth: 1))
                .help("Film options")

                Button("Render Final…") {
                    viewModel.showingRenderFinalSheet = true
                }
                .buttonStyle(BrandGlassPrimaryButtonStyle())
                .disabled(viewModel.isBusy || film.enabledShots.isEmpty)
            }

            // Frame-Accurate Player + Transport + Scrubber
            PlayerAndCanvasView(
                film: film,
                playerController: viewModel.playerController,
                activeJobForFilm: viewModel.activeJob(for: film.id),
                waitingOnFinalDescription: viewModel.waitingOnFinalDescription,
                onPauseFinal: {
                    viewModel.pauseRunningFinal()
                },
                onRenderPreviews: {
                    viewModel.queuePreviews(for: film.id)
                }
            )

            // Horizontal Shot Strip
            ShotStripView(
                film: film,
                activeShotId: viewModel.playerController.currentShotId,
                currentLocation: viewModel.playerController.currentLocation,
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
                    viewModel.revealShotFrames(film: film, shot: shot)
                }
            )
        }
        .padding(Brand.Space.s24)
        .onAppear {
            viewModel.playerController.sync(film: film)
        }
        .sheet(isPresented: $viewModel.showingRenderFinalSheet) {
            RenderFinalConfirmationSheet(
                film: film,
                dirtyCount: dirtyFinalCount,
                enabledCount: film.enabledShots.count,
                onCancel: { viewModel.showingRenderFinalSheet = false },
                onRenderChanged: {
                    viewModel.showingRenderFinalSheet = false
                    viewModel.queueFinals(for: film.id, all: false)
                },
                onRenderAll: {
                    viewModel.showingRenderFinalSheet = false
                    viewModel.queueFinals(for: film.id, all: true)
                }
            )
        }
    }
}

// MARK: - Render Final Confirmation Sheet

private struct RenderFinalConfirmationSheet: View {
    let film: Film
    let dirtyCount: Int
    let enabledCount: Int
    let onCancel: () -> Void
    let onRenderChanged: () -> Void
    let onRenderAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s16) {
            Text("Render Final — \(film.name)")
                .font(.headline)
                .foregroundStyle(Brand.Colors.text)

            Text(
                dirtyCount > 0
                    ? "\(dirtyCount) of \(enabledCount) enabled shot(s) changed or have no final render yet. Finals run one at a time in the background using the file's full-quality render settings."
                    : "All \(enabledCount) enabled shots already have up-to-date final renders. You can re-render all shots if needed."
            )
            .font(.callout)
            .foregroundStyle(Brand.Colors.text2)

            HStack {
                Button("Cancel", action: onCancel)
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)

                Spacer()

                Button("Render All (\(enabledCount))", action: onRenderAll)
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                    .disabled(enabledCount == 0)

                if dirtyCount > 0 {
                    Button("Render Changed (\(dirtyCount))", action: onRenderChanged)
                        .buttonStyle(BrandGlassPrimaryButtonStyle())
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(Brand.Space.s24)
        .frame(width: 440)
        .background(Brand.Colors.surface)
    }
}

// MARK: - Settings Overview

private struct SettingsOverviewView: View {
    let viewModel: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s16) {
            Text("Settings")
                .font(.title2.weight(.semibold))
                .foregroundStyle(Brand.Colors.text)

            VStack(alignment: .leading, spacing: Brand.Space.s12) {
                HStack {
                    Text("Local Hub")
                        .font(.headline)
                        .foregroundStyle(Brand.Colors.text)
                    Spacer()
                    if let discovery = viewModel.hubDiscovery {
                        Text("127.0.0.1:\(discovery.port)")
                            .font(Brand.Font.mono(12))
                            .foregroundStyle(Brand.Colors.accent)
                            .padding(.horizontal, Brand.Space.s8)
                            .padding(.vertical, Brand.Space.s4)
                            .brandBadge(fill: Brand.Colors.accentSoft)
                    } else {
                        Text("Starting…")
                            .font(.caption)
                            .foregroundStyle(Brand.Colors.text3)
                    }
                }

                Divider()
                    .overlay(Brand.Colors.line)

                VStack(alignment: .leading, spacing: Brand.Space.s4) {
                    Text("Blender Executable")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Brand.Colors.text2)
                    Text(viewModel.settings.blenderPath)
                        .font(Brand.Font.mono(12))
                        .foregroundStyle(Brand.Colors.text)
                        .padding(Brand.Space.s8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .brandField()
                }
            }
            .padding(Brand.Space.s16)
            .brandPanel()

            Spacer()
        }
        .padding(Brand.Space.s24)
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

                Text("Drop a .blend here or press ⌘O")
                    .font(.body)
                    .foregroundStyle(Brand.Colors.text2)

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
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: Brand.Space.s12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.red)
            Text(message)
                .font(.callout)
                .foregroundStyle(Brand.Colors.text)
                .lineLimit(3)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(BrandCircleIconButtonStyle(size: 24))
        }
        .padding(.horizontal, Brand.Space.s16)
        .padding(.vertical, Brand.Space.s12)
        .brandPanel(fill: Brand.Colors.raised)
    }
}
