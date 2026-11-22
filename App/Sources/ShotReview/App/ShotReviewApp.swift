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
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Film…") {
                    viewModel.openFilmPanel()
                }
                .keyboardShortcut("o", modifiers: .command)
            }
        }
    }
}

// MARK: - Main Shell

struct ContentView: View {
    @Bindable var viewModel: AppViewModel
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(viewModel: viewModel)
                .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 310)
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
        .frame(minWidth: 920, minHeight: 580)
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
                            Image(systemName: "film")
                                .foregroundStyle(Brand.Colors.text2)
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
    let viewModel: AppViewModel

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
            PlaceholderSectionView(
                symbol: "rectangle.stack",
                message: "No renders queued yet."
            )
        case .settings:
            SettingsOverviewView(viewModel: viewModel)
        }
    }
}

// MARK: - Film Detail View (M1 Shots + Metadata)

private struct FilmDetailView: View {
    let film: Film
    let viewModel: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s16) {
            // Header
            HStack(alignment: .center, spacing: Brand.Space.s12) {
                VStack(alignment: .leading, spacing: Brand.Space.s4) {
                    Text(film.name)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Brand.Colors.text)

                    HStack(spacing: Brand.Space.s8) {
                        Text(film.frameRate.displayLabel)
                            .font(Brand.Font.mono(12))
                            .foregroundStyle(Brand.Colors.accent)
                            .padding(.horizontal, Brand.Space.s8)
                            .padding(.vertical, Brand.Space.s4)
                            .brandBadge(fill: Brand.Colors.accentSoft)

                        Text(film.resolution.displayLabel)
                            .font(Brand.Font.mono(12))
                            .foregroundStyle(Brand.Colors.text2)
                            .padding(.horizontal, Brand.Space.s8)
                            .padding(.vertical, Brand.Space.s4)
                            .brandBadge()

                        Text("\(film.totalFrames) frames · \(film.frameRate.smpteTimecode(forFrameIndex: film.totalFrames))")
                            .font(Brand.Font.mono(12))
                            .foregroundStyle(Brand.Colors.text2)
                            .padding(.horizontal, Brand.Space.s8)
                            .padding(.vertical, Brand.Space.s4)
                            .brandBadge()
                    }
                }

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

                Button("Add .blend…") {
                    viewModel.addExtraBlendPanel(for: film)
                }
                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                .disabled(viewModel.isBusy)

                Button("Re-detect Shots") {
                    viewModel.redetectShots(for: film.id)
                }
                .buttonStyle(BrandGlassPrimaryButtonStyle())
                .disabled(viewModel.isBusy)
            }

            // Shot List Panel
            VStack(alignment: .leading, spacing: Brand.Space.s12) {
                HStack {
                    Text("Detected Shots")
                        .font(.headline)
                        .foregroundStyle(Brand.Colors.text)
                    Spacer()
                    Text("\(film.enabledShots.count) of \(film.shots.count) enabled")
                        .font(.callout)
                        .foregroundStyle(Brand.Colors.text2)
                }

                if film.shots.isEmpty {
                    Text("No shots detected yet.")
                        .font(.body)
                        .foregroundStyle(Brand.Colors.text2)
                        .frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    ScrollView {
                        LazyVStack(spacing: Brand.Space.s8) {
                            ForEach(film.shots.sorted(by: { $0.order < $1.order })) { shot in
                                ShotRowView(
                                    shot: shot,
                                    onToggleEnabled: {
                                        viewModel.toggleShotEnabled(filmId: film.id, shot: shot)
                                    }
                                )
                            }
                        }
                    }
                }
            }
            .padding(Brand.Space.s16)
            .brandPanel()

            Spacer(minLength: 0)
        }
        .padding(Brand.Space.s24)
    }
}

private struct ShotRowView: View {
    let shot: Shot
    let onToggleEnabled: () -> Void

    var body: some View {
        HStack(spacing: Brand.Space.s12) {
            Button(action: onToggleEnabled) {
                Image(systemName: shot.enabled ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(shot.enabled ? Brand.Colors.accent : Brand.Colors.text3)
            }
            .buttonStyle(.plain)
            .help(shot.enabled ? "Disable shot" : "Enable shot")

            Text(String(format: "%02d", shot.order + 1))
                .font(Brand.Font.mono(12))
                .foregroundStyle(Brand.Colors.text3)
                .frame(width: 24, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text(shot.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(shot.enabled ? Brand.Colors.text : Brand.Colors.text3)
                HStack(spacing: Brand.Space.s8) {
                    Label(shot.scene, systemImage: "film.stack")
                    if let camera = shot.camera {
                        Label(camera, systemImage: "camera")
                    }
                    Text(shot.blendFile)
                        .foregroundStyle(Brand.Colors.text3)
                }
                .font(.caption)
                .foregroundStyle(Brand.Colors.text2)
            }

            Spacer()

            Text("f \(shot.frameStart)–\(shot.frameEnd) · \(shot.frameCount)f")
                .font(Brand.Font.mono(12))
                .foregroundStyle(Brand.Colors.text2)
                .padding(.horizontal, Brand.Space.s8)
                .padding(.vertical, Brand.Space.s4)
                .brandBadge()

            HStack(spacing: 6) {
                Circle()
                    .fill(shot.dirtyPreview ? Brand.Colors.accent : Color.green)
                    .frame(width: 7, height: 7)
                Text(shot.dirtyPreview ? "Needs preview" : "Ready")
                    .font(.caption)
                    .foregroundStyle(Brand.Colors.text2)
            }
            .frame(width: 104, alignment: .trailing)
        }
        .padding(.horizontal, Brand.Space.s12)
        .padding(.vertical, Brand.Space.s8)
        .brandField()
    }
}

// MARK: - Settings Overview (M1)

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

private struct PlaceholderSectionView: View {
    let symbol: String
    let message: String

    var body: some View {
        VStack(spacing: Brand.Space.s12) {
            Image(systemName: symbol)
                .font(.system(size: 32, weight: .regular))
                .foregroundStyle(Brand.Colors.text3)
                .accessibilityHidden(true)
            Text(message)
                .font(.body)
                .foregroundStyle(Brand.Colors.text2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
