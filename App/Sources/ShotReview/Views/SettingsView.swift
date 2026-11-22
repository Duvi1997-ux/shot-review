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

    private enum SetupActionKind: Equatable {
        case mcp
        case skill
        case blenderAddon
    }

    private static let resolutionOptions: [Int] = [25, 50, 75, 100]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Brand.Space.s24) {
                HStack(alignment: .center) {
                    Text("Settings")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Brand.Colors.text)
                    Spacer()
                    Text("Shot Review \(ShotReviewInfo.version)")
                        .font(Brand.Font.mono(11))
                        .foregroundStyle(Brand.Colors.text3)
                        .padding(.horizontal, Brand.Space.s8)
                        .padding(.vertical, Brand.Space.s4)
                        .brandBadge()
                }

                // 1. Claude & Blender Setup (SPEC §11.4)
                claudeAndBlenderSetupSection

                // 2. Blender Executable
                blenderSection

                // 3. Preview Defaults & Render Priority
                HStack(alignment: .top, spacing: Brand.Space.s16) {
                    previewDefaultsSection
                        .frame(maxWidth: .infinity)
                    renderPrioritySection
                        .frame(maxWidth: .infinity)
                }

                // 4. Storage & Clean-Up
                storageSection

                // 5. Hub Diagnostics
                hubDiagnosticsSection
            }
            .padding(Brand.Space.s24)
            .frame(maxWidth: 960, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Brand.Colors.bg)
        .task {
            await refreshAll()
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
                        if result.failures.isEmpty {
                            cleanupBannerMessage = "Moved \(result.trashedCount) item(s) to Trash (\(formatted) reclaimed)."
                        } else {
                            cleanupBannerMessage = "Moved \(result.trashedCount) item(s) to Trash (\(formatted)); \(result.failures.count) item(s) could not be moved."
                        }
                    }
                }
            )
        }
    }

    // MARK: - Section 1: Claude & Blender Setup

    private var claudeAndBlenderSetupSection: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s12) {
            HStack {
                Label("Claude & Blender Setup", systemImage: "sparkles")
                    .font(.headline)
                    .foregroundStyle(Brand.Colors.text)

                Spacer()

                Button {
                    Task { await refreshSetupChecks() }
                } label: {
                    Label("Re-check", systemImage: "arrow.clockwise")
                }
                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                .controlSize(.small)
                .disabled(isCheckingSetup || runningAction != nil)
            }

            HStack(spacing: Brand.Space.s8) {
                Image(systemName: "info.circle")
                    .foregroundStyle(Brand.Colors.accent)
                Text("Start a new Claude chat after connecting so Claude Code picks up the MCP server.")
                    .font(.callout)
                    .foregroundStyle(Brand.Colors.text2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Brand.Space.s12)
            .padding(.vertical, Brand.Space.s8)
            .brandField(fill: Brand.Colors.raised)

            if let message = setupFeedbackMessage {
                HStack(spacing: Brand.Space.s8) {
                    Image(systemName: setupFeedbackIsWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(setupFeedbackIsWarning ? Brand.Colors.accent : Color.green)
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(Brand.Colors.text)
                    Spacer(minLength: 0)
                    if fallbackJSONSnippet != nil {
                        Button("Show JSON…") {
                            showingFallbackJSONSheet = true
                        }
                        .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                        .controlSize(.small)
                    }
                    Button {
                        setupFeedbackMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption)
                    }
                    .buttonStyle(BrandCircleIconButtonStyle(size: 22))
                    .accessibilityLabel("Dismiss message")
                }
                .padding(.horizontal, Brand.Space.s12)
                .padding(.vertical, Brand.Space.s8)
                .brandField(fill: Brand.Colors.raised)
            }

            VStack(spacing: Brand.Space.s8) {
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
            }
        }
        .padding(Brand.Space.s16)
        .brandPanel()
    }

    // MARK: - Section 2: Blender Executable

    private var blenderSection: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s12) {
            HStack(spacing: Brand.Space.s8) {
                Label("Blender", systemImage: "cube")
                    .font(.headline)
                    .foregroundStyle(Brand.Colors.text)

                if let fullVer = setupSnapshot?.blenderFullVersion {
                    Text("Blender \(fullVer)")
                        .font(Brand.Font.mono(11, weight: .medium))
                        .foregroundStyle(Brand.Colors.accent)
                        .padding(.horizontal, Brand.Space.s8)
                        .padding(.vertical, 3)
                        .brandBadge(fill: Brand.Colors.accentSoft)
                } else if !FileManager.default.isExecutableFile(atPath: viewModel.settings.blenderPath) {
                    Label("Executable not found", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.red)
                        .padding(.horizontal, Brand.Space.s8)
                        .padding(.vertical, 3)
                        .brandBadge(fill: Color.red.opacity(0.14))
                }

                Spacer()

                Button("Choose…") {
                    chooseBlenderExecutable()
                }
                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                .controlSize(.small)
            }

            Text(viewModel.settings.blenderPath)
                .font(Brand.Font.mono(12))
                .foregroundStyle(Brand.Colors.text)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, Brand.Space.s12)
                .padding(.vertical, Brand.Space.s8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .brandField()
        }
        .padding(Brand.Space.s16)
        .brandPanel()
    }

    // MARK: - Section 3: Preview Defaults

    private var previewDefaultsSection: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s12) {
            Label("Preview Defaults", systemImage: "eye")
                .font(.headline)
                .foregroundStyle(Brand.Colors.text)

            VStack(alignment: .leading, spacing: Brand.Space.s12) {
                VStack(alignment: .leading, spacing: Brand.Space.s4) {
                    Text("Engine")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Brand.Colors.text2)
                    Picker(
                        "Preview Engine",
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
                    .labelsHidden()
                }

                VStack(alignment: .leading, spacing: Brand.Space.s4) {
                    Text("Resolution")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Brand.Colors.text2)
                    Picker(
                        "Preview Resolution",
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
                    .labelsHidden()
                }

                HStack {
                    Text("Samples")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Brand.Colors.text2)
                    Spacer()
                    Text("\(viewModel.settings.defaultPreviewSettings.samples)")
                        .font(Brand.Font.mono(13, weight: .semibold))
                        .foregroundStyle(Brand.Colors.text)
                        .frame(minWidth: 34, alignment: .trailing)
                    Stepper(
                        "Samples",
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
                    )
                    .labelsHidden()
                }
            }
        }
        .padding(Brand.Space.s16)
        .brandPanel()
    }

    // MARK: - Section 4: Render Priority

    private var renderPrioritySection: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s12) {
            Label("Render Priority", systemImage: "gauge.with.dots.needle.33percent")
                .font(.headline)
                .foregroundStyle(Brand.Colors.text)

            VStack(alignment: .leading, spacing: Brand.Space.s12) {
                VStack(alignment: .leading, spacing: Brand.Space.s4) {
                    Text("Preview Renders")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Brand.Colors.text2)
                    Picker(
                        "Preview Priority",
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
                    .labelsHidden()
                }

                VStack(alignment: .leading, spacing: Brand.Space.s4) {
                    Text("Final Renders")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Brand.Colors.text2)
                    Picker(
                        "Final Priority",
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
                    .labelsHidden()
                }

                Text("Background priority runs Blender under `taskpolicy -b` so your Mac stays responsive while rendering.")
                    .font(.caption)
                    .foregroundStyle(Brand.Colors.text3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Brand.Space.s16)
        .brandPanel()
    }

    // MARK: - Section 5: Storage & Clean-Up

    private var storageSection: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s12) {
            HStack {
                Label("Storage", systemImage: "internaldrive")
                    .font(.headline)
                    .foregroundStyle(Brand.Colors.text)

                Spacer()

                Button {
                    viewModel.refreshStorageReports()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                .controlSize(.small)
            }

            if let cleanupBannerMessage {
                HStack(spacing: Brand.Space.s8) {
                    Image(systemName: "trash")
                        .foregroundStyle(Brand.Colors.accent)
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
                    .accessibilityLabel("Dismiss cleanup message")
                }
                .padding(.horizontal, Brand.Space.s12)
                .padding(.vertical, Brand.Space.s8)
                .brandField(fill: Brand.Colors.raised)
            }

            if viewModel.films.isEmpty {
                Text("No films in your library yet. Open a .blend file to track its .shotreview/ cache size.")
                    .font(.callout)
                    .foregroundStyle(Brand.Colors.text3)
                    .padding(.vertical, Brand.Space.s4)
            } else {
                VStack(spacing: Brand.Space.s8) {
                    ForEach(viewModel.storageReports) { report in
                        HStack(spacing: Brand.Space.s12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(report.filmName)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(Brand.Colors.text)
                                Text(report.dataDir.path)
                                    .font(Brand.Font.mono(11))
                                    .foregroundStyle(Brand.Colors.text3)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }

                            Spacer()

                            VStack(alignment: .trailing, spacing: 2) {
                                Text(Self.formatBytes(report.totalBytes))
                                    .font(Brand.Font.mono(12, weight: .medium))
                                    .foregroundStyle(Brand.Colors.text)
                                if report.reclaimableBytes > 0 {
                                    Text("\(Self.formatBytes(report.reclaimableBytes)) reclaimable (\(report.reclaimableItems.count))")
                                        .font(.caption)
                                        .foregroundStyle(Brand.Colors.accent)
                                } else {
                                    Text("Up to date")
                                        .font(.caption)
                                        .foregroundStyle(Brand.Colors.text3)
                                }
                            }

                            Button("Clean up…") {
                                cleanupTargetReport = report
                            }
                            .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                            .controlSize(.small)
                            .disabled(report.reclaimableItems.isEmpty)
                        }
                        .padding(.horizontal, Brand.Space.s12)
                        .padding(.vertical, Brand.Space.s8)
                        .brandField()
                    }
                }
            }
        }
        .padding(Brand.Space.s16)
        .brandPanel()
    }

    // MARK: - Section 6: Hub Diagnostics

    private var hubDiagnosticsSection: some View {
        VStack(alignment: .leading, spacing: Brand.Space.s12) {
            HStack {
                Label("Hub Diagnostics", systemImage: "network")
                    .font(.headline)
                    .foregroundStyle(Brand.Colors.text)

                Spacer()

                if let discovery = viewModel.hubDiscovery {
                    Text("127.0.0.1:\(discovery.port) · PID \(discovery.pid)")
                        .font(Brand.Font.mono(12))
                        .foregroundStyle(Brand.Colors.accent)
                        .padding(.horizontal, Brand.Space.s8)
                        .padding(.vertical, Brand.Space.s4)
                        .brandBadge(fill: Brand.Colors.accentSoft)
                } else {
                    Text("Starting…")
                        .font(.caption)
                        .foregroundStyle(Brand.Colors.text3)
                }

                Button {
                    viewModel.refreshBridges()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(BrandCircleIconButtonStyle(size: 26))
                .help("Refresh connected Blender bridges")

                Button {
                    viewModel.revealLogsFolder()
                } label: {
                    Label("Reveal Logs in Finder", systemImage: "folder")
                }
                .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                .controlSize(.small)
            }

            Divider()
                .overlay(Brand.Colors.line)

            VStack(alignment: .leading, spacing: Brand.Space.s8) {
                Text("Connected Blender Bridges")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Brand.Colors.text2)

                if viewModel.connectedBridges.isEmpty {
                    Text("No live Blender bridges connected. Open a .blend file in Blender with Shot Review Bridge enabled.")
                        .font(.caption)
                        .foregroundStyle(Brand.Colors.text3)
                } else {
                    ForEach(viewModel.connectedBridges, id: \.pid) { bridge in
                        HStack(spacing: Brand.Space.s12) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 8, height: 8)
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
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .brandBadge(fill: Brand.Colors.accentSoft)
                                    }
                                }
                                Text(bridge.filepath.isEmpty ? "(Unsaved file)" : bridge.filepath)
                                    .font(Brand.Font.mono(11))
                                    .foregroundStyle(Brand.Colors.text3)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, Brand.Space.s12)
                        .padding(.vertical, Brand.Space.s8)
                        .brandField()
                    }
                }
            }
        }
        .padding(Brand.Space.s16)
        .brandPanel()
    }

    // MARK: - Actions & Helpers

    private func refreshAll() async {
        viewModel.refreshBridges()
        viewModel.refreshStorageReports()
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

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Brand.Space.s8) {
                    Text(title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Brand.Colors.text)
                    Text(subtitle)
                        .font(Brand.Font.mono(11))
                        .foregroundStyle(Brand.Colors.text3)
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
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
                    .controlSize(.small)
                    .disabled(isDisabled)
            }
        }
        .padding(.horizontal, Brand.Space.s12)
        .padding(.vertical, Brand.Space.s8)
        .brandField()
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch status?.state {
        case .installed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.green)
        case .needsUpdate:
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .foregroundStyle(Brand.Colors.accent)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.red)
        case .missing:
            Image(systemName: "circle.dashed")
                .foregroundStyle(Brand.Colors.text3)
        case nil:
            ProgressView()
                .controlSize(.small)
        }
    }

    private var detailColor: Color {
        switch status?.state {
        case .warning: Color.red
        case .needsUpdate: Brand.Colors.accent
        default: Brand.Colors.text2
        }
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
            .brandField(fill: Brand.Colors.bg)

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
                    .buttonStyle(BrandCapsuleSecondaryButtonStyle())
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
                    .padding(.horizontal, Brand.Space.s8)
                    .padding(.vertical, 3)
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
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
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
                        .brandField()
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

                Button {
                    onConfirm(report.reclaimableItems)
                } label: {
                    if isCleaningUp {
                        HStack(spacing: Brand.Space.s8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Moving to Trash…")
                        }
                    } else {
                        Label("Move \(report.reclaimableItems.count) Item(s) to Trash", systemImage: "trash")
                    }
                }
                .buttonStyle(BrandGlassPrimaryButtonStyle())
                .disabled(isCleaningUp || report.reclaimableItems.isEmpty)
            }
        }
        .padding(Brand.Space.s24)
        .frame(width: 560)
        .background(Brand.Colors.surface)
    }
}
