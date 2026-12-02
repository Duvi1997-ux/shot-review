import Foundation

/// What the error banner shows: what failed and what is safe (`message`), plus the underlying
/// system error (`detail`) as secondary text for when Duvan or Claude need to dig in.
struct AppErrorBanner: Equatable {
    let message: String
    let detail: String?
}

/// Every user action that can fail with a banner. One place maps each to its wording (ux-writing:
/// say what failed, what was kept, and what to do next).
enum AppFailure {
    case startHub
    case notABlendFile
    case notAVideoFile
    case openFilm
    case addExtraBlend
    case redetectShots
    case removeFilm
    case relinkFilm
    case relinkVideo
    case reloadVideo
    case saveNote
    case updateNote
    case saveVoiceNote
    case deleteNote
    case restoreDeletedNote
    case confirmImportedNotes
    case approveNote
    case reopenNote
    case archiveNote
    case archiveNotes
    case restoreArchivedNote
    case deleteArchivedNote
    case sendNotes
    case answerQuestion
    case changeShot
    case renameShot
    case splitShot
    case queuePreviews
    case rerenderAllShots
    case dismissSharedDatablocks
    case queueFinals
    case assembleFinalFilm
    case pauseRender
    case resumeRender
    case cancelRender
    case moveToThisMac
    case saveSettings

    var message: String {
        switch self {
        case .startHub:
            "Shot Review couldn't start its local hub, so Claude can't reach it. Your films and notes on disk are untouched. Quit and reopen Shot Review to try again."
        case .notABlendFile:
            "That isn't a .blend file or a film video. Choose a Blender .blend file, or an .mp4, .mov or .m4v video."
        case .notAVideoFile:
            "That isn't a video file. Choose the moved .mp4, .mov or .m4v video instead."
        case .openFilm:
            "The film couldn't be opened. The .blend file wasn't changed."
        case .addExtraBlend:
            "The extra .blend wasn't added. The film's shots and notes are unchanged."
        case .redetectShots:
            "Shots couldn't be detected again. The film keeps its current shots and notes."
        case .removeFilm:
            "The film wasn't removed from the library. Nothing on disk was changed."
        case .relinkFilm:
            "The film wasn't relinked. It still points to the old .blend, and its notes and renders are kept."
        case .relinkVideo:
            "The video wasn't located. It still points to the old file, and its notes are kept."
        case .reloadVideo:
            "The video is back but couldn't be loaded again. Its notes are kept on disk. Drop the video on Shot Review to try again."
        case .saveNote:
            "The note wasn't saved. It's still in the note field, so press Return to try again."
        case .updateNote:
            "The note's changes weren't saved. They're still in the note field, so press Return to try again."
        case .saveVoiceNote:
            "A voice note wasn't saved. Your other notes are unchanged; say it again or type it."
        case .deleteNote:
            "The note wasn't deleted. It's still in the list."
        case .restoreDeletedNote:
            "The deleted note couldn't be brought back. Your other notes are unchanged."
        case .confirmImportedNotes:
            "The imported notes weren't confirmed. They're still here, and Claude hasn't seen them."
        case .approveNote:
            "The note wasn't approved. It's still marked Fixed, so you can try again."
        case .reopenNote:
            "The note wasn't reopened. It keeps its current status, and your reply wasn't sent."
        case .archiveNote:
            "The note wasn't archived. It's still in the list."
        case .archiveNotes:
            "The notes weren't all archived. Any that weren't are still in the list."
        case .restoreArchivedNote:
            "The note couldn't be restored. It's still in the archive."
        case .deleteArchivedNote:
            "The note wasn't deleted. It's still in the archive."
        case .sendNotes:
            "The notes weren't sent to Claude. They're still here, so you can send them again."
        case .answerQuestion:
            "Your answer didn't reach Claude. The question is still open, so you can answer again."
        case .changeShot:
            "The shot change wasn't saved. The shot, its renders and its notes are as they were."
        case .renameShot:
            "The shot wasn't renamed. It keeps its old name, renders and notes."
        case .splitShot:
            "The shot wasn't split. It's still one shot, with its renders and notes."
        case .queuePreviews:
            "The previews weren't queued. Existing previews are still there, so you can try again."
        case .rerenderAllShots:
            "The shots weren't queued for new previews. Existing previews are still there."
        case .dismissSharedDatablocks:
            "The shared datablocks message couldn't be dismissed. Nothing else changed."
        case .queueFinals:
            "The final render wasn't queued. Earlier finals are still there, so you can try again."
        case .assembleFinalFilm:
            "The final film couldn't be assembled. The final shots and earlier film versions are untouched."
        case .pauseRender:
            "The render wasn't paused. It's still running."
        case .resumeRender:
            "The render didn't resume. Frames that were already rendered are kept."
        case .cancelRender:
            "The render wasn't stopped. It's still in the queue."
        case .moveToThisMac:
            "The render wasn't moved to this Mac. It stays on the render PC, so you can try again."
        case .saveSettings:
            "The setting wasn't saved. Settings went back to what was saved before."
        }
    }

    func banner(_ error: Error? = nil) -> AppErrorBanner {
        AppErrorBanner(message: message, detail: error?.localizedDescription)
    }
}
