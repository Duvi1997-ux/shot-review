import AppKit
import ShotReviewCore
import SwiftUI

struct RendersView: View {
    let jobs: [RenderJob]
    let films: [Film]
    let waitingOnFinalDescription: String?
    let onPauseJob: (UUID) -> Void
    /// Pauses the running final that holds up waiting previews (the queue picks it by lane).
    let onPauseRunningFinal: () -> Void
    let onResumeJob: (UUID) -> Void
    let onCancelJob: (UUID) -> Void
    let onMoveJobToThisMac: (UUID) -> Void
    let onRevealJobOutput: (RenderJob) -> Void
    let onRevealPath: (String) -> Void
    let onAssembleFilm: (UUID) -> Void

    @State private var inspectedLogJob: RenderJob?

    /// One job can run on this Mac and one on the render PC at the same time.
    private var activeJobs: [RenderJob] {
        jobs.filter { $0.status == .running }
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
                Text("No renders yet")
                    .font(.headline)
                    .foregroundStyle(Brand.Colors.text)
                Text("Use Render Previews or Render Final… in a film's toolbar. Progress, logs and finished files show up here.")
                    .font(.body)
                    .foregroundStyle(Brand.Colors.text2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            .padding(Brand.Space.s24)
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
                            if activeJobs.contains(where: { $0.kind == .final }) {
                                Button("Pause Final", action: onPauseRunningFinal)
                                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                                .controlSize(.small)
                            }
                        }
                        .padding(Brand.Space.s12)
                        .brandPanel(fill: Brand.Colors.raised)
                    }

                    // Active Job Cards
                    if !activeJobs.isEmpty {
                        VStack(alignment: .leading, spacing: Brand.Space.s8) {
                            Text("Rendering Now")
                                .font(.headline)
                                .foregroundStyle(Brand.Colors.text)

                            ForEach(activeJobs) { job in
                                ActiveRenderJobCard(
                                    job: job,
                                    filmName: filmName(for: job.filmId),
                                    onPause: { onPauseJob(job.id) },
                                    onStop: { onCancelJob(job.id) },
                                    onMoveToThisMac: { onMoveJobToThisMac(job.id) },
                                    onViewLog: { inspectedLogJob = job },
                                    onReveal: { onRevealJobOutput(job) }
                                )
                            }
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
                                        onMoveToThisMac: { onMoveJobToThisMac(job.id) },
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
                                            canReassemble: film.canAssembleFinal,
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
                                        onResumeOrRetry: { onResumeJob(job.id) },
                                        onMoveToThisMac: { onMoveJobToThisMac(job.id) }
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

}

// MARK: - Active Job Card

private struct ActiveRenderJobCard: View {
    let job: RenderJob
    let filmName: String
    let onPause: () -> Void
    let onStop: () -> Void
    let onMoveToThisMac: () -> Void
    let onViewLog: () -> Void
    let onReveal: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s12) {
            // The buttons go under the title when the window is too narrow for both on one line.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: Brand.Space.s8) {
                    titleBlock
                    Spacer(minLength: Brand.Space.s8)
                    buttons
                }
                VStack(alignment: .leading, spacing: Brand.Space.s8) {
                    titleBlock
                    buttons
                }
            }

            progressBlock
        }
        .padding(Brand.Space.s16)
        .brandPanel()
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Brand.Space.s8) {
                Text(job.shotName)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Brand.Colors.text)
                    .lineLimit(1)

                RenderKindPill(kind: job.kind, revision: job.revision)

                if job.target == .renderPC {
                    RenderPCTag()
                } else {
                    // The PC doesn't use this Mac's process priority.
                    Text(job.priority.displayName)
                        .font(.caption)
                        .foregroundStyle(Brand.Colors.text2)
                        .padding(BrandChrome.Inset.badge)
                        .brandBadge()
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(job.shotName), \(RenderPCPresentation.jobSpeech(kind: job.kind, revision: job.revision, target: job.target, priority: job.priority, stage: job.stage))")

            Text(filmName)
                .font(.callout)
                .foregroundStyle(Brand.Colors.text2)
                .lineLimit(1)

            if let notice = job.notice, !notice.isEmpty {
                RenderNoticeCaption(notice: notice)
            }
        }
    }

    /// Harmless buttons first; the two that end the job here (moving it, stopping it) sit together at the end.
    private var buttons: some View {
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
                Button("Pause Final", action: onPause)
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                    .controlSize(.small)
            }

            if job.target == .renderPC {
                RenderOnThisMacButton(action: onMoveToThisMac)
            }

            Button("Stop", role: .destructive, action: onStop)
                .buttonStyle(BrandDestructiveCapsuleButtonStyle())
                .controlSize(.small)
        }
        .fixedSize()
    }

    private var progressBlock: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s12) {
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
                    Text("Frame \(current)")
                        .font(Brand.Font.mono(12))
                        .foregroundStyle(Brand.Colors.text2)
                }

                Spacer()

                if let trailing = RenderPCPresentation.progressTrailingText(
                    stage: job.stage,
                    etaText: job.etaSeconds.map { "ETA \(BlenderProgressParser.formatETACompact($0))" }
                ) {
                    Text(trailing)
                        .font(Brand.Font.mono(12))
                        .foregroundStyle(Brand.Colors.text2)
                } else {
                    Text("Estimating…")
                        .font(.caption)
                        .foregroundStyle(Brand.Colors.text3)
                }
            }
        }
    }
}

// MARK: - Queued & History Rows

private struct QueuedRenderJobRow: View {
    let job: RenderJob
    let filmName: String
    let onResume: () -> Void
    let onCancel: () -> Void
    let onMoveToThisMac: () -> Void
    let onReveal: () -> Void

    var body: some View {
        HStack(spacing: Brand.Space.s12) {
            Image(systemName: job.status == .paused ? "pause.circle.fill" : "clock")
                .foregroundStyle(job.status == .paused ? Brand.Colors.accent : Brand.Colors.text2)
                .accessibilityLabel(job.status == .paused ? "Paused" : "Queued")

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Brand.Space.s8) {
                    Text(job.shotName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Brand.Colors.text)
                        .lineLimit(1)
                    RenderKindPill(kind: job.kind, revision: job.revision)
                    if job.target == .renderPC {
                        RenderPCTag()
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(job.shotName), \(RenderPCPresentation.jobSpeech(kind: job.kind, revision: job.revision, target: job.target, priority: job.priority, stage: job.stage))")
                Text("\(filmName) · \(job.completedFrames)/\(job.totalFrames) frames")
                    .font(.caption)
                    .foregroundStyle(Brand.Colors.text2)
                if let notice = job.notice, !notice.isEmpty {
                    RenderNoticeCaption(notice: notice)
                }
            }

            Spacer()

            if job.target == .renderPC {
                RenderOnThisMacButton(action: onMoveToThisMac)
            }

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
            .accessibilityLabel("Reveal in Finder")

            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(BrandChrome.Status.destructive)
            }
            .buttonStyle(BrandCircleIconButtonStyle(size: 26))
            .help("Cancel render")
            .accessibilityLabel("Cancel render")
        }
        .padding(.horizontal, Brand.Space.s12)
        .padding(.vertical, Brand.Space.s8)
        .brandRow()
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
                        .padding(BrandChrome.Inset.badge)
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
                Button("Reassemble", action: onReassemble)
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
        .brandRow()
    }
}

private struct HistoryRenderJobRow: View {
    let job: RenderJob
    let filmName: String
    let onViewLog: () -> Void
    let onReveal: () -> Void
    let onResumeOrRetry: () -> Void
    let onMoveToThisMac: () -> Void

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
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Brand.Space.s8) {
                    Text(job.shotName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Brand.Colors.text)
                        .lineLimit(1)
                    RenderKindPill(kind: job.kind, revision: job.revision)
                    if job.target == .renderPC {
                        RenderPCTag()
                    }
                    Text(statusLabel)
                        .font(.caption)
                        .foregroundStyle(statusColor)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(job.shotName), \(RenderPCPresentation.jobSpeech(kind: job.kind, revision: job.revision, target: job.target, priority: job.priority, stage: nil)), \(statusLabel)")
                if let error = job.errorMessage, !error.isEmpty {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(BrandChrome.Status.destructive)
                        .lineLimit(3)
                        .help(error)
                    if let excerpt = job.renderPCLogExcerpt, !excerpt.isEmpty {
                        RenderPCLogExcerptCaption(excerpt: excerpt)
                    }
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
                if let notice = job.notice, !notice.isEmpty {
                    RenderNoticeCaption(notice: notice)
                }
            }

            Spacer()

            if job.target == .renderPC && job.status == .failed {
                RenderOnThisMacButton(action: onMoveToThisMac)
            }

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
            .accessibilityLabel("View render log")

            if deliveredPath == nil {
                Button(action: onReveal) {
                    Image(systemName: "folder")
                        .font(.caption)
                }
                .buttonStyle(BrandCircleIconButtonStyle(size: 26))
                .help("Reveal output in Finder")
                .accessibilityLabel("Reveal output in Finder")
            }
        }
        .padding(.horizontal, Brand.Space.s12)
        .padding(.vertical, Brand.Space.s8)
        .brandRow()
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch job.status {
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(BrandChrome.Status.success)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(BrandChrome.Status.destructive)
        case .cancelled:
            Image(systemName: "xmark.circle")
                .foregroundStyle(Brand.Colors.text2)
        default:
            Image(systemName: "circle")
                .foregroundStyle(Brand.Colors.text2)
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
        case .completed: BrandChrome.Status.success
        case .failed: BrandChrome.Status.destructive
        default: Brand.Colors.text2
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
            .padding(BrandChrome.Inset.badge)
            .brandBadge(fill: kind == .final ? Brand.Colors.accentSoft : Brand.Colors.raised)
    }
}

/// Marks a job that renders on the render PC. Same badge shape as the kind pill beside it.
private struct RenderPCTag: View {
    var body: some View {
        Label(RenderTarget.renderPC.displayName, systemImage: "desktopcomputer")
            .labelStyle(.titleAndIcon)
            .font(Brand.Font.mono(11, weight: .medium))
            .foregroundStyle(Brand.Colors.text2)
            .padding(BrandChrome.Inset.badge)
            .brandBadge()
    }
}

/// A job's notice (why it moved machines, what to check), under its caption.
private struct RenderNoticeCaption: View {
    let notice: String

    var body: some View {
        Label(notice, systemImage: "info.circle")
            .font(.caption)
            .foregroundStyle(Brand.Colors.text2)
            .fixedSize(horizontal: false, vertical: true)
            .help(notice)
    }
}

/// What the render PC's own log said about a failure (e.g. "Render PC has Blender 5.2, this Mac has 5.3."),
/// under the error, in the notice's caption style.
private struct RenderPCLogExcerptCaption: View {
    let excerpt: String

    var body: some View {
        Label("Render PC log: \(excerpt)", systemImage: "text.quote")
            .font(.caption)
            .foregroundStyle(Brand.Colors.text2)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .help(excerpt)
    }
}

/// Cancels the job on the render PC and queues its missing frames here. Nothing is lost, so no confirmation.
private struct RenderOnThisMacButton: View {
    let action: () -> Void

    var body: some View {
        Button("Render on This Mac Instead", action: action)
            .buttonStyle(BrandCapsuleSecondaryButtonStyle())
            .controlSize(.small)
            .help("Stop this job on the render PC and render the missing frames on this Mac.")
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
                    Text("Render log: \(job.shotName)")
                        .font(.headline)
                        .foregroundStyle(Brand.Colors.text)
                    if let path = job.logPath {
                        Text(path)
                            .font(Brand.Font.mono(11))
                            .foregroundStyle(Brand.Colors.text2)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(path)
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
            .brandRow(fill: Brand.Colors.bg)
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
                guard let full = try? String(contentsOfFile: path, encoding: .utf8) else {
                    return "The log hasn't been written yet. It will be saved to \(path)."
                }
                return Self.tail(of: full, maxLines: Self.maxShownLines)
            }.value
            logText = content.isEmpty ? "The log is empty." : content
        }
    }

    /// Blender logs can run to many MB; one `Text` that size stalls the sheet, so only the end is
    /// shown (where errors are). The full file stays at the path shown above.
    private nonisolated static let maxShownLines = 2_000

    private nonisolated static func tail(of text: String, maxLines: Int) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > maxLines else { return text }
        let shown = lines.suffix(maxLines).joined(separator: "\n")
        return "Showing the last \(maxLines.formatted()) of \(lines.count.formatted()) lines. The full log is at the path above.\n\n" + shown
    }
}
