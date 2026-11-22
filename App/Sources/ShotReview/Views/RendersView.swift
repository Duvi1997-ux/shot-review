import AppKit
import ShotReviewCore
import SwiftUI

struct RendersView: View {
    let jobs: [RenderJob]
    let films: [Film]
    let waitingOnFinalDescription: String?
    let onPauseJob: (UUID) -> Void
    let onResumeJob: (UUID) -> Void
    let onCancelJob: (UUID) -> Void
    let onRevealJobOutput: (RenderJob) -> Void
    let onRevealPath: (String) -> Void
    let onAssembleFilm: (UUID) -> Void

    @State private var inspectedLogJob: RenderJob?

    private var activeJob: RenderJob? {
        jobs.first { $0.status == .running }
    }

    private var queuedAndPausedJobs: [RenderJob] {
        let queuedPreviews = jobs.filter { $0.status == .queued && $0.kind == .preview }
        let queuedFinals = jobs.filter { $0.status == .queued && $0.kind == .final }
        let paused = jobs.filter { $0.status == .paused }
        return queuedPreviews + queuedFinals + paused
    }

    private var historyJobs: [RenderJob] {
        jobs
            .filter { $0.status == .completed || $0.status == .failed || $0.status == .cancelled }
            .sorted { ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt) }
    }

    private var deliveredFilms: [Film] {
        films.filter { film in
            guard let path = film.lastFinalFilmExportPath else { return false }
            return !path.isEmpty
        }
    }

    var body: some View {
        if jobs.isEmpty && deliveredFilms.isEmpty {
            VStack(spacing: Brand.Space.s12) {
                Image(systemName: "rectangle.stack")
                    .font(.system(size: 36, weight: .regular))
                    .foregroundStyle(Brand.Colors.text3)
                    .accessibilityHidden(true)
                Text("No renders queued yet.")
                    .font(.body)
                    .foregroundStyle(Brand.Colors.text2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Brand.Space.s24) {
                    HStack {
                        Text("Renders")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(Brand.Colors.text)
                        Spacer()
                        Text("\(activeAndQueuedCount) active / queued")
                            .font(Brand.Font.mono(12))
                            .foregroundStyle(Brand.Colors.text2)
                            .padding(.horizontal, Brand.Space.s8)
                            .padding(.vertical, Brand.Space.s4)
                            .brandBadge()
                    }

                    if let waitingText = waitingOnFinalDescription {
                        HStack(spacing: Brand.Space.s12) {
                            Image(systemName: "clock.badge.exclamationmark")
                                .foregroundStyle(Brand.Colors.accent)
                            Text(waitingText)
                                .font(.callout)
                                .foregroundStyle(Brand.Colors.text)
                            Spacer()
                            if let activeJob, activeJob.kind == .final {
                                Button("Pause final") {
                                    onPauseJob(activeJob.id)
                                }
                                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                                .controlSize(.small)
                            }
                        }
                        .padding(Brand.Space.s12)
                        .brandPanel(fill: Brand.Colors.raised)
                    }

                    // Active Job Card
                    if let activeJob {
                        VStack(alignment: .leading, spacing: Brand.Space.s8) {
                            Text("Rendering Now")
                                .font(.headline)
                                .foregroundStyle(Brand.Colors.text)

                            ActiveRenderJobCard(
                                job: activeJob,
                                filmName: filmName(for: activeJob.filmId),
                                onPause: { onPauseJob(activeJob.id) },
                                onStop: { onCancelJob(activeJob.id) },
                                onViewLog: { inspectedLogJob = activeJob },
                                onReveal: { onRevealJobOutput(activeJob) }
                            )
                        }
                    }

                    // Queued & Paused List
                    if !queuedAndPausedJobs.isEmpty {
                        VStack(alignment: .leading, spacing: Brand.Space.s8) {
                            Text("Queue")
                                .font(.headline)
                                .foregroundStyle(Brand.Colors.text)

                            VStack(spacing: Brand.Space.s8) {
                                ForEach(queuedAndPausedJobs) { job in
                                    QueuedRenderJobRow(
                                        job: job,
                                        filmName: filmName(for: job.filmId),
                                        onResume: { onResumeJob(job.id) },
                                        onCancel: { onCancelJob(job.id) },
                                        onReveal: { onRevealJobOutput(job) }
                                    )
                                }
                            }
                            .padding(Brand.Space.s12)
                            .brandPanel()
                        }
                    }

                    // Assembled Final Film Exports
                    if !deliveredFilms.isEmpty {
                        VStack(alignment: .leading, spacing: Brand.Space.s8) {
                            Text("Assembled Final Films")
                                .font(.headline)
                                .foregroundStyle(Brand.Colors.text)

                            VStack(spacing: Brand.Space.s8) {
                                ForEach(deliveredFilms) { film in
                                    if let exportPath = film.lastFinalFilmExportPath {
                                        AssembledFilmDeliveryRow(
                                            film: film,
                                            exportPath: exportPath,
                                            canReassemble: allEnabledShotsHaveFinalRev(film),
                                            onReveal: { onRevealPath(exportPath) },
                                            onReassemble: { onAssembleFilm(film.id) }
                                        )
                                    }
                                }
                            }
                            .padding(Brand.Space.s12)
                            .brandPanel()
                        }
                    }

                    // History List
                    if !historyJobs.isEmpty {
                        VStack(alignment: .leading, spacing: Brand.Space.s8) {
                            Text("History")
                                .font(.headline)
                                .foregroundStyle(Brand.Colors.text)

                            VStack(spacing: Brand.Space.s8) {
                                ForEach(historyJobs) { job in
                                    HistoryRenderJobRow(
                                        job: job,
                                        filmName: filmName(for: job.filmId),
                                        onViewLog: { inspectedLogJob = job },
                                        onReveal: { onRevealJobOutput(job) },
                                        onResumeOrRetry: { onResumeJob(job.id) }
                                    )
                                }
                            }
                            .padding(Brand.Space.s12)
                            .brandPanel()
                        }
                    }
                }
                .padding(Brand.Space.s24)
            }
            .sheet(item: $inspectedLogJob) { job in
                RenderLogSheet(job: job) {
                    inspectedLogJob = nil
                }
            }
        }
    }

    private var activeAndQueuedCount: Int {
        jobs.filter { $0.status == .running || $0.status == .queued }.count
    }

    private func filmName(for filmId: UUID) -> String {
        films.first(where: { $0.id == filmId })?.name ?? "Film"
    }

    private func allEnabledShotsHaveFinalRev(_ film: Film) -> Bool {
        let enabled = film.enabledShots
        guard !enabled.isEmpty else { return false }
        return enabled.allSatisfy { $0.finalRev != nil }
    }
}

// MARK: - Active Job Card

private struct ActiveRenderJobCard: View {
    let job: RenderJob
    let filmName: String
    let onPause: () -> Void
    let onStop: () -> Void
    let onViewLog: () -> Void
    let onReveal: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s12) {
            HStack(alignment: .center, spacing: Brand.Space.s8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Brand.Space.s8) {
                        Text(job.shotName)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Brand.Colors.text)

                        RenderKindPill(kind: job.kind, revision: job.revision)

                        Text(job.priority.displayName)
                            .font(.caption)
                            .foregroundStyle(Brand.Colors.text2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .brandBadge()
                    }

                    Text(filmName)
                        .font(.callout)
                        .foregroundStyle(Brand.Colors.text2)
                }

                Spacer()

                HStack(spacing: Brand.Space.s8) {
                    Button(action: onViewLog) {
                        Label("Log", systemImage: "doc.text")
                    }
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                    .controlSize(.small)

                    Button(action: onReveal) {
                        Label("Reveal", systemImage: "folder")
                    }
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                    .controlSize(.small)

                    if job.kind == .final {
                        Button("Pause final", action: onPause)
                            .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                            .controlSize(.small)
                    }

                    Button(role: .destructive, action: onStop) {
                        Text("Stop")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(Color.red)
                            .padding(.horizontal, Brand.Space.s12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.red.opacity(0.14)))
                            .overlay(Capsule().strokeBorder(Color.red.opacity(0.4), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }

            ProgressView(value: job.progress)
                .progressViewStyle(.linear)
                .tint(Brand.Colors.accent)

            HStack(spacing: Brand.Space.s12) {
                Text("\(job.completedFrames) / \(job.totalFrames) frames")
                    .font(Brand.Font.mono(12, weight: .medium))
                    .foregroundStyle(Brand.Colors.text)

                Text("\(Int((job.progress * 100).rounded()))%")
                    .font(Brand.Font.mono(12))
                    .foregroundStyle(Brand.Colors.accent)

                if let current = job.currentFrame {
                    Text("Fra:\(current)")
                        .font(Brand.Font.mono(12))
                        .foregroundStyle(Brand.Colors.text2)
                }

                Spacer()

                if let eta = job.etaSeconds {
                    Text("ETA \(BlenderProgressParser.formatETACompact(eta))")
                        .font(Brand.Font.mono(12))
                        .foregroundStyle(Brand.Colors.text2)
                } else {
                    Text("Estimating…")
                        .font(.caption)
                        .foregroundStyle(Brand.Colors.text3)
                }
            }
        }
        .padding(Brand.Space.s16)
        .brandPanel()
    }
}

// MARK: - Queued & History Rows

private struct QueuedRenderJobRow: View {
    let job: RenderJob
    let filmName: String
    let onResume: () -> Void
    let onCancel: () -> Void
    let onReveal: () -> Void

    var body: some View {
        HStack(spacing: Brand.Space.s12) {
            Image(systemName: job.status == .paused ? "pause.circle.fill" : "clock")
                .foregroundStyle(job.status == .paused ? Brand.Colors.accent : Brand.Colors.text2)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Brand.Space.s8) {
                    Text(job.shotName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Brand.Colors.text)
                    RenderKindPill(kind: job.kind, revision: job.revision)
                }
                Text("\(filmName) · \(job.completedFrames)/\(job.totalFrames) frames")
                    .font(.caption)
                    .foregroundStyle(Brand.Colors.text2)
            }

            Spacer()

            if job.status == .paused {
                Button(action: onResume) {
                    Label("Resume", systemImage: "play.fill")
                }
                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                .controlSize(.small)
            }

            Button(action: onReveal) {
                Image(systemName: "folder")
                    .font(.caption)
            }
            .buttonStyle(BrandCircleIconButtonStyle(size: 26))
            .help("Reveal in Finder")

            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.red)
            }
            .buttonStyle(BrandCircleIconButtonStyle(size: 26))
            .help("Cancel job")
        }
        .padding(.horizontal, Brand.Space.s12)
        .padding(.vertical, Brand.Space.s8)
        .brandField()
    }
}

private struct AssembledFilmDeliveryRow: View {
    let film: Film
    let exportPath: String
    let canReassemble: Bool
    let onReveal: () -> Void
    let onReassemble: () -> Void

    private var exportFilename: String {
        URL(fileURLWithPath: exportPath).lastPathComponent
    }

    var body: some View {
        HStack(spacing: Brand.Space.s12) {
            Image(systemName: "film.stack.fill")
                .foregroundStyle(Brand.Colors.accent)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Brand.Space.s8) {
                    Text(film.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Brand.Colors.text)

                    Text("ProRes 422 HQ")
                        .font(Brand.Font.mono(11, weight: .medium))
                        .foregroundStyle(Brand.Colors.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .brandBadge(fill: Brand.Colors.accentSoft)

                    Text("\(film.enabledShots.count) shots · \(film.totalFrames)f")
                        .font(Brand.Font.mono(11))
                        .foregroundStyle(Brand.Colors.text2)
                }

                Text(exportPath)
                    .font(Brand.Font.mono(11))
                    .foregroundStyle(Brand.Colors.text2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(exportPath)
            }

            Spacer()

            if canReassemble {
                Button("Re-assemble", action: onReassemble)
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                    .controlSize(.small)
                    .help("Assemble a new _vNNN.mov of all enabled final shots")
            }

            Button(action: onReveal) {
                Label("Reveal in Finder", systemImage: "folder")
            }
            .buttonStyle(BrandCapsuleSecondaryButtonStyle())
            .controlSize(.small)
            .help("Reveal \(exportFilename) in Finder")
        }
        .padding(.horizontal, Brand.Space.s12)
        .padding(.vertical, Brand.Space.s8)
        .brandField()
    }
}

private struct HistoryRenderJobRow: View {
    let job: RenderJob
    let filmName: String
    let onViewLog: () -> Void
    let onReveal: () -> Void
    let onResumeOrRetry: () -> Void

    private var deliveredPath: String? {
        guard job.kind == .final, job.status == .completed,
              let path = job.finalExportPath, !path.isEmpty else {
            return nil
        }
        return path
    }

    var body: some View {
        HStack(spacing: Brand.Space.s12) {
            statusIcon

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Brand.Space.s8) {
                    Text(job.shotName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Brand.Colors.text)
                    RenderKindPill(kind: job.kind, revision: job.revision)
                    Text(statusLabel)
                        .font(.caption)
                        .foregroundStyle(statusColor)
                }
                if let error = job.errorMessage, !error.isEmpty {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(Color.red)
                        .lineLimit(2)
                } else if let deliveredPath {
                    Text("\(filmName) · \(job.totalFrames) frames\(durationSuffix)")
                        .font(.caption)
                        .foregroundStyle(Brand.Colors.text2)
                    Text(deliveredPath)
                        .font(Brand.Font.mono(11))
                        .foregroundStyle(Brand.Colors.text2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(deliveredPath)
                } else if job.status == .cancelled && job.kind == .final {
                    Text("\(filmName) · \(job.completedFrames)/\(job.totalFrames) frames completed")
                        .font(.caption)
                        .foregroundStyle(Brand.Colors.text2)
                } else {
                    Text("\(filmName) · \(job.totalFrames) frames\(durationSuffix)")
                        .font(.caption)
                        .foregroundStyle(Brand.Colors.text2)
                }
            }

            Spacer()

            if job.status == .cancelled && job.kind == .final {
                Button(action: onResumeOrRetry) {
                    Label("Resume", systemImage: "play.fill")
                }
                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                .controlSize(.small)
                .help("Resume final render skipping already finished frames")
            } else if job.status == .failed || job.status == .cancelled {
                Button("Retry", action: onResumeOrRetry)
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                    .controlSize(.small)
            }

            if deliveredPath != nil {
                Button(action: onReveal) {
                    Label("Reveal in Finder", systemImage: "folder")
                }
                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                .controlSize(.small)
                .help("Reveal delivered ProRes .mov in Finder")
            }

            Button(action: onViewLog) {
                Image(systemName: "doc.text")
                    .font(.caption)
            }
            .buttonStyle(BrandCircleIconButtonStyle(size: 26))
            .help("View render log")

            if deliveredPath == nil {
                Button(action: onReveal) {
                    Image(systemName: "folder")
                        .font(.caption)
                }
                .buttonStyle(BrandCircleIconButtonStyle(size: 26))
                .help("Reveal output in Finder")
            }
        }
        .padding(.horizontal, Brand.Space.s12)
        .padding(.vertical, Brand.Space.s8)
        .brandField()
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch job.status {
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.red)
        case .cancelled:
            Image(systemName: "xmark.circle")
                .foregroundStyle(Brand.Colors.text3)
        default:
            Image(systemName: "circle")
                .foregroundStyle(Brand.Colors.text3)
        }
    }

    private var statusLabel: String {
        switch job.status {
        case .completed: "Completed"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        default: job.status.rawValue.capitalized
        }
    }

    private var statusColor: Color {
        switch job.status {
        case .completed: .green
        case .failed: .red
        default: Brand.Colors.text3
        }
    }

    private var durationSuffix: String {
        guard let start = job.startedAt, let end = job.finishedAt else { return "" }
        let elapsed = max(0, end.timeIntervalSince(start))
        return " · \(BlenderProgressParser.formatETACompact(elapsed).replacingOccurrences(of: "~", with: ""))"
    }
}

private struct RenderKindPill: View {
    let kind: RenderJobKind
    let revision: Int

    var body: some View {
        Text("\(kind == .final ? "Final" : "Preview") v\(revision)")
            .font(Brand.Font.mono(11, weight: .medium))
            .foregroundStyle(kind == .final ? Brand.Colors.accent : Brand.Colors.text2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .brandBadge(fill: kind == .final ? Brand.Colors.accentSoft : Brand.Colors.raised)
    }
}

// MARK: - Log Viewer Sheet

private struct RenderLogSheet: View {
    let job: RenderJob
    let onClose: () -> Void

    @State private var logText: String = "Loading log…"

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Render Log — \(job.shotName)")
                        .font(.headline)
                        .foregroundStyle(Brand.Colors.text)
                    if let path = job.logPath {
                        Text(path)
                            .font(Brand.Font.mono(11))
                            .foregroundStyle(Brand.Colors.text3)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Button("Done", action: onClose)
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }

            ScrollView {
                Text(logText)
                    .font(Brand.Font.mono(11))
                    .foregroundStyle(Brand.Colors.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Brand.Space.s12)
            }
            .brandField(fill: Brand.Colors.bg)
        }
        .padding(Brand.Space.s24)
        .frame(minWidth: 640, minHeight: 420)
        .background(Brand.Colors.surface)
        .task(id: job.logPath) {
            guard let path = job.logPath else {
                logText = "No log file recorded for this job."
                return
            }
            let content = await Task.detached(priority: .utility) {
                (try? String(contentsOfFile: path, encoding: .utf8)) ?? "Log file not yet written at \(path)."
            }.value
            logText = content.isEmpty ? "(Empty log)" : content
        }
    }
}
