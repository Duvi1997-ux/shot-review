import AppKit
import ShotReviewCore
import SwiftUI

struct RenderFinalSheetView: View {
    /// What the sheet knows about the render PC: its last status, and whether a check has finished
    /// (a finished check with no status means this build has no render PC).
    struct RenderPCAvailability: Equatable {
        let status: RenderPCStatus?
        let hasChecked: Bool
    }

    typealias Confirm = (
        _ renderAll: Bool,
        _ customRendersFolder: String?,
        _ renderWithUserAddons: Bool,
        _ renderOn: RenderTarget
    ) -> Void

    let film: Film
    let renderPC: RenderPCAvailability
    let onCheckRenderPC: () -> Void
    let onCancel: () -> Void
    let onConfirm: Confirm

    @State private var renderAllEnabled: Bool = false
    @State private var customRendersFolder: String?
    @State private var renderWithUserAddons: Bool
    @State private var renderOn: RenderTarget

    init(
        film: Film,
        defaultTarget: RenderTarget,
        renderPC: RenderPCAvailability,
        onCheckRenderPC: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping Confirm
    ) {
        self.film = film
        self.renderPC = renderPC
        self.onCheckRenderPC = onCheckRenderPC
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        _renderOn = State(initialValue: defaultTarget)
        let existingCustom = film.rendersFolder?.trimmingCharacters(in: .whitespacesAndNewlines)
        _customRendersFolder = State(initialValue: (existingCustom?.isEmpty == false) ? existingCustom : nil)
        _renderWithUserAddons = State(initialValue: film.renderWithUserAddons)
    }

    private var enabledShots: [Shot] {
        film.enabledShots
    }

    private var dirtyOrUnrenderedShots: [Shot] {
        enabledShots.filter(\.needsFinal)
    }

    private var shotsToRender: [Shot] {
        renderAllEnabled ? enabledShots : dirtyOrUnrenderedShots
    }

    private var totalFramesToRender: Int {
        shotsToRender.reduce(0) { $0 + $1.frameCount }
    }

    private var effectiveRendersURL: URL {
        if let custom = customRendersFolder, !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return URL(fileURLWithPath: film.folder, isDirectory: true)
            .appendingPathComponent("renders", isDirectory: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s16) {
            // Header
            VStack(alignment: .leading, spacing: Brand.Space.s4) {
                Text("Render final: \(film.name)")
                    .font(.headline)
                    .foregroundStyle(Brand.Colors.text)

                Text("Renders run in the background with the file's full-quality render settings and never touch your open Blender.")
                    .font(.callout)
                    .foregroundStyle(Brand.Colors.text2)
            }

            // Shots list + Render All toggle
            VStack(alignment: .leading, spacing: Brand.Space.s8) {
                HStack(alignment: .center) {
                    Text("Shots to Render")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Brand.Colors.text)

                    Spacer()

                    Toggle("Render all enabled shots", isOn: $renderAllEnabled)
                        .toggleStyle(.checkbox)
                        .font(.callout)
                        .foregroundStyle(Brand.Colors.text2)
                        .tint(Brand.Colors.accent)
                }

                if shotsToRender.isEmpty {
                    VStack(alignment: .leading, spacing: Brand.Space.s4) {
                        Text(enabledShots.count == 1
                            ? "The enabled shot already has an up-to-date final render."
                            : "All \(enabledShots.count) enabled shots already have up-to-date final renders.")
                            .font(.callout)
                            .foregroundStyle(Brand.Colors.text2)
                        Text("To render them again anyway, turn on \"Render all enabled shots\" above.")
                            .font(.caption)
                            .foregroundStyle(Brand.Colors.text2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Brand.Space.s12)
                    .brandRow(fill: Brand.Colors.bg)
                } else {
                    ScrollView {
                        VStack(spacing: Brand.Space.s4) {
                            ForEach(shotsToRender) { shot in
                                shotRow(shot)
                            }
                        }
                        .padding(Brand.Space.s8)
                    }
                    .frame(maxHeight: 180)
                    .brandRow(fill: Brand.Colors.bg)
                }

                // Totals readout
                HStack(spacing: Brand.Space.s12) {
                    Text("\(shotsToRender.count) of \(enabledShots.count) shots")
                        .font(Brand.Font.mono(11, weight: .medium))
                        .foregroundStyle(Brand.Colors.text)

                    Text("\(totalFramesToRender) frames")
                        .font(Brand.Font.mono(11, weight: .medium))
                        .foregroundStyle(Brand.Colors.accent)

                    Spacer()

                    Text("ProRes 422 HQ · \(film.frameRate.displayLabel)")
                        .font(Brand.Font.mono(11))
                        .foregroundStyle(Brand.Colors.text2)
                }
                .padding(.top, 2)
            }

            Divider()
                .overlay(Brand.Colors.line)

            // Destination renders/ folder
            VStack(alignment: .leading, spacing: Brand.Space.s8) {
                HStack {
                    Text("Destination Folder")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Brand.Colors.text)
                    Spacer()
                    if customRendersFolder != nil {
                        Button("Use Default") {
                            customRendersFolder = nil
                        }
                        .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                        .controlSize(.small)
                    }
                    Button("Choose…") {
                        chooseRendersFolder()
                    }
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                    .controlSize(.small)
                }

                HStack(spacing: Brand.Space.s8) {
                    Image(systemName: "folder")
                        .font(.callout)
                        .foregroundStyle(Brand.Colors.text2)
                        .accessibilityHidden(true)

                    Text(effectiveRendersURL.path)
                        .font(Brand.Font.mono(11))
                        .foregroundStyle(Brand.Colors.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(effectiveRendersURL.path)

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Brand.Space.s12)
                .padding(.vertical, Brand.Space.s8)
                .brandRow(fill: Brand.Colors.bg)

                Text("Each shot and the stitched film are saved with the next free _vNNN.mov suffix and never overwrite existing exports.")
                    .font(.caption)
                    .foregroundStyle(Brand.Colors.text2)
            }

            renderOnPicker

            // Per-film add-ons toggle
            VStack(alignment: .leading, spacing: Brand.Space.s4) {
                Toggle("Render with my add-ons", isOn: $renderWithUserAddons)
                    .toggleStyle(.checkbox)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Brand.Colors.text)
                    .tint(Brand.Colors.accent)

                Text("Off by default (--factory-startup) for faster, cleaner background renders. Enable if this film requires installed Blender add-ons at render time.")
                    .font(.caption)
                    .foregroundStyle(Brand.Colors.text2)
                    .padding(.leading, 20)
            }

            // Actions
            HStack {
                Button("Cancel", action: onCancel)
                    .buttonStyle(BrandGlassCapsuleButtonStyle())
                    .keyboardShortcut(.cancelAction)

                Spacer()

                Button {
                    onConfirm(renderAllEnabled, customRendersFolder, renderWithUserAddons, effectiveTarget)
                } label: {
                    Text(
                        shotsToRender.count == 1
                            ? "Render Final (1 Shot)"
                            : "Render Final (\(shotsToRender.count) Shots)"
                    )
                }
                .buttonStyle(BrandGlassPrimaryButtonStyle())
                .disabled(shotsToRender.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, Brand.Space.s4)
        }
        .padding(Brand.Space.s24)
        .frame(width: 520)
        .background(Brand.Colors.surface)
        .task {
            onCheckRenderPC()
        }
    }

    // MARK: - Render on

    /// The PC can take this final: it's ready or busy (finals wait in line there), or not checked yet
    /// (the queue checks again when the job starts and falls back to this Mac if it must).
    private var renderPCUsable: Bool {
        if let status = renderPC.status { return status.state.acceptsFinals }
        return !renderPC.hasChecked
    }

    private var effectiveTarget: RenderTarget {
        renderPCUsable ? renderOn : .thisMac
    }

    /// Why the PC can't be picked (and that this final renders here), or what it's doing now; nil when there's
    /// nothing to add.
    private var renderPCNote: String? {
        RenderPCPresentation.finalSheetNote(status: renderPC.status, hasChecked: renderPC.hasChecked)
    }

    private var renderOnPicker: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s4) {
            HStack {
                Text("Render on")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Brand.Colors.text)
                    // The picker beside it carries the same name for VoiceOver: read it once.
                    .accessibilityHidden(true)
                Spacer()
                Picker(
                    "Render on",
                    selection: Binding(get: { effectiveTarget }, set: { renderOn = $0 })
                ) {
                    ForEach(RenderTarget.allCases, id: \.self) { target in
                        Text(target.displayName).tag(target)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(!renderPCUsable)
            }

            if let renderPCNote {
                Text(renderPCNote)
                    .font(.caption)
                    .foregroundStyle(Brand.Colors.text)
            }
            // Which machine is quicker only matters while there is a choice.
            if renderPCUsable {
                Text(RenderPCPresentation.finalSheetCaption)
                    .font(.caption)
                    .foregroundStyle(Brand.Colors.text2)
            }
        }
    }

    @ViewBuilder
    private func shotRow(_ shot: Shot) -> some View {
        let needsFinal = shot.needsFinal
        HStack(spacing: Brand.Space.s8) {
            Circle()
                .fill(needsFinal ? Brand.Colors.accent : BrandChrome.Status.success)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)

            Text(shot.name)
                .font(.callout.weight(.medium))
                .foregroundStyle(Brand.Colors.text)
                .lineLimit(1)

            Text(shotStatusLabel(shot))
                .font(.caption2.weight(.medium))
                .foregroundStyle(needsFinal ? Brand.Colors.accent : Brand.Colors.text2)
                .padding(BrandChrome.Inset.badge)
                .brandBadge(fill: needsFinal ? Brand.Colors.accentSoft : Brand.Colors.raised)

            Spacer(minLength: Brand.Space.s8)

            Text("f \(shot.frameStart)–\(shot.frameEnd)")
                .font(Brand.Font.mono(11))
                .foregroundStyle(Brand.Colors.text2)

            Text("\(shot.frameCount)f")
                .font(Brand.Font.mono(11, weight: .medium))
                .foregroundStyle(Brand.Colors.text2)
                .frame(width: 44, alignment: .trailing)
        }
        .padding(.horizontal, Brand.Space.s8)
        .padding(.vertical, BrandChrome.Inset.controlVertical)
        .background(BrandChrome.rowShape().fill(Brand.Colors.surface))
    }

    private func shotStatusLabel(_ shot: Shot) -> String {
        if shot.finalRev == nil {
            return "No final yet"
        }
        if shot.dirtyFinal {
            return "Changed"
        }
        return "Final v\(shot.finalRev ?? 1)"
    }

    private func chooseRendersFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Renders Folder"
        panel.prompt = "Select Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if FileManager.default.fileExists(atPath: effectiveRendersURL.path) {
            panel.directoryURL = effectiveRendersURL
        } else {
            panel.directoryURL = URL(fileURLWithPath: film.folder, isDirectory: true)
        }

        if panel.runModal() == .OK, let selected = panel.url {
            let defaultPath = URL(fileURLWithPath: film.folder, isDirectory: true)
                .appendingPathComponent("renders", isDirectory: true)
                .standardizedFileURL.path
            let chosenPath = selected.standardizedFileURL.path
            customRendersFolder = (chosenPath == defaultPath) ? nil : chosenPath
        }
    }
}
