import Foundation

// What the app shows for the render PC: pure mappings, so the views stay thin and these stay tested.

/// How a render PC state is coloured. The text always says the state too; the colour is never the only signal.
public enum RenderPCTone: Sendable, Equatable {
    case success, warning, problem, neutral
}

/// The extra button a render PC state offers beside **Check Again**.
public enum RenderPCFixAction: Sendable, Equatable {
    /// Select the installer's files (`RenderPCPresentation.setupFileNames`) in Finder.
    case showSetupFolder
    /// Open the frames share's `smb://` address.
    case connectShare
}

public extension RenderPCState {
    var tone: RenderPCTone {
        switch self {
        case .ready: .success
        case .busy, .workerAsleep, .needsSetup, .shareNotConnected: .warning
        case .unreachable, .shamanOff: .problem
        }
    }

    var fixAction: RenderPCFixAction? {
        switch self {
        case .needsSetup: .showSetupFolder
        case .shareNotConnected: .connectShare
        default: nil
        }
    }

    /// Whether a final can be sent to the PC now. A busy PC still takes finals: they wait in line there.
    var acceptsFinals: Bool {
        self == .ready || self == .busy
    }
}

public enum RenderPCPresentation {
    /// Shown when this build's hub has no render PC lane.
    public static let unavailableText = "Render PC isn't available in this version of Shot Review."
    public static let checkingText = "Checking the render PC…"
    public static let fallbackFooter =
        "If the render PC can't be used, the job renders on this Mac and tells you. A final waits in line when the PC is busy."
    public static let finalSheetCaption =
        "Fast EEVEE finals are usually quicker on this Mac. Cycles finals are quicker on the render PC."

    /// The files the render PC's one-time setup needs, all from the bundled `render-pc` folder. The installer
    /// stops when one of them isn't next to it, so they are shown (and copied) together.
    public static let setupFileNames = [
        "Install Shot Review Jobs.cmd", "install-shotreview-jobs.ps1", "shotreview_render.js", "shotreview_cleanup.js",
    ]

    /// Where the setup files are in this copy of Shot Review; empty unless every one of them is there.
    public static func setupFileURLs() -> [URL] {
        let urls = setupFileNames.compactMap { AppPaths.scriptURL(named: "render-pc/\($0)") }
        return urls.count == setupFileNames.count ? urls : []
    }

    /// The status row's text: "Checking…" while a check runs (even over an older answer), else the status.
    public static func statusText(status: RenderPCStatus?, hasChecked: Bool, isChecking: Bool) -> String {
        if isChecking { return checkingText }
        if let status { return status.detail }
        return hasChecked ? unavailableText : checkingText
    }

    /// The final sheet's line under **Render on**: nil when the PC is ready; otherwise what it's doing, and
    /// when it can't take this final, that it renders on this Mac.
    public static func finalSheetNote(status: RenderPCStatus?, hasChecked: Bool) -> String? {
        guard let status else {
            return hasChecked ? "\(unavailableText) \(finalOnThisMac)" : checkingText
        }
        switch status.state {
        case .ready: return nil
        case .busy: return status.detail
        default: return "\(status.detail) \(finalOnThisMac)"
        }
    }

    static let finalOnThisMac = "This final will render on this Mac."

    /// The right-hand progress text of a running job: the stage while one is set ("Sending scene 45%"),
    /// otherwise the ETA, otherwise nil (the view shows "Estimating…").
    public static func progressTrailingText(stage: String?, etaText: String?) -> String? {
        if let stage, !stage.isEmpty { return stage }
        return etaText
    }

    /// What VoiceOver reads for a job's kind, version, machine (or, on this Mac, its priority) and stage,
    /// e.g. "Final render version 2, Render PC, sending scene 45 percent".
    public static func jobSpeech(
        kind: RenderJobKind, revision: Int? = nil, target: RenderTarget, priority: RenderPriority? = nil, stage: String?
    ) -> String {
        var kindText = kind == .final ? "Final render" : "Preview render"
        if let revision { kindText += " version \(revision)" }
        var parts = [kindText]
        if target == .renderPC {
            parts.append(target.displayName)
        } else if let priority {
            parts.append("\(priority.displayName) priority")
        }
        if let stage, !stage.isEmpty {
            let spoken = stage.replacingOccurrences(of: "%", with: " percent")
            parts.append(spoken.prefix(1).lowercased() + spoken.dropFirst())
        }
        return parts.joined(separator: ", ")
    }
}

/// Latest wins: each request takes a token, and only the newest token's answer is applied.
/// An older answer that arrives late is dropped (it would overwrite a newer one).
public struct LatestRequestGate: Sendable {
    private var latest = 0

    public init() {}

    public mutating func begin() -> Int {
        latest += 1
        return latest
    }

    public func isLatest(_ token: Int) -> Bool {
        token == latest
    }
}

/// Editing the render PC's address or frames share in Settings.
public enum RenderPCFieldEditing {
    /// A field saves only a real change, and never while its previous save is still on its way
    /// (Return starts a save, and the focus loss right after it must not start a second one).
    public static func shouldSave(draft: String, saved: String, inFlight: Bool) -> Bool {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return !inFlight && !trimmed.isEmpty && trimmed != saved
    }

    /// What the field shows once a save answers: the value the hub saved (which, for a rejected value,
    /// is the old one), unless the user kept typing meanwhile.
    public static func draftAfterSave(submitted: String, currentDraft: String, saved: String) -> String {
        currentDraft.trimmingCharacters(in: .whitespacesAndNewlines) == submitted ? saved : currentDraft
    }
}
