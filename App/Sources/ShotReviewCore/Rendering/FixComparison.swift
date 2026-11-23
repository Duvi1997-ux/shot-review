import Foundation

/// Resolution state for comparing a fixed note's Before vs After preview frame (SPEC §10).
public enum FixComparisonStatus: Equatable, Hashable, Sendable {
    case ready(beforeURL: URL?, afterURL: URL, beforeRev: Int, afterRev: Int)
    case rendering(progress: Double?, shotName: String)
    case needsPreview(shotName: String)
}

/// Resolved Before/After image URLs and render status for a single fixed note.
public struct FixComparisonState: Equatable, Hashable, Sendable {
    public let noteId: UUID
    public let shotId: UUID
    public let shotName: String
    public let blendFrame: Int
    public let beforeRev: Int
    public let afterRev: Int?
    public let beforeImageURL: URL?
    public let afterImageURL: URL?
    public let activeJob: RenderJob?
    public let status: FixComparisonStatus

    public init(
        noteId: UUID,
        shotId: UUID,
        shotName: String,
        blendFrame: Int,
        beforeRev: Int,
        afterRev: Int?,
        beforeImageURL: URL?,
        afterImageURL: URL?,
        activeJob: RenderJob?,
        status: FixComparisonStatus
    ) {
        self.noteId = noteId
        self.shotId = shotId
        self.shotName = shotName
        self.blendFrame = blendFrame
        self.beforeRev = beforeRev
        self.afterRev = afterRev
        self.beforeImageURL = beforeImageURL
        self.afterImageURL = afterImageURL
        self.activeJob = activeJob
        self.status = status
    }

    public var isReady: Bool {
        if case .ready = status { return true }
        return false
    }
}

/// Resolves exact Before/After PNG frame paths and render readiness for Check Fixes (SPEC §10).
public enum FixComparisonResolver {
    public static func resolve(
        note: Note,
        shot: Shot?,
        film: Film,
        activeJobs: [RenderJob]
    ) -> FixComparisonState {
        let fm = FileManager.default
        let shotName = shot?.name ?? "Shot"

        // 1. Before image: exact preview frame on `note.madeOnRev`, falling back to `notes/<noteId>-clean.png`.
        let beforeCandidate = AppPaths.shotFramePNGURL(
            forMainBlendPath: film.mainBlendPath,
            shotId: note.shotId,
            kind: .preview,
            revision: note.madeOnRev,
            blendFrame: note.blendFrame
        )
        let cleanFallback = AppPaths.noteCleanPNGURL(
            forMainBlendPath: film.mainBlendPath,
            noteId: note.id
        )

        let beforeImageURL: URL?
        if fm.fileExists(atPath: beforeCandidate.path) {
            beforeImageURL = beforeCandidate
        } else if fm.fileExists(atPath: cleanFallback.path) {
            beforeImageURL = cleanFallback
        } else {
            beforeImageURL = nil
        }

        // 2. The preview recorded as showing this fix (`fixedInRev`) wins, even if the shot changed again since.
        //    Only a value recorded from a finished preview counts; older builds stored the revision at
        //    fix time, which can be a render without the fix (B8).
        if let fixedRev = note.fixedInRev, note.fixedInRevRendered == true, fixedRev > note.madeOnRev {
            let fixedCandidate = AppPaths.shotFramePNGURL(
                forMainBlendPath: film.mainBlendPath,
                shotId: note.shotId,
                kind: .preview,
                revision: fixedRev,
                blendFrame: note.blendFrame
            )
            if fm.fileExists(atPath: fixedCandidate.path) {
                return FixComparisonState(
                    noteId: note.id,
                    shotId: note.shotId,
                    shotName: shotName,
                    blendFrame: note.blendFrame,
                    beforeRev: note.madeOnRev,
                    afterRev: fixedRev,
                    beforeImageURL: beforeImageURL,
                    afterImageURL: fixedCandidate,
                    activeJob: nil,
                    status: .ready(
                        beforeURL: beforeImageURL,
                        afterURL: fixedCandidate,
                        beforeRev: note.madeOnRev,
                        afterRev: fixedRev
                    )
                )
            }
        }

        // 3. Otherwise, check if a newer preview render for this shot is currently running or queued.
        let matchingJobs = activeJobs.filter { job in
            job.filmId == film.id &&
            job.shotId == note.shotId &&
            job.kind == .preview &&
            (job.status == .running || job.status == .queued)
        }
        let activeJob = matchingJobs.first(where: { $0.status == .running }) ?? matchingJobs.first

        if let activeJob {
            let progress: Double? = activeJob.status == .running ? activeJob.progress : nil
            return FixComparisonState(
                noteId: note.id,
                shotId: note.shotId,
                shotName: shotName,
                blendFrame: note.blendFrame,
                beforeRev: note.madeOnRev,
                afterRev: nil,
                beforeImageURL: beforeImageURL,
                afterImageURL: nil,
                activeJob: activeJob,
                status: .rendering(progress: progress, shotName: shotName)
            )
        }

        // 4. After image: ONLY valid when shot has a newer, clean preview revision AND the exact PNG exists.
        if let shot,
           let previewRev = shot.previewRev,
           previewRev > note.madeOnRev,
           !shot.dirtyPreview {
            let afterCandidate = AppPaths.shotFramePNGURL(
                forMainBlendPath: film.mainBlendPath,
                shotId: note.shotId,
                kind: .preview,
                revision: previewRev,
                blendFrame: note.blendFrame
            )
            if fm.fileExists(atPath: afterCandidate.path) {
                return FixComparisonState(
                    noteId: note.id,
                    shotId: note.shotId,
                    shotName: shotName,
                    blendFrame: note.blendFrame,
                    beforeRev: note.madeOnRev,
                    afterRev: previewRev,
                    beforeImageURL: beforeImageURL,
                    afterImageURL: afterCandidate,
                    activeJob: nil,
                    status: .ready(
                        beforeURL: beforeImageURL,
                        afterURL: afterCandidate,
                        beforeRev: note.madeOnRev,
                        afterRev: previewRev
                    )
                )
            }
        }

        return FixComparisonState(
            noteId: note.id,
            shotId: note.shotId,
            shotName: shotName,
            blendFrame: note.blendFrame,
            beforeRev: note.madeOnRev,
            afterRev: nil,
            beforeImageURL: beforeImageURL,
            afterImageURL: nil,
            activeJob: nil,
            status: .needsPreview(shotName: shotName)
        )
    }
}
