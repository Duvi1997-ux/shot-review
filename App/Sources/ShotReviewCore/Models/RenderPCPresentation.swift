import Foundation

// What the app shows for the render PC: pure mappings, so the views stay thin and these stay tested.

/// How a render PC state is coloured. The text always says the state too; the colour is never the only signal.
public enum RenderPCTone: Sendable, Equatable {
    case success, warning, problem, neutral
}

/// The extra button a render PC state offers beside **Check Again**.
public enum RenderPCFixAction: Sendable, Equatable {
    /// Reveal `Install Shot Review Jobs.cmd` in Finder.
    case showSetupFile
    /// Open the frames share's `smb://` address.
    case connectShare
}

public extension RenderPCState {
    var tone: RenderPCTone {
        switch self {
        case .ready: .success
        case .busy: .warning
        case .unreachable, .shamanOff: .problem
        case .workerAsleep, .needsSetup, .shareNotConnected: .neutral
        }
    }

    var fixAction: RenderPCFixAction? {
        switch self {
        case .needsSetup: .showSetupFile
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

    /// The right-hand progress text of a running job: the stage while one is set ("Sending scene 45%"),
    /// otherwise the ETA, otherwise nil (the view shows "Estimating…").
    public static func progressTrailingText(stage: String?, etaText: String?) -> String? {
        if let stage, !stage.isEmpty { return stage }
        return etaText
    }

    /// What VoiceOver reads for a job's kind, machine and stage, e.g. "Final render, Render PC, sending scene 45 percent".
    public static func jobSpeech(kind: RenderJobKind, target: RenderTarget, stage: String?) -> String {
        var parts = [kind == .final ? "Final render" : "Preview render"]
        if target == .renderPC { parts.append(target.displayName) }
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
