import AppKit
import ShotReviewCore
import SwiftUI

// MARK: - Sidebar

struct SidebarView: View {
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
                // One line: a long subtitle (many versions, a long status) used to wrap and make the row taller.
                Text(subtitle(for: film))
                    .font(.caption)
                    .foregroundStyle(Brand.Colors.text2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(subtitle(for: film))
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
