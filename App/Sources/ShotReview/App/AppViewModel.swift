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

    var films: [Film] = []
    var selection: SidebarDestination? = .library
    var settings: AppSettings = AppSettings()
    var hubDiscovery: HubDiscovery?
    var isBusy: Bool = false
    var busyMessage: String?
    var errorMessage: String?

    private var eventTask: Task<Void, Never>?
    private var hasStarted = false

    init(hub: HubService = HubService()) {
        self.hub = hub
    }

    var selectedFilm: Film? {
        guard case .film(let id) = selection else { return nil }
        return films.first { $0.id == id }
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
                self.settings = await hub.getSettings()
                if case .library = self.selection, let first = loadedFilms.first {
                    self.selection = .film(first.id)
                }
            } catch {
                self.errorMessage = "Could not start local Hub: \(error.localizedDescription)"
            }
        }
    }

    func shutdown() {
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
            if case .film(let id) = self.selection, !updated.contains(where: { $0.id == id }) {
                self.selection = updated.first.map { .film($0.id) } ?? .library
            }
        case .filmFocused(let film):
            if !self.films.contains(where: { $0.id == film.id }) {
                self.films.insert(film, at: 0)
            }
            self.selection = .film(film.id)
            NSApplication.shared.activate(ignoringOtherApps: true)
        case .settingsChanged(let updated):
            self.settings = updated
        }
    }

    // MARK: - User Actions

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
            await MainActor.run {
                self.selection = .film(film.id)
            }
        }
    }

    func addExtraBlend(url: URL, to filmId: UUID) {
        guard url.isFileURL, url.pathExtension.lowercased() == "blend" else { return }
        runAsync(message: "Detecting shots in \(url.lastPathComponent)…") { [hub] in
            _ = try await hub.addExtraBlend(filmId: filmId, rawPath: url.path)
        }
    }

    func redetectShots(for filmId: UUID) {
        runAsync(message: "Re-detecting shots…") { [hub] in
            _ = try await hub.redetectShots(filmId: filmId)
        }
    }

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
