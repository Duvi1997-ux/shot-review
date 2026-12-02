import Foundation

// The versions of a video (v1, v2, …) and the notes carried from older versions to the newest one.
// Moved out of `HubService.swift` as it was; nothing here behaves differently.

extension HubService {
    // MARK: - Versions

    /// Finds the library film for a map's `previous` path (relative to the video's folder). Links only a
    /// video already in the library, or one with Shot Review data on disk (opened quietly). Refuses the
    /// video itself and any link that would close a loop, with a `previousIgnored` warning.
    func resolvePreviousVideo(
        _ previous: String,
        videoURL: URL,
        ownFilmId: UUID?
    ) async -> (filmId: UUID?, warning: VideoMapWarning?) {
        func ignored(_ why: String) -> (UUID?, VideoMapWarning?) {
            (nil, VideoMapWarning(code: "previousIgnored", message: "previous \"\(previous)\" was ignored: \(why)."))
        }
        let base = videoURL.deletingLastPathComponent()
        let target = (previous.hasPrefix("/") ? URL(fileURLWithPath: previous) : URL(fileURLWithPath: previous, relativeTo: base))
            .standardizedFileURL.path
        if target == videoURL.standardizedFileURL.path { return ignored("it is this video itself") }

        var previousId = films.first { $0.isVideo && $0.mainBlendPath == target }?.id
        if previousId == nil {
            guard VideoProbe.isVideoPath(target), FileManager.default.fileExists(atPath: target),
                  ((try? store.loadFilm(mainBlendPath: target)) ?? nil) != nil
            else { return ignored("that video is not in the library") }
            previousId = try? await openVideo(at: target, map: nil, focusUI: false, resolvePrevious: false).film.id
        }
        guard let previousId else { return ignored("that video could not be opened") }

        // Walk the older chain: it must never come back to this video.
        var visited: Set<UUID> = []
        var cursor: UUID? = previousId
        while let id = cursor {
            if id == ownFilmId || !visited.insert(id).inserted { return ignored("the versions would link in a loop") }
            cursor = films.first { $0.id == id }?.video?.previousFilmId
        }
        return (previousId, nil)
    }

    /// Notes from older versions still worth checking on this one, each with the frame of this video
    /// that shows the same picture. They stay in their owner's notes.json.
    ///
    /// The whole chain of older versions is walked (loop-safe), and only the newest version shows them:
    /// a version that has a newer one in the library hands its carried notes on. A note reopened on a
    /// version of another line (two versions made from the same one) stays on that line.
    public func carriedNotes(for filmId: UUID) -> [CarriedNote] {
        guard let film = films.first(where: { $0.id == filmId }), film.isVideo,
              !films.contains(where: { $0.id != filmId && $0.isVideo && $0.video?.previousFilmId == filmId })
        else { return [] }
        let older = VideoVersions.olderVersions(of: film, films: films)
        let line = Set(older.map(\.id)).union([filmId])
        var result: [CarriedNote] = []
        for owner in older.reversed() {
            let label = VideoVersions.label(of: owner)
            for note in notesByFilm[owner.id] ?? [] {
                guard VideoVersions.carriedStatuses.contains(note.status), !note.isUnconfirmedImport else { continue }
                if let shownOn = note.shownOnFilmId, !line.contains(shownOn),
                   VideoVersions.isSentFromNewerVersion(note, ownerId: owner.id, films: films) {
                    continue
                }
                let match = VideoVersions.match(for: note, in: film)
                result.append(CarriedNote(
                    note: note,
                    ownerFilmId: owner.id,
                    displayVideoFrame: match.frame,
                    fromLabel: label,
                    matched: match.matched
                ))
            }
        }
        return result
    }

    /// The carried note as it is sent from `filmId`: shown on that version, at its matching frame.
    static func shownHere(_ carried: CarriedNote, on filmId: UUID) -> Note {
        var note = carried.note
        note.shownOnFilmId = filmId
        note.shownOnVideoFrame = carried.displayVideoFrame
        return note
    }

    /// Duvan reopens a carried-over note while looking at the newer version: the same note (still in its
    /// owner's notes.json) becomes `.reopened` and remembers which video frame it is shown on, so sending
    /// it gives Claude that picture.
    @discardableResult
    public func reopenCarriedNote(noteId: UUID, onFilmId: UUID, reply: String? = nil) throws -> Note {
        guard let carried = carriedNotes(for: onFilmId).first(where: { $0.note.id == noteId }) else {
            throw HubServiceError.noteNotFound(noteId)
        }
        // A stuck note (sent, working, question) Claude isn't holding can be reopened too, as on its own version.
        let held = heldNoteIds(for: carried.ownerFilmId).contains(noteId)
        guard carried.note.canBeReopened(heldByClaude: held) else {
            throw HubServiceError.validationError(
                "Only a fixed, noted or won't-fix note, or a sent note Claude isn't working on, can be reopened."
            )
        }
        var updated = try updateNote(
            filmId: carried.ownerFilmId,
            noteId: noteId,
            request: UpdateNoteRequest(status: .reopened, reply: reply)
        )
        updated.shownOnFilmId = onFilmId
        updated.shownOnVideoFrame = carried.displayVideoFrame
        if !carried.matched, let shownOn = films.first(where: { $0.id == onFilmId }),
           let own = updated.videoSources?.first {
            // The same frame number was used, but its picture may come from another .blend: say so.
            let label = VideoVersions.label(of: shownOn)
            let ownName = (own.blend as NSString).lastPathComponent
            let there = Self.resolveVideoSources(film: shownOn, videoFrame: carried.displayVideoFrame, drawing: []).first
            let tail = there.map { "comes from \(($0.blend as NSString).lastPathComponent) f \($0.blendFrame)" } ?? "isn't mapped"
            updated.mapNotice = "\(ownName) isn't in \(label); \(label) f \(carried.displayVideoFrame) \(tail)"
        }
        guard let owner = films.first(where: { $0.id == carried.ownerFilmId }),
              var notes = notesByFilm[owner.id],
              let index = notes.firstIndex(where: { $0.id == noteId })
        else { throw HubServiceError.noteNotFound(noteId) }
        notes[index] = updated
        notesByFilm[owner.id] = notes
        try persistNotes(notes, film: owner)
        broadcast(.notesChanged(filmId: owner.id))
        return updated
    }

    /// Notes of older versions that were sent from `filmId`, so they are delivered through its channel
    /// (the same rule that keeps their own version from delivering them). Imported notes Duvan hasn't
    /// confirmed never reach Claude (S1).
    func notesDeliveredThrough(_ filmId: UUID) -> [(note: Note, ownerFilmId: UUID)] {
        films.flatMap { owner -> [(note: Note, ownerFilmId: UUID)] in
            guard owner.id != filmId else { return [] }
            return (notesByFilm[owner.id] ?? [])
                .filter {
                    $0.shownOnFilmId == filmId && !$0.isUnconfirmedImport
                        && VideoVersions.isSentFromNewerVersion($0, ownerId: owner.id, films: films)
                }
                .map { ($0, owner.id) }
        }
    }
}
