import ShotReviewCore
import SwiftUI

struct ShotStripView: View {
    let film: Film
    /// Read here (and in `SplitAtPlayheadButton`), not by the film screen, so playback only
    /// redraws what shows the playhead (P1). `currentShotId` changes only between shots.
    let playerController: PlayerController
    let jobs: [RenderJob]
    let onSelectShot: (Shot) -> Void
    let onRerenderPreview: (Shot) -> Void
    let onRenderFinal: (Shot) -> Void
    let onMarkChanged: (Shot) -> Void
    let onRenameShot: (Shot, String) -> Void
    let onSplitShot: (Shot, Int) -> Void
    let onToggleEnabled: (Shot) -> Void
    let onRevealFrames: (Shot) -> Void

    @State private var renamingShot: Shot?
    @State private var renameDraft: String = ""

    private var orderedShots: [Shot] {
        film.shots.sorted { $0.order < $1.order }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: Brand.Space.s12) {
                ForEach(orderedShots) { shot in
                    let activeJob = runningOrQueuedJob(for: shot.id)
                    let isSelected = playerController.currentShotId == shot.id

                    ShotTileView(
                        film: film,
                        shot: shot,
                        isSelected: isSelected,
                        activeJob: activeJob,
                        onSelect: { onSelectShot(shot) }
                    )
                    .contextMenu {
                        if film.isVideo {
                            // A video's segments come from Claude's map: nothing to render, rename or split here.
                            Button {
                                onRevealFrames(shot)
                            } label: {
                                Label("Reveal Video in Finder", systemImage: "folder")
                            }
                        } else {
                            blendShotMenu(shot: shot, isSelected: isSelected)
                        }
                    }
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 2)
        }
        .frame(height: 118)
        .sheet(item: $renamingShot) { shot in
            RenameShotSheet(
                originalName: shot.name,
                draft: $renameDraft,
                onCancel: { renamingShot = nil },
                onSave: { newName in
                    onRenameShot(shot, newName)
                    renamingShot = nil
                }
            )
        }
    }

    @ViewBuilder
    private func blendShotMenu(shot: Shot, isSelected: Bool) -> some View {
        Button {
            onRerenderPreview(shot)
        } label: {
            Label("Re-render Preview", systemImage: "arrow.clockwise")
        }

        Button {
            onRenderFinal(shot)
        } label: {
            Label("Render Final", systemImage: "sparkles.tv")
        }

        Divider()

        Button {
            onMarkChanged(shot)
        } label: {
            Label("Mark Changed", systemImage: "circle.badge.exclamationmark")
        }

        Button {
            renameDraft = shot.name
            renamingShot = shot
        } label: {
            Label("Rename…", systemImage: "pencil")
        }

        if isSelected {
            SplitAtPlayheadButton(
                shot: shot,
                playerController: playerController,
                onSplit: { frame in onSplitShot(shot, frame) }
            )
        }

        Button {
            onToggleEnabled(shot)
        } label: {
            Label(
                shot.enabled ? "Disable Shot" : "Enable Shot",
                systemImage: shot.enabled ? "eye.slash" : "eye"
            )
        }

        Divider()

        Button {
            onRevealFrames(shot)
        } label: {
            Label("Reveal Frames in Finder", systemImage: "folder")
        }
    }

    private func runningOrQueuedJob(for shotId: UUID) -> RenderJob? {
        if let running = jobs.first(where: { $0.filmId == film.id && $0.shotId == shotId && $0.status == .running }) {
            return running
        }
        return jobs.first(where: { $0.filmId == film.id && $0.shotId == shotId && $0.status == .queued })
    }

}

/// "Split at Playhead" for the shot under the playhead. Its own view, so only it follows the
/// playhead frame by frame (P1).
private struct SplitAtPlayheadButton: View {
    let shot: Shot
    let playerController: PlayerController
    let onSplit: (Int) -> Void

    private var splitFrame: Int? {
        guard let loc = playerController.currentLocation,
              loc.shotId == shot.id,
              loc.blendFrame > shot.frameStart,
              loc.blendFrame <= shot.frameEnd
        else {
            return nil
        }
        return loc.blendFrame
    }

    var body: some View {
        if let splitFrame {
            Button {
                onSplit(splitFrame)
            } label: {
                Label("Split at Playhead (f \(splitFrame))", systemImage: "scissors")
            }
        }
    }
}

// MARK: - Shot Tile

private struct ShotTileView: View {
    let film: Film
    let shot: Shot
    let isSelected: Bool
    let activeJob: RenderJob?
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: Brand.Space.s8) {
                // Thumbnail header
                ZStack(alignment: .topTrailing) {
                    thumbnail
                    .frame(width: 164, height: 64)
                    .clipShape(BrandChrome.fieldShape())
                    .overlay(
                        BrandChrome.fieldShape()
                            .strokeBorder(Brand.Colors.line, lineWidth: 1)
                    )
                    // A turned-off shot dims its picture once; its name stays readable (text2).
                    .opacity(shot.enabled ? 1.0 : 0.45)

                    // A video has no renders, so no render state.
                    if !film.isVideo {
                        ShotStateBadge(shot: shot, activeJob: activeJob)
                            .padding(6)
                    }
                }

                // Footer: Shot name + frame count
                HStack(alignment: .firstTextBaseline, spacing: Brand.Space.s4) {
                    Text(shot.name)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(shot.enabled ? Brand.Colors.text : Brand.Colors.text2)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Text(film.isVideo ? "f \(shot.frameStart)–\(shot.frameEnd)" : "\(shot.frameCount)f")
                        .font(Brand.Font.mono(11))
                        .foregroundStyle(Brand.Colors.text2)
                }
            }
            .padding(Brand.Space.s8)
            .frame(width: 180)
            .background(
                BrandChrome.rowShape()
                    .fill(isSelected ? Brand.Colors.accentSoft : Brand.Colors.surface)
            )
            .overlay(
                BrandChrome.rowShape()
                    .strokeBorder(
                        isSelected ? Brand.Colors.accent : Brand.Colors.line,
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(film.isVideo
            ? "\(shot.name), frames \(shot.frameStart) to \(shot.frameEnd)"
            : shot.enabled
                ? "\(shot.name), \(shot.frameCount) frames"
                : "\(shot.name), \(shot.frameCount) frames, turned off")
    }

    /// A video's segment shows its middle frame from the file; a .blend shot its rendered frame.
    @ViewBuilder
    private var thumbnail: some View {
        if film.isVideo {
            VideoFrameThumbnail(
                film: film,
                videoFrame: (shot.frameStart + shot.frameEnd) / 2,
                maxPixelSize: 320
            )
        } else {
            AsyncThumbnailImage(
                url: AppPaths.shotThumbnailPNGURL(for: film, shot: shot),
                maxPixelSize: 320,
                placeholderSymbol: "film"
            )
        }
    }
}

// MARK: - Shot State Indicator

private struct ShotStateBadge: View {
    let shot: Shot
    let activeJob: RenderJob?

    var body: some View {
        if let activeJob, activeJob.status == .running {
            HStack(spacing: Brand.Space.s4) {
                ProgressView(value: activeJob.progress)
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
                    .tint(Brand.Colors.accent)
                Text("\(Int((activeJob.progress * 100).rounded()))%")
                    .font(Brand.Font.mono(10, weight: .semibold))
                    .foregroundStyle(Brand.Colors.text)
            }
            .padding(BrandChrome.Inset.overlayBadge)
            .background(BrandChrome.badgeShape().fill(Brand.Colors.bg.opacity(0.85)))
            .overlay(BrandChrome.badgeShape().strokeBorder(Brand.Colors.accent.opacity(0.6), lineWidth: 1))
        } else if let activeJob, activeJob.status == .queued {
            HStack(spacing: Brand.Space.s4) {
                Image(systemName: "clock")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Brand.Colors.text2)
                Text("Queued")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Brand.Colors.text2)
            }
            .padding(BrandChrome.Inset.overlayBadge)
            .background(BrandChrome.badgeShape().fill(Brand.Colors.bg.opacity(0.85)))
        } else if !shot.enabled {
            Text("Off")
                .font(.caption2.weight(.medium))
                .foregroundStyle(Brand.Colors.text2)
                .padding(BrandChrome.Inset.overlayBadge)
                .background(BrandChrome.badgeShape().fill(Brand.Colors.bg.opacity(0.85)))
        } else if let finalRev = shot.finalRev, !shot.dirtyFinal {
            HStack(spacing: 3) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(BrandChrome.Status.success)
                Text("Final v\(finalRev)")
                    .font(Brand.Font.mono(10, weight: .semibold))
                    .foregroundStyle(Brand.Colors.text)
            }
            .padding(BrandChrome.Inset.overlayBadge)
            .background(BrandChrome.badgeShape().fill(Brand.Colors.bg.opacity(0.85)))
        } else if shot.finalRev != nil && shot.dirtyFinal {
            HStack(spacing: Brand.Space.s4) {
                Circle()
                    .fill(Brand.Colors.accent)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text("Final outdated")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Brand.Colors.text)
            }
            .padding(BrandChrome.Inset.overlayBadge)
            .background(BrandChrome.badgeShape().fill(Brand.Colors.bg.opacity(0.85)))
        } else if shot.previewRev != nil && !shot.dirtyPreview {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(BrandChrome.Status.success)
                .padding(3)
                .background(Circle().fill(Brand.Colors.bg.opacity(0.8)))
                .accessibilityLabel("Preview up to date")
        } else {
            // Dirty / needs preview
            Circle()
                .fill(Brand.Colors.accent)
                .frame(width: 8, height: 8)
                .padding(5)
                .background(Circle().fill(Brand.Colors.bg.opacity(0.85)))
                .help(shot.dirtyReason ?? "Needs preview")
                .accessibilityLabel(shot.dirtyReason ?? "Needs preview")
        }
    }
}

// MARK: - Rename Sheet

private struct RenameShotSheet: View {
    let originalName: String
    @Binding var draft: String
    let onCancel: () -> Void
    let onSave: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s16) {
            Text("Rename Shot")
                .font(.headline)
                .foregroundStyle(Brand.Colors.text)

            TextField("Shot name", text: $draft)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    submitIfValid()
                }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(BrandGlassCapsuleButtonStyle())
                    .keyboardShortcut(.cancelAction)

                Button("Rename") {
                    submitIfValid()
                }
                .buttonStyle(BrandGlassPrimaryButtonStyle())
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Brand.Space.s24)
        .frame(width: 340)
        .background(Brand.Colors.surface)
    }

    private func submitIfValid() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSave(trimmed)
    }
}
