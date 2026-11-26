import AppKit
import ShotReviewCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Bindable var viewModel: AppViewModel

    @State private var setupSnapshot: SetupSnapshot?
    @State private var isCheckingSetup = false
    @State private var runningAction: SetupActionKind?
    @State private var setupFeedbackMessage: String?
    @State private var setupFeedbackIsWarning = false
    @State private var fallbackJSONSnippet: String?
    @State private var showingFallbackJSONSheet = false
    @State private var cleanupTargetReport: FilmStorageReport?
    @State private var cleanupBannerMessage: String?
    @State private var isCleaningUp = false
    @State private var renderPCAddressDraft = ""
    @State private var renderPCShareDraft = ""
    @State private var renderPCAddressError: String?
    @State private var renderPCShareError: String?
    @FocusState private var focusedRenderPCField: RenderPCField?
    /// Fields whose save is on its way to the hub.
    @State private var savingRenderPCFields: Set<RenderPCField> = []

    private enum RenderPCField: Hashable {
        case address
        case share
    }

    private enum SetupActionKind: Equatable {
        case mcp
        case skill
        case blenderAddon
    }

    private static let resolutionOptions: [Int] = [25, 50, 75, 100]

    var body: some View {
        // The Settings window (M2): a grouped Form, opened by Shot Review > Settings… (⌘,).
        Form {
            claudeAndBlenderSetupSection
            blenderSection
            previewDefaultsSection
            renderPrioritySection
            renderOnSection
            voiceNotesSection
            storageSection
            hubDiagnosticsSection
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Brand.Colors.bg)
        .frame(minWidth: 600, idealWidth: 680, minHeight: 520, idealHeight: 760)
        .task {
            await refreshAll()
        }
        .onAppear {
            syncRenderPCDrafts()
        }
        .onDisappear {
            // Closing the window with a field still focused saves it too (⌘W doesn't move the focus).
            commitRenderPCAddress()
            commitRenderPCShare()
        }
        .onChange(of: viewModel.settings.renderPC) { _, _ in
            syncRenderPCDrafts()
        }
        .onChange(of: focusedRenderPCField) { previous, _ in
            // Leaving a field saves it, like pressing Return.
            switch previous {
            case .address: commitRenderPCAddress()
            case .share: commitRenderPCShare()
            case nil: break
            }
        }
        .onChange(of: viewModel.settings.blenderPath) { _, _ in
            Task {
                await refreshSetupChecks()
            }
        }
        .onChange(of: viewModel.films.count) { _, _ in
            viewModel.refreshStorageReports()
        }
        .sheet(isPresented: $showingFallbackJSONSheet) {
            if let snippet = fallbackJSONSnippet {
                MCPFallbackJSONSheet(
                    jsonSnippet: snippet,
                    claudeJSONPath: SetupEnvironment.live(blenderPath: viewModel.settings.blenderPath).claudeJSONURL.path,
                    onDismiss: { showingFallbackJSONSheet = false }
                )
            }
        }
        .sheet(item: $cleanupTargetReport) { report in
            CleanupConfirmationSheet(
                report: report,
                isCleaningUp: isCleaningUp,
                onCancel: { cleanupTargetReport = nil },
                onConfirm: { items in
                    Task {
                        isCleaningUp = true
                        let result = await viewModel.cleanupFilmItems(items)
                        isCleaningUp = false
                        cleanupTargetReport = nil
                        let formatted = Self.formatBytes(result.reclaimedBytes)
                        let moved = "Moved \(Self.itemCount(result.trashedCount)) to the Trash and freed \(formatted)."
                        if result.failures.isEmpty {
                            cleanupBannerMessage = moved
                        } else {
                            let failed = result.failures.count
                            cleanupBannerMessage = moved + " \(Self.itemCount(failed)) couldn't be moved, so \(failed == 1 ? "it's" : "they're") still in place."
                        }
                    }
                }
            )
        }
    }

    // MARK: - Section 1: Claude & Blender Setup

    private var claudeAndBlenderSetupSection: some View {
        Section {
            if let message = setupFeedbackMessage {
                HStack(spacing: Brand.Space.s8) {
                    Image(systemName: setupFeedbackIsWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(setupFeedbackIsWarning ? BrandChrome.Status.warning : BrandChrome.Status.success)
                        .accessibilityHidden(true)
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(Brand.Colors.text)
                    Spacer(minLength: 0)
                    if fallbackJSONSnippet != nil {
                        Button("Show JSON…") {
                            showingFallbackJSONSheet = true
                        }
                        .controlSize(.small)
                    }
                    Button {
                        setupFeedbackMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption)
                    }
                    .buttonStyle(BrandCircleIconButtonStyle(size: 22))
                    .help("Dismiss message")
                    .accessibilityLabel("Dismiss message")
                }
            }

            SetupCheckRow(
                title: "MCP server registered",
                subtitle: "~/.claude.json",
                status: setupSnapshot?.mcpServer,
                actionTitle: buttonTitle(for: setupSnapshot?.mcpServer, installLabel: "Connect"),
                isWorking: runningAction == .mcp,
                workingLabel: "Verifying…",
                isDisabled: runningAction != nil,
                onAction: { runMCPInstall() }
            )

            SetupCheckRow(
                title: "Skill installed",
                subtitle: "~/.claude/skills/shot-review/SKILL.md",
                status: setupSnapshot?.skill,
                actionTitle: buttonTitle(for: setupSnapshot?.skill, installLabel: "Install"),
                isWorking: runningAction == .skill,
                workingLabel: "Installing…",
                isDisabled: runningAction != nil,
                onAction: { runSkillInstall() }
            )

            SetupCheckRow(
                title: "Blender add-on installed",
                subtitle: "Shot Review Bridge (\(setupSnapshot?.blenderVersion ?? "5.2"))",
                status: setupSnapshot?.blenderAddon,
                actionTitle: buttonTitle(for: setupSnapshot?.blenderAddon, installLabel: "Install"),
                isWorking: runningAction == .blenderAddon,
                workingLabel: "Installing…",
                isDisabled: runningAction != nil,
                onAction: { runBlenderAddonInstall() }
            )
        } header: {
            HStack {
                Label("Claude & Blender Setup", systemImage: "sparkles")
                Spacer()
                Button {
                    Task { await refreshSetupChecks() }
                } label: {
                    Label("Re-check", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(isCheckingSetup || runningAction != nil)
            }
        } footer: {
            Text("Start a new Claude chat after connecting so Claude Code picks up the MCP server.")
                .font(.callout)
                .foregroundStyle(Brand.Colors.text2)
        }
    }

    // MARK: - Section 2: Blender Executable

    private var blenderSection: some View {
        Section {
            LabeledContent {
                Button("Choose…") {
                    chooseBlenderExecutable()
                }
                .controlSize(.small)
            } label: {
                VStack(alignment: .leading, spacing: Brand.Space.s4) {
                    Text(viewModel.settings.blenderPath)
                        .font(Brand.Font.mono(12))
                        .foregroundStyle(Brand.Colors.text)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(viewModel.settings.blenderPath)

                    if let fullVer = setupSnapshot?.blenderFullVersion {
                        Text("Blender \(fullVer)")
                            .font(Brand.Font.mono(11, weight: .medium))
                            .foregroundStyle(Brand.Colors.accent)
                    } else if !FileManager.default.isExecutableFile(atPath: viewModel.settings.blenderPath) {
                        Label("Blender isn't at this path. Choose it again.", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(BrandChrome.Status.destructive)
                    }
                }
            }
        } header: {
            Label("Blender", systemImage: "cube")
        }
    }

    // MARK: - Section 3: Preview Defaults

    private var previewDefaultsSection: some View {
        Section {
            Picker(
                "Engine",
                selection: Binding(
                    get: { viewModel.settings.defaultPreviewSettings.engine },
                    set: { newEngine in
                        var preview = viewModel.settings.defaultPreviewSettings
                        preview.engine = newEngine
                        viewModel.updateSettings(PatchSettingsRequest(defaultPreviewSettings: preview))
                    }
                )
            ) {
                ForEach(PreviewEngine.allCases, id: \.self) { engine in
                    Text(engine.displayName).tag(engine)
                }
            }
            .pickerStyle(.segmented)

            Picker(
                "Resolution",
                selection: Binding(
                    get: { nearestResolutionOption(viewModel.settings.defaultPreviewSettings.percent) },
                    set: { newPercent in
                        var preview = viewModel.settings.defaultPreviewSettings
                        preview.percent = newPercent
                        viewModel.updateSettings(PatchSettingsRequest(defaultPreviewSettings: preview))
                    }
                )
            ) {
                ForEach(Self.resolutionOptions, id: \.self) { pct in
                    Text("\(pct)%").tag(pct)
                }
            }
            .pickerStyle(.segmented)

            Stepper(
                value: Binding(
                    get: { max(4, min(128, viewModel.settings.defaultPreviewSettings.samples)) },
                    set: { newSamples in
                        var preview = viewModel.settings.defaultPreviewSettings
                        preview.samples = newSamples
                        viewModel.updateSettings(PatchSettingsRequest(defaultPreviewSettings: preview))
                    }
                ),
                in: 4...128,
                step: 4
            ) {
                LabeledContent("Samples") {
                    Text("\(viewModel.settings.defaultPreviewSettings.samples)")
                        .font(Brand.Font.mono(13, weight: .semibold))
                        .foregroundStyle(Brand.Colors.text)
                }
            }
        } header: {
            Label("Preview Defaults", systemImage: "eye")
        }
    }

    // MARK: - Section 4: Render Priority

    private var renderPrioritySection: some View {
        Section {
            Picker(
                "Preview renders",
                selection: Binding(
                    get: { viewModel.settings.previewPriority },
                    set: { newPriority in
                        viewModel.updateSettings(PatchSettingsRequest(previewPriority: newPriority))
                    }
                )
            ) {
                ForEach(RenderPriority.allCases, id: \.self) { priority in
                    Text(priority.displayName).tag(priority)
                }
            }
            .pickerStyle(.segmented)

            Picker(
                "Final renders",
                selection: Binding(
                    get: { viewModel.settings.finalPriority },
                    set: { newPriority in
                        viewModel.updateSettings(PatchSettingsRequest(finalPriority: newPriority))
                    }
                )
            ) {
                ForEach(RenderPriority.allCases, id: \.self) { priority in
                    Text(priority.displayName).tag(priority)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Label("Render Priority", systemImage: "gauge.with.dots.needle.33percent")
        } footer: {
            Text("Background priority runs Blender under `taskpolicy -b` so your Mac stays responsive while rendering.")
                .font(.caption)
                .foregroundStyle(Brand.Colors.text2)
        }
    }

    // MARK: - Section 5: Render On

    private var renderOnSection: some View {
        Section {
            Picker(
                "Preview renders",
                selection: Binding(
                    get: { viewModel.settings.previewTarget },
                    set: { viewModel.updateSettings(PatchSettingsRequest(previewTarget: $0)) }
                )
            ) {
                ForEach(RenderTarget.allCases, id: \.self) { target in
                    Text(target.displayName).tag(target)
                }
            }
            .pickerStyle(.segmented)
            // The Render Priority section above has rows with the same visible names.
            .accessibilityLabel("Render on, preview renders")

            Picker(
                "Final renders",
                selection: Binding(
                    get: { viewModel.settings.finalTarget },
                    set: { viewModel.updateSettings(PatchSettingsRequest(finalTarget: $0)) }
                )
            ) {
                ForEach(RenderTarget.allCases, id: \.self) { target in
                    Text(target.displayName).tag(target)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Render on, final renders")

            RenderPCStatusRow(
                status: viewModel.renderPCStatus,
                hasChecked: viewModel.hasCheckedRenderPC,
                isChecking: viewModel.isCheckingRenderPC,
                setupFileURLs: Self.renderPCSetupFileURLs,
                onCheckAgain: { viewModel.refreshRenderPCStatus() },
                onShowSetupFolder: { urls in NSWorkspace.shared.activateFileViewerSelecting(urls) },
                onConnectShare: { connectRenderPCShare() }
            )

            VStack(alignment: .leading, spacing: Brand.Space.s4) {
                LabeledContent("Address") {
                    TextField("Address", text: $renderPCAddressDraft, prompt: Text(verbatim: "http://render-pc:8080"))
                        .labelsHidden()
                        .font(Brand.Font.mono(12))
                        .multilineTextAlignment(.trailing)
                        .focused($focusedRenderPCField, equals: .address)
                        .onSubmit {
                            // Return saves and leaves the field; the focus change that follows finds the save
                            // in flight and doesn't start a second one.
                            commitRenderPCAddress()
                            focusedRenderPCField = nil
                        }
                }
                if let renderPCAddressError {
                    RenderPCFieldError(message: renderPCAddressError)
                }
            }

            VStack(alignment: .leading, spacing: Brand.Space.s4) {
                LabeledContent("Frames share") {
                    TextField("Frames share", text: $renderPCShareDraft, prompt: Text(verbatim: "/Volumes/Renders"))
                        .labelsHidden()
                        .font(Brand.Font.mono(12))
                        .multilineTextAlignment(.trailing)
                        .focused($focusedRenderPCField, equals: .share)
                        .onSubmit {
                            commitRenderPCShare()
                            focusedRenderPCField = nil
                        }
                }
                if let renderPCShareError {
                    RenderPCFieldError(message: renderPCShareError)
                }
            }
        } header: {
            Label("Render On", systemImage: "desktopcomputer")
        } footer: {
            Text(RenderPCPresentation.fallbackFooter)
                .font(.caption)
                .foregroundStyle(Brand.Colors.text2)
        }
    }

    // MARK: - Section 6: Voice Notes

    private var voiceNotesSection: some View {
        Section {
            Stepper(
                value: Binding(
                    get: { viewModel.settings.voiceNoteReactionDelay },
                    set: { newDelay in
                        // Whole tenths, so stepping up and down lands on the same values.
                        let tenths = (newDelay * 10).rounded() / 10
                        viewModel.updateSettings(PatchSettingsRequest(voiceReactionDelay: tenths))
                    }
                ),
                in: VoiceNoteTiming.reactionDelayRange,
                step: 0.1
            ) {
                HStack {
                    Text("Pin notes earlier by")
                    Spacer()
                    Text(String(format: "%.1f s", viewModel.settings.voiceNoteReactionDelay))
                        .font(Brand.Font.mono(13, weight: .semibold))
                        .foregroundStyle(Brand.Colors.text)
                }
            }
            .accessibilityValue(String(format: "%.1f seconds", viewModel.settings.voiceNoteReactionDelay))
        } header: {
            Label("Voice Notes", systemImage: "mic")
        } footer: {
            Text("Turn voice notes on with the mic button beside Play, or press V. While the film plays, what you say becomes draft notes on the frames you were watching; a one-second pause starts a new note. Each note is pinned a little before your first word, because you see something before you start talking. Speech is recognized on this Mac and nothing is sent to Claude until you press Send.")
                .font(.caption)
                .foregroundStyle(Brand.Colors.text2)
        }
    }

    // MARK: - Section 7: Storage & Clean-Up

    private var storageSection: some View {
        Section {
            if let cleanupBannerMessage {
                HStack(spacing: Brand.Space.s8) {
                    Image(systemName: "trash")
                        .foregroundStyle(Brand.Colors.accent)
                        .accessibilityHidden(true)
                    Text(cleanupBannerMessage)
                        .font(.callout)
                        .foregroundStyle(Brand.Colors.text)
                    Spacer()
                    Button {
                        self.cleanupBannerMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption)
                    }
                    .buttonStyle(BrandCircleIconButtonStyle(size: 22))
                    .help("Dismiss cleanup message")
                    .accessibilityLabel("Dismiss cleanup message")
                }
            }

            if viewModel.films.isEmpty {
                Text("No films in your library yet. Open a .blend file to track its .shotreview/ cache size.")
                    .font(.callout)
                    .foregroundStyle(Brand.Colors.text2)
            } else {
                ForEach(viewModel.storageReports) { report in
                    HStack(spacing: Brand.Space.s12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(report.filmName)
                                .font(.body.weight(.medium))
                                .foregroundStyle(Brand.Colors.text)
                            Text(report.dataDir.path)
                                .font(Brand.Font.mono(11))
                                .foregroundStyle(Brand.Colors.text2)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(report.dataDir.path)
                        }

                        Spacer()

                        VStack(alignment: .trailing, spacing: 2) {
                            Text(Self.formatBytes(report.totalBytes))
                                .font(Brand.Font.mono(12, weight: .medium))
                                .foregroundStyle(Brand.Colors.text)
                            if report.reclaimableBytes > 0 {
                                Text("\(Self.formatBytes(report.reclaimableBytes)) can be freed (\(Self.itemCount(report.reclaimableItems.count)))")
                                    .font(.caption)
                                    .foregroundStyle(Brand.Colors.accent)
                            } else {
                                Text("Up to date")
                                    .font(.caption)
                                    .foregroundStyle(Brand.Colors.text2)
                            }
                        }

                        Button("Clean Up…") {
                            cleanupTargetReport = report
                        }
                        .controlSize(.small)
                        .disabled(report.reclaimableItems.isEmpty)
                    }
                }
            }
        } header: {
            HStack {
                Label("Storage", systemImage: "internaldrive")
                Spacer()
                Button {
                    viewModel.refreshStorageReports()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
            }
        }
    }

    // MARK: - Section 8: Hub Diagnostics

    private var hubDiagnosticsSection: some View {
        Section {
            LabeledContent("Local hub") {
                if let discovery = viewModel.hubDiscovery {
                    Text("127.0.0.1:\(discovery.port) · PID \(discovery.pid)")
                        .font(Brand.Font.mono(12))
                        .foregroundStyle(Brand.Colors.accent)
                        .textSelection(.enabled)
                } else {
                    Text("Starting…")
                        .font(.caption)
                        .foregroundStyle(Brand.Colors.text2)
                }
            }

            LabeledContent("Version") {
                Text("Shot Review \(ShotReviewInfo.version)")
                    .font(Brand.Font.mono(12))
                    .foregroundStyle(Brand.Colors.text2)
            }

            LabeledContent("Logs") {
                Button {
                    viewModel.revealLogsFolder()
                } label: {
                    Label("Reveal Logs in Finder", systemImage: "folder")
                }
                .controlSize(.small)
            }

            LabeledContent("Connected Blender bridges", value: "\(viewModel.connectedBridges.count)")

            if viewModel.connectedBridges.isEmpty {
                Text("No live Blender bridges connected. Open a .blend file in Blender with Shot Review Bridge enabled.")
                    .font(.caption)
                    .foregroundStyle(Brand.Colors.text2)
            } else {
                ForEach(viewModel.connectedBridges, id: \.pid) { bridge in
                    HStack(spacing: Brand.Space.s12) {
                        Circle()
                            .fill(BrandChrome.Status.success)
                            .frame(width: 8, height: 8)
                            .accessibilityLabel("Connected")
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: Brand.Space.s8) {
                                Text("Blender \(bridge.blender)")
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(Brand.Colors.text)
                                Text("127.0.0.1:\(bridge.port)")
                                    .font(Brand.Font.mono(11))
                                    .foregroundStyle(Brand.Colors.text2)
                                if bridge.dirty {
                                    Text("Unsaved")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(Brand.Colors.accent)
                                        .padding(BrandChrome.Inset.badge)
                                        .brandBadge(fill: Brand.Colors.accentSoft)
                                }
                            }
                            Text(bridge.filepath.isEmpty ? "Not saved yet" : bridge.filepath)
                                .font(Brand.Font.mono(11))
                                .foregroundStyle(Brand.Colors.text2)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(bridge.filepath)
                        }
                        Spacer()
                    }
                }
            }
        } header: {
            HStack {
                Label("Hub Diagnostics", systemImage: "network")
                Spacer()
                Button {
                    viewModel.refreshBridges()
                } label: {
                    Label("Refresh Bridges", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .help("Refresh connected Blender bridges")
            }
        }
    }

    // MARK: - Actions & Helpers

    private func refreshAll() async {
        viewModel.refreshBridges()
        viewModel.refreshStorageReports()
        viewModel.refreshRenderPCStatus()
        await refreshSetupChecks()
    }

    private func refreshSetupChecks() async {
        isCheckingSetup = true
        let blenderPath = viewModel.settings.blenderPath
        let snapshot = await Task.detached(priority: .userInitiated) {
            ClaudeSetup(env: .live(blenderPath: blenderPath)).checkAll()
        }.value
        setupSnapshot = snapshot
        isCheckingSetup = false
    }

    private func runMCPInstall() {
        runningAction = .mcp
        setupFeedbackMessage = nil
        let blenderPath = viewModel.settings.blenderPath
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                await ClaudeSetup(env: .live(blenderPath: blenderPath)).installMCPServer()
            }.value
            runningAction = nil
            setupFeedbackMessage = result.message
            setupFeedbackIsWarning = (result.status.state == .warning)
            if let fallback = result.fallbackJSON {
                fallbackJSONSnippet = fallback
                showingFallbackJSONSheet = true
            } else {
                fallbackJSONSnippet = nil
            }
            await refreshSetupChecks()
        }
    }

    private func runSkillInstall() {
        runningAction = .skill
        setupFeedbackMessage = nil
        let blenderPath = viewModel.settings.blenderPath
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                ClaudeSetup(env: .live(blenderPath: blenderPath)).installSkill()
            }.value
            runningAction = nil
            setupFeedbackMessage = result.message
            setupFeedbackIsWarning = (result.status.state == .warning)
            await refreshSetupChecks()
        }
    }

    private func runBlenderAddonInstall() {
        runningAction = .blenderAddon
        setupFeedbackMessage = nil
        let blenderPath = viewModel.settings.blenderPath
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                await ClaudeSetup(env: .live(blenderPath: blenderPath)).installBlenderAddon()
            }.value
            runningAction = nil
            setupFeedbackMessage = result.message
            setupFeedbackIsWarning = (result.status.state == .warning)
            await refreshSetupChecks()
        }
    }

    private func chooseBlenderExecutable() {
        let panel = NSOpenPanel()
        panel.title = "Choose Blender"
        panel.message = "Select Blender.app or the Blender executable."
        panel.prompt = "Choose"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle, .unixExecutable]

        if panel.runModal() == .OK, let chosen = panel.url {
            let resolvedPath: String
            if chosen.pathExtension.lowercased() == "app" {
                let candidate = chosen.appendingPathComponent("Contents/MacOS/Blender").path
                resolvedPath = FileManager.default.isExecutableFile(atPath: candidate) ? candidate : chosen.path
            } else {
                resolvedPath = chosen.path
            }
            viewModel.updateSettings(PatchSettingsRequest(blenderPath: resolvedPath))
        }
    }

    /// The files that install Shot Review's job types on the render PC (bundled under Scripts/render-pc/, or
    /// Tools/render-pc/ in development). Empty hides nothing: the button is just disabled.
    private static let renderPCSetupFileURLs = RenderPCPresentation.setupFileURLs()

    private func syncRenderPCDrafts() {
        if focusedRenderPCField != .address {
            renderPCAddressDraft = viewModel.settings.renderPC.address
        }
        if focusedRenderPCField != .share {
            renderPCShareDraft = viewModel.settings.renderPC.sharePath
        }
    }

    private func commitRenderPCAddress() { commitRenderPCField(.address) }
    private func commitRenderPCShare() { commitRenderPCField(.share) }

    /// Saves the field's draft. The field then shows what the hub saved (the old value when it was rejected,
    /// the tidied one when it was accepted), never the app's copy, which may still wait on another patch.
    private func commitRenderPCField(_ field: RenderPCField) {
        let saved = savedRenderPCValue(field)
        let draft = renderPCDraft(field).trimmingCharacters(in: .whitespacesAndNewlines)
        let inFlight = savingRenderPCFields.contains(field)
        guard RenderPCFieldEditing.shouldSave(draft: draft, saved: saved, inFlight: inFlight) else {
            if !inFlight {
                // Nothing new (or empty): show the saved value. Typing the saved value back clears an old error.
                if draft == saved { setRenderPCError(field, nil) }
                setRenderPCDraft(field, saved)
            }
            return
        }
        savingRenderPCFields.insert(field)
        let patch = field == .address
            ? PatchSettingsRequest(renderPCAddress: draft)
            : PatchSettingsRequest(renderPCSharePath: draft)
        Task {
            let outcome = await viewModel.saveRenderPCConnection(patch)
            savingRenderPCFields.remove(field)
            setRenderPCError(field, outcome.message)
            let savedNow = field == .address ? outcome.saved.address : outcome.saved.sharePath
            setRenderPCDraft(field, RenderPCFieldEditing.draftAfterSave(
                submitted: draft,
                currentDraft: renderPCDraft(field),
                saved: savedNow
            ))
        }
    }

    private func savedRenderPCValue(_ field: RenderPCField) -> String {
        field == .address ? viewModel.settings.renderPC.address : viewModel.settings.renderPC.sharePath
    }

    private func renderPCDraft(_ field: RenderPCField) -> String {
        field == .address ? renderPCAddressDraft : renderPCShareDraft
    }

    private func setRenderPCDraft(_ field: RenderPCField, _ value: String) {
        switch field {
        case .address: renderPCAddressDraft = value
        case .share: renderPCShareDraft = value
        }
    }

    private func setRenderPCError(_ field: RenderPCField, _ message: String?) {
        switch field {
        case .address: renderPCAddressError = message
        case .share: renderPCShareError = message
        }
    }

    private func connectRenderPCShare() {
        guard let url = URL(string: viewModel.settings.renderPC.effectiveShareURL) else { return }
        NSWorkspace.shared.open(url)
    }

    private func buttonTitle(for status: SetupCheckStatus?, installLabel: String) -> String {
        guard let status else { return installLabel }
        switch status.state {
        case .installed: return "Reinstall"
        case .needsUpdate: return "Update"
        case .missing: return installLabel
        case .warning: return "Retry"
        }
    }

    private func nearestResolutionOption(_ value: Int) -> Int {
        Self.resolutionOptions.min(by: { abs($0 - value) < abs($1 - value) }) ?? 50
    }

    /// "1 item" / "3 items" (no "(s)" plurals).
    static func itemCount(_ count: Int) -> String {
        count == 1 ? "1 item" : "\(count) items"
    }

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

// MARK: - Setup Check Row

private struct SetupCheckRow: View {
    let title: String
    let subtitle: String
    let status: SetupCheckStatus?
    let actionTitle: String
    let isWorking: Bool
    let workingLabel: String
    let isDisabled: Bool
    let onAction: () -> Void

    var body: some View {
        HStack(spacing: Brand.Space.s12) {
            statusIcon
                .font(.title3)
                .frame(width: 22)
                .accessibilityLabel(statusAccessibilityLabel)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Brand.Space.s8) {
                    Text(title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Brand.Colors.text)
                    Text(subtitle)
                        .font(Brand.Font.mono(11))
                        .foregroundStyle(Brand.Colors.text2)
                        .lineLimit(1)
                }

                Text(status?.detail ?? "Checking…")
                    .font(.caption)
                    .foregroundStyle(detailColor)
                    .lineLimit(2)
            }

            Spacer(minLength: Brand.Space.s8)

            if isWorking {
                HStack(spacing: Brand.Space.s8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(workingLabel)
                        .font(.callout)
                        .foregroundStyle(Brand.Colors.text2)
                }
            } else {
                Button(actionTitle, action: onAction)
                    .controlSize(.small)
                    .disabled(isDisabled)
                    .accessibilityLabel("\(actionTitle): \(title)")
            }
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch status?.state {
        case .installed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(BrandChrome.Status.success)
        case .needsUpdate:
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .foregroundStyle(Brand.Colors.accent)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(BrandChrome.Status.destructive)
        case .missing:
            Image(systemName: "circle.dashed")
                .foregroundStyle(Brand.Colors.text2)
        case nil:
            ProgressView()
                .controlSize(.small)
        }
    }

    private var statusAccessibilityLabel: String {
        switch status?.state {
        case .installed: "Installed"
        case .needsUpdate: "Needs update"
        case .warning: "Problem"
        case .missing: "Not installed"
        case nil: "Checking"
        }
    }

    private var detailColor: Color {
        switch status?.state {
        case .warning: BrandChrome.Status.destructive
        case .needsUpdate: Brand.Colors.accent
        default: Brand.Colors.text2
        }
    }
}

// MARK: - Render PC Status Row

/// "Render PC  ● Ready to render.  [Check Again]", plus Show Setup Folder or Connect when they help.
private struct RenderPCStatusRow: View {
    let status: RenderPCStatus?
    let hasChecked: Bool
    let isChecking: Bool
    let setupFileURLs: [URL]
    let onCheckAgain: () -> Void
    let onShowSetupFolder: ([URL]) -> Void
    let onConnectShare: () -> Void

    /// A finished check with no status: this build's hub has no render PC lane.
    private var isUnavailable: Bool { status == nil && hasChecked && !isChecking }

    private var detail: String {
        RenderPCPresentation.statusText(status: status, hasChecked: hasChecked, isChecking: isChecking)
    }

    var body: some View {
        LabeledContent {
            if !isUnavailable {
                HStack(spacing: Brand.Space.s8) {
                    switch status?.state.fixAction {
                    case .showSetupFolder:
                        Button("Show Setup Folder") {
                            onShowSetupFolder(setupFileURLs)
                        }
                        .controlSize(.small)
                        .disabled(setupFileURLs.isEmpty)
                        .help(setupFileURLs.isEmpty
                            ? "The setup files aren't in this copy of Shot Review."
                            : "Selects the four setup files in Finder. Copy them together to the render PC and double-click Install Shot Review Jobs there.")
                    case .connectShare:
                        Button("Connect", action: onConnectShare)
                            .controlSize(.small)
                            .help("Connect to the Renders share on the render PC.")
                            .accessibilityHint("Connects the Renders share on the render PC.")
                    case nil:
                        EmptyView()
                    }
                    Button("Check Again", action: onCheckAgain)
                        .controlSize(.small)
                        .disabled(isChecking)
                        .accessibilityHint("Checks the render PC again.")
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Render PC")
                HStack(alignment: .firstTextBaseline, spacing: Brand.Space.s8) {
                    // The dot (or the spinner while checking) is decoration: the text says the state.
                    Group {
                        if isChecking {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Circle()
                                .fill(dotColor)
                                .frame(width: 8, height: 8)
                        }
                    }
                    .frame(width: 12, height: 12)
                    .accessibilityHidden(true)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Brand.Colors.text2)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var dotColor: Color {
        switch status?.state.tone {
        case .success: BrandChrome.Status.success
        case .warning: BrandChrome.Status.warning
        case .problem: BrandChrome.Status.destructive
        case .neutral, nil: Brand.Colors.text2
        }
    }
}

private struct RenderPCFieldError: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.caption.weight(.medium))
            .foregroundStyle(BrandChrome.Status.destructive)
    }
}

// MARK: - MCP Fallback JSON Sheet

private struct MCPFallbackJSONSheet: View {
    let jsonSnippet: String
    let claudeJSONPath: String
    let onDismiss: () -> Void

    @State private var didCopy = false

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s16) {
            HStack {
                Label("Manual MCP Setup", systemImage: "doc.badge.gearshape")
                    .font(.headline)
                    .foregroundStyle(Brand.Colors.text)
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(BrandCircleIconButtonStyle(size: 26))
                .keyboardShortcut(.cancelAction)
                .help("Close")
                .accessibilityLabel("Close")
            }

            Text("Claude Code overwrote \(claudeJSONPath) during the 5-second verification check. Add this entry under \"mcpServers\" in \(claudeJSONPath), then start a new Claude chat.")
                .font(.callout)
                .foregroundStyle(Brand.Colors.text2)

            ScrollView {
                Text(jsonSnippet)
                    .font(Brand.Font.mono(12))
                    .foregroundStyle(Brand.Colors.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Brand.Space.s12)
            }
            .frame(height: 180)
            .brandRow(fill: Brand.Colors.bg)

            HStack {
                Button {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(jsonSnippet, forType: .string)
                    didCopy = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        didCopy = false
                    }
                } label: {
                    Label(didCopy ? "Copied JSON" : "Copy JSON", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(BrandGlassPrimaryButtonStyle())

                Spacer()

                Button("Done", action: onDismiss)
                    .buttonStyle(BrandGlassCapsuleButtonStyle())
            }
        }
        .padding(Brand.Space.s24)
        .frame(width: 560)
        .background(Brand.Colors.surface)
    }
}

// MARK: - Cleanup Confirmation Sheet

private struct CleanupConfirmationSheet: View {
    let report: FilmStorageReport
    let isCleaningUp: Bool
    let onCancel: () -> Void
    let onConfirm: ([CleanupItem]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s16) {
            HStack {
                Label("Clean Up \(report.filmName)", systemImage: "trash")
                    .font(.headline)
                    .foregroundStyle(Brand.Colors.text)
                Spacer()
                Text(SettingsView.formatBytes(report.reclaimableBytes))
                    .font(Brand.Font.mono(12, weight: .semibold))
                    .foregroundStyle(Brand.Colors.accent)
                    .padding(BrandChrome.Inset.chip)
                    .brandBadge(fill: Brand.Colors.accentSoft)
            }

            Text("The items below will be moved to the macOS Trash. Current previews, current finals, frames needed for open Check Fixes notes, and your renders/ folder are never touched.")
                .font(.callout)
                .foregroundStyle(Brand.Colors.text2)

            ScrollView {
                VStack(spacing: Brand.Space.s8) {
                    ForEach(report.reclaimableItems) { item in
                        HStack(spacing: Brand.Space.s12) {
                            Text(item.category.displayName)
                                .font(Brand.Font.mono(10, weight: .medium))
                                .foregroundStyle(Brand.Colors.text2)
                                .padding(BrandChrome.Inset.badge)
                                .brandBadge()

                            Text(item.description)
                                .font(.callout)
                                .foregroundStyle(Brand.Colors.text)
                                .lineLimit(1)

                            Spacer()

                            Text(SettingsView.formatBytes(item.sizeBytes))
                                .font(Brand.Font.mono(12))
                                .foregroundStyle(Brand.Colors.text2)
                        }
                        .padding(.horizontal, Brand.Space.s12)
                        .padding(.vertical, Brand.Space.s8)
                        .brandRow()
                    }
                }
            }
            .frame(maxHeight: 260)

            HStack {
                Button("Cancel", action: onCancel)
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .disabled(isCleaningUp)

                Spacer()

                Button(role: .destructive) {
                    onConfirm(report.reclaimableItems)
                } label: {
                    if isCleaningUp {
                        HStack(spacing: Brand.Space.s8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Moving to Trash…")
                        }
                    } else {
                        let count = report.reclaimableItems.count
                        Label(count == 1 ? "Move 1 Item to Trash" : "Move \(count) Items to Trash", systemImage: "trash")
                    }
                }
                // Destructive: system red, never the accent (app-brand).
                .buttonStyle(BrandDestructiveCapsuleButtonStyle())
                .disabled(isCleaningUp || report.reclaimableItems.isEmpty)
            }
        }
        .padding(Brand.Space.s24)
        .frame(width: 560)
        .background(Brand.Colors.surface)
    }
}
