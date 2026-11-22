import AppKit
import ShotReviewCore
import SwiftUI

/// Toolbar status pill showing live Claude connection state from Hub facts only (SPEC §11.2).
struct ClaudeStatePillView: View {
    let state: ClaudeConnectionState
    let onTap: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var label: String {
        switch state {
        case .waiting: "Claude waiting"
        case .working: "Claude working"
        case .disconnected: "No Claude connected"
        }
    }

    private var dotColor: Color {
        switch state {
        case .waiting: Color(nsColor: .brandDynamic(dark: BrandAccent.green.dark, light: BrandAccent.green.light))
        case .working: Brand.Colors.accent
        case .disconnected: Brand.Colors.text3
        }
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: Brand.Space.s8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
                Text(label)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(state == .disconnected ? Brand.Colors.text2 : Brand.Colors.text)
            }
            .padding(.horizontal, Brand.Space.s12)
            .padding(.vertical, 6)
            .background(Capsule().fill(Brand.Colors.raised))
            .overlay(Capsule().strokeBorder(Brand.Colors.line, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(BrandMotion.panel(reduceMotion: reduceMotion), value: state)
        .help("Click for instructions to connect a Claude Code chat")
        .accessibilityLabel(label)
    }
}

/// Sheet shown when clicking the Claude state pill (SPEC §11.2).
struct ClaudeConnectSheet: View {
    let film: Film
    let state: ClaudeConnectionState
    let onDismiss: () -> Void

    @State private var didCopy = false
    @State private var openError: String?
    @State private var isOpeningClaude = false

    private var promptText: String {
        "Open \(film.mainBlendPath) in Shot Review and wait for my notes"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s16) {
            HStack(spacing: Brand.Space.s8) {
                Image(systemName: "bubble.left.and.text.bubble.right")
                    .font(.title3)
                    .foregroundStyle(Brand.Colors.accent)
                Text("Connect Claude")
                    .font(.headline)
                    .foregroundStyle(Brand.Colors.text)
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(BrandCircleIconButtonStyle(size: 26))
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close")
            }

            Text("Open a Claude chat and say:")
                .font(.callout)
                .foregroundStyle(Brand.Colors.text2)

            Text(promptText)
                .font(Brand.Font.mono(12))
                .foregroundStyle(Brand.Colors.text)
                .textSelection(.enabled)
                .padding(Brand.Space.s12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .brandField()

            if let openError {
                Text(openError)
                    .font(.caption)
                    .foregroundStyle(Color.red)
            }

            HStack(spacing: Brand.Space.s12) {
                Button {
                    copyPrompt()
                } label: {
                    Label(didCopy ? "Copied" : "Copy", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(BrandCapsuleSecondaryButtonStyle())

                Button {
                    openClaudeApp()
                } label: {
                    Label("Open Claude", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(BrandGlassPrimaryButtonStyle())
                .disabled(isOpeningClaude)

                Spacer()

                Button("Done", action: onDismiss)
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
            }
        }
        .padding(Brand.Space.s24)
        .frame(width: 500)
        .background(Brand.Colors.surface)
    }

    private func copyPrompt() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(promptText, forType: .string)
        didCopy = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            didCopy = false
        }
    }

    private func openClaudeApp() {
        openError = nil
        isOpeningClaude = true

        Task {
            defer { isOpeningClaude = false }
            let bundleId = await Task.detached(priority: .userInitiated) {
                Self.resolveClaudeBundleId()
            }.value

            if let bundleId,
               let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                do {
                    _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
                    onDismiss()
                } catch {
                    openError = "Could not launch Claude: \(error.localizedDescription)"
                }
            } else {
                openError = "Claude app was not found on this Mac. Paste the prompt into any Claude Code chat."
            }
        }
    }

    private nonisolated static func resolveClaudeBundleId() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "id of app \"Claude\""]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            let bundleId = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (bundleId?.isEmpty == false) ? bundleId : nil
        } catch {
            return nil
        }
    }
}
