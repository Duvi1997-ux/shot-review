import AppKit
import Observation
import ShotReviewCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - App Delegate

@MainActor
final class ShotReviewAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        // URL scheme (shotreview://) and .blend file opens are wired to the hub/library in M1.
        _ = urls
    }
}

// MARK: - Navigation & Shell State

enum SidebarItem: Hashable {
    case films
    case renders
    case settings
}

@MainActor
@Observable
final class AppShellState {
    var selection: SidebarItem? = .films
    var pendingBlendURL: URL?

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
            pendingBlendURL = url
            selection = .films
        }
    }

    func handleDroppedFileURLs(_ urls: [URL]) -> Bool {
        guard let blendURL = urls.first(where: { $0.pathExtension.lowercased() == "blend" }) else {
            return false
        }
        pendingBlendURL = blendURL
        selection = .films
        return true
    }
}

// MARK: - App Entrypoint

@main
struct ShotReviewApp: App {
    @NSApplicationDelegateAdaptor(ShotReviewAppDelegate.self) private var appDelegate
    @State private var shell = AppShellState()

    var body: some Scene {
        WindowGroup(ShotReviewInfo.appName) {
            ContentView(shell: shell)
                .tint(Brand.Colors.accent)
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Film…") {
                    shell.openFilmPanel()
                }
                .keyboardShortcut("o", modifiers: .command)
            }
        }
    }
}

// MARK: - Main Shell

struct ContentView: View {
    @Bindable var shell: AppShellState
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(selection: $shell.selection)
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
        } detail: {
            DetailRouterView(shell: shell)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Brand.Colors.bg)
        }
        .frame(minWidth: 900, minHeight: 580)
    }
}

private struct SidebarView: View {
    @Binding var selection: SidebarItem?

    var body: some View {
        List(selection: $selection) {
            Section("Films") {
                Label("Library", systemImage: "film")
                    .tag(SidebarItem.films)
            }

            Section {
                Label("Renders", systemImage: "rectangle.stack")
                    .tag(SidebarItem.renders)
                Label("Settings", systemImage: "gearshape")
                    .tag(SidebarItem.settings)
            }
        }
        .listStyle(.sidebar)
        .navigationTitle(ShotReviewInfo.appName)
    }
}

private struct DetailRouterView: View {
    let shell: AppShellState

    var body: some View {
        switch shell.selection ?? .films {
        case .films:
            EmptyLibraryView(
                pendingBlendURL: shell.pendingBlendURL,
                onOpenFilm: { shell.openFilmPanel() },
                onDropURLs: { shell.handleDroppedFileURLs($0) }
            )
        case .renders:
            PlaceholderSectionView(
                symbol: "rectangle.stack",
                message: "No renders queued yet."
            )
        case .settings:
            PlaceholderSectionView(
                symbol: "gearshape",
                message: "Settings will appear here."
            )
        }
    }
}

// MARK: - Empty Library State

struct EmptyLibraryView: View {
    let pendingBlendURL: URL?
    let onOpenFilm: () -> Void
    let onDropURLs: ([URL]) -> Bool

    @State private var isDropTargeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: Brand.Space.s16) {
            Image(systemName: "film.stack")
                .font(.system(size: 40, weight: .regular))
                .foregroundStyle(isDropTargeted ? Brand.Colors.accent : Brand.Colors.text2)
                .accessibilityHidden(true)

            Text("Drop a .blend here or press ⌘O")
                .font(.body)
                .foregroundStyle(Brand.Colors.text2)

            if let pendingBlendURL {
                Text(pendingBlendURL.lastPathComponent)
                    .font(Brand.Font.mono(12))
                    .foregroundStyle(Brand.Colors.text3)
                    .padding(.horizontal, Brand.Space.s8)
                    .padding(.vertical, Brand.Space.s4)
                    .brandBadge()
            }

            Button("Open Film…", action: onOpenFilm)
                .buttonStyle(BrandGlassPrimaryButtonStyle())
                .padding(.top, Brand.Space.s4)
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
