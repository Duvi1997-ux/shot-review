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
    public static let unavailableText = "Not available in this build."
    public static let checkingText = "Checking the render PC…"
    public static let fallbackFooter = "If the render PC can't be reached, the job renders on this Mac and tells you."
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
