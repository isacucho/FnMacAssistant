//
//  ContentView.swift
//  FnMacAssistant
//
//  Created by Isacucho on 06/11/25.
//

import SwiftUI

struct ContentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var selection: SidebarSection = .home
    @AppStorage("startupSidebarSection") private var startupSidebarSectionRaw = SidebarSection.home.rawValue
    @AppStorage("showAdvancedTools") private var showAdvancedTools = false
    @AppStorage("v3ShowUnfinishedSetup") private var showUnfinishedSetup = true
    @State private var showingV3Setup = false
    @State private var isSidebarVisible: Bool = true
    @ObservedObject private var sparkleUpdater = SparkleUpdaterService.shared
    @ObservedObject private var dataManager = DataManagementManager.shared
    @ObservedObject private var patchManager = PatchManager.shared
    @ObservedObject private var containerLocator = FortniteContainerLocator.shared
    @AppStorage("suppressPrereleasePopupVersion") private var suppressPrereleasePopupVersion = ""
    @State private var showingPrereleaseNotice = false
    @State private var showExternalDriveWarning = false
    @State private var showDataPathResetPrompt = false
    @State private var startupIssuePath = ""
    @State private var showStartupOperationError = false
    @State private var startupOperationErrorMessage = ""
    @State private var acknowledgedExternalDisconnectPath: String?
    @State private var showStartupContainerAccessAlert = false
    @State private var showStartupDuplicateContainersSheet = false
    @State private var startupSelectedContainer: FortniteContainerLocator.ContainerCandidate?
    @State private var startupExtraContainers: [FortniteContainerLocator.ContainerCandidate] = []
    @State private var startupSelectedExtraContainerPaths: Set<String> = []
    @State private var startupContainerWasVerified = false
    @State private var showStartupPatchFortniteAlert = false
    @State private var showStartupAmbiguousContainerSheet = false
    @State private var startupAmbiguousCandidates: [FortniteContainerLocator.ContainerCandidate] = []
    @State private var startupSuggestedContainer: FortniteContainerLocator.ContainerCandidate?
    @State private var startupAmbiguousAllTiny = false
    @State private var startupContainerActionInProgress = false
    @State private var startupContainerActionMessage = ""
    @State private var startupContainerDeleteErrorMessage: String?
    @State private var pendingContainerWorkflow: PendingContainerWorkflow?

    private enum PendingContainerWorkflow: String {
        case updateAssistantStart
        case gameAssetsDownload
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    colorScheme == .dark
                    ? Color.black.opacity(0.16)
                    : Color.white.opacity(0.42),
                    colorScheme == .dark
                    ? Color.black.opacity(0.06)
                    : Color.white.opacity(0.22)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .blur(radius: 12)

            HStack(spacing: 0) {
                if isSidebarVisible {
                    SidebarView(selection: $selection)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                        .zIndex(1)
                }

                Divider()

                ZStack {
                    switch selection {
                    case .home:
                        V3DashboardView()
                    case .legacyHome:
                        HomeView()
                    case .patch:
                        PatchView()
                    case .gameAssets:
                        GameAssetsView()
                    case .dataManagement:
                        DataManagementView()
                    case .updateAssistant:
                        UpdateAssistantView()
                    case .faq:
                        FAQView()
                    case .settings:
                        SettingsView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .containerBackground(
            colorScheme == .dark ? .ultraThickMaterial : .regularMaterial,
            for: .window
        )
        .sheet(isPresented: $showingV3Setup, onDismiss: showPrereleaseNoticeIfNeeded) {
            V3SetupView(model: V3SetupModel.shared)
        }
        .sheet(isPresented: $showingPrereleaseNotice) {
            UpdatePromptSheet(
                title: "Pre-release Build",
                message: prereleaseMessage,
                suppressLabel: "Do not show again",
                suppressValue: prereleaseSuppressBinding,
                primaryTitle: "Open Discord",
                primaryAction: openDiscord,
                secondaryTitle: "Close",
                onDismiss: { showingPrereleaseNotice = false }
            )
        }
        .alert("External Drive Not Connected", isPresented: $showExternalDriveWarning) {
            Button("Check Again") {
                performStartupDataPathCheck(forceReopenAlert: true)
            }
            Button("Ignore", role: .cancel) {
                acknowledgedExternalDisconnectPath = startupIssuePath
            }
        } message: {
            Text("Connect the external drive where your game data is located, then reopen FnMacAssistant.\n\nExpected path:\n\(startupIssuePath)")
        }
        .alert("Game Data Not Found", isPresented: $showDataPathResetPrompt) {
            Button("Keep Current Path", role: .cancel) {}
            Button("Reset to Container", role: .destructive) {
                Task {
                    do {
                        try await dataManager.resetDataLocationToContainer()
                    } catch {
                        startupOperationErrorMessage = error.localizedDescription
                        showStartupOperationError = true
                    }
                }
            }
        } message: {
            Text("Game data was not found at the selected path:\n\(startupIssuePath)\n\nDo you want to reset the download path to the original container?")
        }
        .alert("Operation Failed", isPresented: $showStartupOperationError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(startupOperationErrorMessage)
        }
        .alert("Select a Fortnite Container", isPresented: $showStartupContainerAccessAlert) {
            Button("Select Fortnite Container…") {
                if let url = containerLocator.chooseFortniteContainer() {
                    containerLocator.manuallySetContainer(path: url.path)
                    resumePendingContainerWorkflowIfNeeded()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(FortniteContainerLocator.containerAccessFailureMessage)
        }
        .alert("Patch Fortnite First", isPresented: $showStartupPatchFortniteAlert) {
            Button("Retry Search") {
                Task {
                    await performStartupContainerDetectionIfNeeded(force: true)
                }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text("Fortnite containers were found, but none contained enough data to identify the correct one. Patch Fortnite, then retry the container search.")
        }
        .alert("Container Action Failed", isPresented: Binding(
            get: { startupContainerDeleteErrorMessage != nil },
            set: { newValue in
                if !newValue {
                    startupContainerDeleteErrorMessage = nil
                }
            }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(startupContainerDeleteErrorMessage ?? "Container action failed.")
        }
        .sheet(isPresented: $showStartupDuplicateContainersSheet) {
            duplicateContainersSheet
        }
        .sheet(isPresented: $showStartupAmbiguousContainerSheet) {
            ambiguousContainersSheet
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) { ToolConsoleButton() }
            ToolbarItem(placement: .navigation) {
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        isSidebarVisible.toggle()
                    }
                }) {
                    Image(systemName: "sidebar.left")
                }
                .help(isSidebarVisible ? "Hide Sidebar" : "Show Sidebar")
            }
        }
        .onChange(of: containerLocator.cachedPath) { _, newValue in
            if newValue != nil {
                showStartupDuplicateContainersSheet = false
                showStartupAmbiguousContainerSheet = false
                showStartupPatchFortniteAlert = false
            }
        }
        .onChange(of: patchManager.patchCompleted) { _, completed in
            guard completed, containerLocator.cachedPath == nil else { return }
            Task {
                await performStartupContainerDetectionIfNeeded(force: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: FortniteContainerLocator.requestAutoDetectionNotification)) { notification in
            if let workflowRaw = notification.userInfo?[FortniteContainerLocator.requestAutoDetectionWorkflowKey] as? String,
               let workflow = PendingContainerWorkflow(rawValue: workflowRaw) {
                pendingContainerWorkflow = workflow
            }
            Task {
                await performStartupContainerDetectionIfNeeded(force: true)
            }
        }
        .onChange(of: showAdvancedTools) { _, enabled in
            if !enabled && selection.isAdvanced {
                selection = .home
            }
            if !enabled && SidebarSection(rawValue: startupSidebarSectionRaw)?.isAdvanced == true {
                startupSidebarSectionRaw = SidebarSection.home.rawValue
            }
        }
        .task {
            let setup = V3SetupModel.shared
            if setup.ipaTool == nil && !setup.busy { await setup.checkTool() }
        }
        .task {
            while !Task.isCancelled {
                await V3SetupModel.shared.checkRelease()
                try? await Task.sleep(for: .seconds(7200))
            }
        }
        .task {
            showingV3Setup = showUnfinishedSetup && !V3SetupModel.shared.completed
            if let startupSection = SidebarSection(rawValue: startupSidebarSectionRaw),
               showAdvancedTools || !startupSection.isAdvanced {
                selection = startupSection
            } else {
                selection = .home
                startupSidebarSectionRaw = SidebarSection.home.rawValue
            }

            if !showingV3Setup { showPrereleaseNoticeIfNeeded() }
        }
        .task(id: showAdvancedTools) {
            guard showAdvancedTools else { return }
            await performStartupContainerDetectionIfNeeded()
            performStartupDataPathCheck()
            await monitorExternalDriveDisconnects()
        }
    }

    private func showPrereleaseNoticeIfNeeded() {
        showingPrereleaseNotice = sparkleUpdater.isPrereleaseBuild && !isPrereleaseSuppressedForCurrent
    }

    private var prereleaseMessage: String {
        "You're running a pre-release build. You might encounter issues. If you find any, please report them in the testers channel on the Discord."
    }

    private var isPrereleaseSuppressedForCurrent: Bool {
        suppressPrereleasePopupVersion == sparkleUpdater.currentVersion
    }

    private var prereleaseSuppressBinding: Binding<Bool> {
        Binding(
            get: { isPrereleaseSuppressedForCurrent },
            set: { isOn in
                if isOn {
                    suppressPrereleasePopupVersion = sparkleUpdater.currentVersion
                } else {
                    suppressPrereleasePopupVersion = ""
                }
            }
        )
    }

    private func openDiscord() {
        if let url = URL(string: "https://discord.gg/nfEBGJBfHD") {
            NSWorkspace.shared.open(url)
        }
    }

    private func performStartupDataPathCheck(forceReopenAlert: Bool = false) {
        dataManager.refreshCurrentDataLocation()
        guard let issue = dataManager.detectStartupDataPathIssue() else {
            showExternalDriveWarning = false
            showDataPathResetPrompt = false
            acknowledgedExternalDisconnectPath = nil
            return
        }

        switch issue {
        case .externalDriveDisconnected(let path):
            startupIssuePath = path
            showDataPathResetPrompt = false
            acknowledgedExternalDisconnectPath = nil
            if forceReopenAlert {
                showExternalDriveWarning = false
                DispatchQueue.main.async {
                    showExternalDriveWarning = true
                }
            } else {
                showExternalDriveWarning = true
            }
        case .dataNotFound(let path):
            startupIssuePath = path
            showExternalDriveWarning = false
            showDataPathResetPrompt = true
        }
    }

    private func monitorExternalDriveDisconnects() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            dataManager.refreshCurrentDataLocation()
            let issue = dataManager.detectStartupDataPathIssue()

            guard case .externalDriveDisconnected(let path) = issue else {
                if issue == nil {
                    acknowledgedExternalDisconnectPath = nil
                }
                continue
            }

            guard acknowledgedExternalDisconnectPath != path else { continue }
            guard !showExternalDriveWarning else { continue }

            startupIssuePath = path
            showDataPathResetPrompt = false
            showExternalDriveWarning = true
        }
    }

    @MainActor
    private func performStartupContainerDetectionIfNeeded(force: Bool = false) async {
        guard force || containerLocator.cachedPath == nil else { return }

        let outcome = containerLocator.detectContainerOutcome()
        handleStartupContainerOutcome(outcome)
    }

    @MainActor
    private func handleStartupContainerOutcome(
        _ outcome: FortniteContainerLocator.DetectionOutcome,
        verifiedSelection: Bool = false
    ) {
        showStartupPatchFortniteAlert = false
        showStartupContainerAccessAlert = false

        if outcome.accessDenied {
            startupContainerWasVerified = false
            showStartupContainerAccessAlert = true
            return
        }

        if let selected = outcome.selected {
            showStartupAmbiguousContainerSheet = false
            containerLocator.cachedPath = selected.path
            resumePendingContainerWorkflowIfNeeded()
            if !outcome.additional.isEmpty {
                presentStartupDuplicateContainers(
                    selected: selected,
                    extras: outcome.additional,
                    verifiedSelection: verifiedSelection
                )
            } else {
                startupContainerWasVerified = false
            }
            return
        }

        if !outcome.ambiguousCandidates.isEmpty {
            startupContainerWasVerified = false
            showStartupDuplicateContainersSheet = false
            startupAmbiguousCandidates = outcome.ambiguousCandidates
            startupSuggestedContainer = outcome.allTiny ? nil : outcome.suggestedCandidate
            startupAmbiguousAllTiny = outcome.allTiny
            showStartupAmbiguousContainerSheet = true
            return
        }

        if outcome.needsPatchPrompt {
            startupContainerWasVerified = false
            showStartupAmbiguousContainerSheet = false
            showStartupDuplicateContainersSheet = false
            showStartupPatchFortniteAlert = true
        }
    }

    @MainActor
    private func useSuggestedStartupContainer() {
        guard let suggested = startupSuggestedContainer else { return }
        containerLocator.cachedPath = suggested.path
        resumePendingContainerWorkflowIfNeeded()
        let extras = startupAmbiguousCandidates.filter { $0.path != suggested.path }
        showStartupAmbiguousContainerSheet = false
        if !extras.isEmpty {
            presentStartupDuplicateContainers(
                selected: suggested,
                extras: extras,
                verifiedSelection: false
            )
        } else {
            startupContainerWasVerified = false
        }
    }

    @MainActor
    private func presentStartupDuplicateContainers(
        selected: FortniteContainerLocator.ContainerCandidate,
        extras: [FortniteContainerLocator.ContainerCandidate],
        verifiedSelection: Bool
    ) {
        startupContainerWasVerified = verifiedSelection
        startupSelectedContainer = selected
        startupExtraContainers = extras
        startupSelectedExtraContainerPaths = Set(extras.map(\.path))
        DispatchQueue.main.async {
            showStartupDuplicateContainersSheet = true
        }
    }

    @MainActor
    private func resumePendingContainerWorkflowIfNeeded() {
        guard let workflow = pendingContainerWorkflow else { return }
        pendingContainerWorkflow = nil

        switch workflow {
        case .updateAssistantStart:
            NotificationCenter.default.post(
                name: FortniteContainerLocator.resumeUpdateAssistantNotification,
                object: nil
            )
        case .gameAssetsDownload:
            NotificationCenter.default.post(
                name: FortniteContainerLocator.resumeGameAssetsDownloadNotification,
                object: nil
            )
        }
    }

    @MainActor
    private func deleteStartupDuplicateContainers() {
        do {
            try containerLocator.deleteContainers(paths: Array(startupSelectedExtraContainerPaths))
            startupExtraContainers.removeAll { startupSelectedExtraContainerPaths.contains($0.path) }
            startupSelectedExtraContainerPaths.removeAll()
            showStartupDuplicateContainersSheet = false
        } catch {
            startupContainerDeleteErrorMessage = error.localizedDescription
        }
    }

    private var duplicateContainersSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Multiple Fortnite Containers Found")
                .font(.title3.weight(.semibold))

            Text(startupContainerWasVerified
                 ? "Container verified. Would you like to delete the other detected containers?"
                 : "FnMacAssistant selected a container automatically. Do you want to delete the other detected containers?")
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let selected = startupSelectedContainer {
                containerCard(
                    title: "Selected container (kept):",
                    candidate: selected
                )
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(startupExtraContainers) { candidate in
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle(isOn: Binding(
                                get: { startupSelectedExtraContainerPaths.contains(candidate.path) },
                                set: { isOn in
                                    if isOn {
                                        startupSelectedExtraContainerPaths.insert(candidate.path)
                                    } else {
                                        startupSelectedExtraContainerPaths.remove(candidate.path)
                                    }
                                }
                            )) {
                                Text(candidate.path)
                                    .font(.system(size: 12, design: .monospaced))
                                    .textSelection(.enabled)
                            }

                            HStack(spacing: 14) {
                                Text("Logs modified: \(formatLogsDate(candidate: candidate))")
                                Text("Size: \(formatBytes(candidate.dataSize))")
                            }
                            .font(.caption)
                            .foregroundColor(.secondary)
                        }
                        .padding(10)
                        .background(.ultraThinMaterial)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
            .frame(maxHeight: 280)

            HStack {
                Button("Keep All") {
                    showStartupDuplicateContainersSheet = false
                }

                Spacer()

                Button("Delete Selected", role: .destructive) {
                    deleteStartupDuplicateContainers()
                }
                .disabled(startupSelectedExtraContainerPaths.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 640)
    }

    private var ambiguousContainersSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Multiple Fortnite Containers Found")
                .font(.title3.weight(.semibold))

            Text("Multiple Fortnite containers were found. FnMacAssistant automatically determined the selected container to be the correct one. Would you like to verify the container, restore your Fortnite containers, or continue with selected?")
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("Verify Container will automatically open and then close Fortnite to see which container was modified.")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if startupContainerActionInProgress {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)

                    Text(startupContainerActionMessage.isEmpty ? "Checking containers..." : startupContainerActionMessage)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 2)
            }

            if let suggested = startupSuggestedContainer {
                containerCard(
                    title: "Automatically determined container:",
                    candidate: suggested
                )
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if startupSuggestedContainer != nil {
                        Text("Other detected containers:")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.secondary)
                    }

                    ForEach(startupAmbiguousCandidates.filter { candidate in
                        candidate.path != startupSuggestedContainer?.path
                    }) { candidate in
                        containerCard(title: nil, candidate: candidate)
                    }
                }
            }
            .frame(maxHeight: 260)

            HStack {
                Button("Restore Containers", role: .destructive) {
                    Task {
                        startupContainerActionInProgress = true
                        startupContainerActionMessage = "Restoring containers. Fortnite will regenerate a fresh one."
                        let outcome = await containerLocator.restoreContainersAndRegenerate()
                        startupContainerActionInProgress = false
                        startupContainerActionMessage = ""
                        showStartupAmbiguousContainerSheet = false
                        handleStartupContainerOutcome(outcome)
                    }
                }
                .disabled(startupContainerActionInProgress)
                .foregroundColor(.red)

                Spacer()

                if !startupAmbiguousAllTiny, startupSuggestedContainer != nil {
                    Button("Continue with Selected") {
                        useSuggestedStartupContainer()
                    }
                    .disabled(startupContainerActionInProgress)
                }

                Button("Verify Container") {
                    Task {
                        startupContainerActionInProgress = true
                        startupContainerActionMessage = "Verifying container. Fortnite will open and close automatically."
                        let outcome = await containerLocator.performVerifyContainerCheck()
                        startupContainerActionInProgress = false
                        startupContainerActionMessage = ""
                        handleStartupContainerOutcome(outcome, verifiedSelection: true)
                    }
                }
                .disabled(startupContainerActionInProgress)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 680)
    }

    @ViewBuilder
    private func containerCard(
        title: String?,
        candidate: FortniteContainerLocator.ContainerCandidate
    ) -> some View {
            VStack(alignment: .leading, spacing: 6) {
                if let title {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.secondary)
                }

                Text(candidate.path)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.secondary.opacity(0.75))
                    .textSelection(.enabled)

                HStack(spacing: 14) {
                    Text("Logs modified: \(formatLogsDate(candidate: candidate))")
                    Text("Size: \(formatBytes(candidate.dataSize))")
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }
        .padding(10)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func formatDate(_ date: Date) -> String {
        if date == .distantPast {
            return "Unknown"
        }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func formatBytes(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private func formatLogsDate(candidate: FortniteContainerLocator.ContainerCandidate) -> String {
        if let date = containerLocator.logsDirectoryModifiedDate(forPath: candidate.path) {
            return formatDate(date)
        }
        return formatDate(candidate.modified)
    }
}

// MARK: - Sidebar View
struct SidebarView: View {
    @AppStorage("showAdvancedTools") private var showAdvancedTools = false
    @Environment(\.colorScheme) private var colorScheme
    @Binding var selection: SidebarSection
    @State private var isAdvancedExpanded = false
    @ObservedObject private var setup = V3SetupModel.shared
    @ObservedObject private var fortDLManager = FortDLManager.shared
    @ObservedObject private var updateAssistantManager = UpdateAssistantManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("FnMacAssistant")
                .font(.title2)
                .fontWeight(.bold)
                .padding(.horizontal, 16)
                .padding(.top, 20)

            VStack(alignment: .leading, spacing: 6) {
                SidebarButton(
                    label: "Dashboard",
                    systemImage: "house.fill",
                    isSelected: selection == .home
                ) { selection = .home }

                SidebarButton(
                    label: SidebarSection.dataManagement.title,
                    systemImage: SidebarSection.dataManagement.symbol,
                    isSelected: selection == .dataManagement
                ) { selection = .dataManagement }

                if showAdvancedTools {
                    SidebarButton(
                        label: "Advanced",
                        systemImage: "wrench.and.screwdriver",
                        isSelected: selection.isAdvanced && !isAdvancedExpanded,
                        disclosureExpanded: isAdvancedExpanded
                    ) {
                        isAdvancedExpanded.toggle()
                    }
                    .accessibilityValue(isAdvancedExpanded ? "Expanded" : "Collapsed")

                    if isAdvancedExpanded {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(SidebarSection.allCases.filter(\.isAdvanced)) { section in
                                SidebarButton(
                                    label: section.title,
                                    systemImage: section.symbol,
                                    isSelected: selection == section
                                ) { selection = section }
                            }
                        }
                        .padding(.leading, 12)
                    }
                }
                SidebarButton(
                    label: "Settings",
                    systemImage: "gearshape.fill",
                    isSelected: selection == .settings
                ) { selection = .settings }
            }
            .padding(.top, 10)
            .padding(.horizontal, 8)
            .focusSection()
            
            Spacer()

            if hasAnyDownloadSummary {
                VStack(alignment: .leading, spacing: 10) {
                    if showsFortniteInstall {
                        downloadSummaryCard(
                            title: "Fortnite",
                            subtitle: setup.installationStatus ?? "Preparing…",
                            progress: setup.installationProgress,
                            progressLabel: "",
                            stateLabel: "In progress",
                            showClear: false,
                            showCancel: true,
                            subtitleLineLimit: 3,
                            onOpen: { selection = .home },
                            onClear: {},
                            onCancel: { setup.installationTask?.cancel() }
                        )
                    }

                    if showAdvancedTools, selection != .gameAssets,
                       (fortDLManager.isDownloading || fortDLManager.isInstalling || fortDLManager.isDone) {
                        downloadSummaryCard(
                            title: "Game Assets",
                            subtitle: assetsSubtitle,
                            progress: fortDLManager.downloadProgress,
                            progressLabel: assetsProgressText,
                            stateLabel: assetsStateLabel,
                            showClear: fortDLManager.isDone,
                            showCancel: fortDLManager.isDownloading,
                            onOpen: {
                                selection = .gameAssets
                            },
                            onClear: {
                                fortDLManager.clearCompletedDownload()
                            },
                            onCancel: {
                                fortDLManager.cancelDownload()
                            }
                        )
                    }

                    if showAdvancedTools, selection != .updateAssistant,
                       (updateAssistantManager.isDownloading || updateAssistantManager.isDone) {
                        downloadSummaryCard(
                            title: "Update Assistant",
                            subtitle: updateAssistantManager.statusMessage,
                            progress: updateAssistantManager.downloadProgress,
                            progressLabel: updateAssistantProgressText,
                            stateLabel: updateAssistantStateLabel,
                            showClear: updateAssistantManager.isDone,
                            showCancel: updateAssistantManager.isDownloading,
                            onOpen: {
                                selection = .updateAssistant
                            },
                            onClear: {
                                updateAssistantManager.stop()
                            },
                            onCancel: {
                                updateAssistantManager.stop()
                            }
                        )
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
            SidebarButton(
                label: "Credits",
                systemImage: SidebarSection.legacyHome.symbol,
                isSelected: selection == .legacyHome
            ) { selection = .legacyHome }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
        .frame(width: 200)
        .onChange(of: selection, initial: true) { _, section in
            if section.isAdvanced { isAdvancedExpanded = true }
        }
        .onChange(of: showAdvancedTools) { _, enabled in
            if !enabled { isAdvancedExpanded = false }
        }
    }

    private var showsFortniteInstall: Bool {
        selection != .home && setup.installationTask != nil
    }

    private var hasAnyDownloadSummary: Bool {
        let hasAssetsDownload = showAdvancedTools && selection != .gameAssets &&
            (fortDLManager.isDownloading || fortDLManager.isInstalling || fortDLManager.isDone)
        let hasUpdateAssistant = showAdvancedTools && selection != .updateAssistant &&
            (updateAssistantManager.isDownloading || updateAssistantManager.isDone)
        return showsFortniteInstall || hasAssetsDownload || hasUpdateAssistant
    }

    private var assetsSubtitle: String {
        if fortDLManager.downloadAllAssets {
            return "All assets"
        }

        let assetsCount = fortDLManager.selectedAssets.count
        let layersCount = fortDLManager.selectedLayers.count

        if layersCount == 1, let layerName = fortDLManager.selectedLayers.first,
           isFullLayerSelected(layerName: layerName) {
            return layerName
        }
        if assetsCount == 1, let name = fortDLManager.selectedAssets.first {
            return name
        }
        if assetsCount > 1 {
            return "Multiple tags"
        }
        if layersCount == 1, let name = fortDLManager.selectedLayers.first {
            return name
        }
        if layersCount > 1 {
            return "Multiple layers"
        }

        return "Game assets"
    }

    private func isFullLayerSelected(layerName: String) -> Bool {
        guard let layer = fortDLManager.layers.first(where: { $0.name == layerName }) else {
            return false
        }
        let assetNames = Set(layer.assets.map(\.name))
        return !assetNames.isEmpty && assetNames.isSubset(of: fortDLManager.selectedAssets)
    }

    private var assetsProgressText: String {
        if fortDLManager.isInstalling {
            return "Installing…"
        }
        if fortDLManager.isDone {
            return "Done"
        }
        return fortDLManager.downloadProgressLabel
    }

    private var assetsStateLabel: String {
        if fortDLManager.isInstalling {
            return "Installing"
        }
        if fortDLManager.isDone {
            return "Done"
        }
        return fortDLManager.downloadPercentageLabel
    }

    private var updateAssistantProgressText: String {
        if updateAssistantManager.isDone {
            return "Done"
        }
        return updateAssistantManager.downloadProgressLabel
    }

    private var updateAssistantStateLabel: String {
        if updateAssistantManager.isDone {
            return "Done"
        }
        return updateAssistantManager.downloadPercentageLabel
    }

    @ViewBuilder
    private func downloadSummaryCard(
        title: String,
        subtitle: String,
        progress: Double?,
        progressLabel: String,
        stateLabel: String,
        showClear: Bool,
        showCancel: Bool,
        subtitleLineLimit: Int = 1,
        onOpen: @escaping () -> Void,
        onClear: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(stateLabel)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            Text(subtitle)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .lineLimit(subtitleLineLimit)

            ProgressView(value: progress)
                .progressViewStyle(.linear)

            HStack {
                Text(progressLabel)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)

                Spacer()

                if showCancel {
                    Button("Cancel") {
                        onCancel()
                    }
                    .font(.system(size: 10))
                    .buttonStyle(.bordered)
                }

                if showClear {
                    Button("Clear") {
                        onClear()
                    }
                    .font(.system(size: 10))
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(8)
        .containerBackground(
            colorScheme == .dark ? .ultraThickMaterial : .regularMaterial,
            for: .window
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.white.opacity(0.1))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onOpen()
        }
    }
}

// MARK: - Sidebar Button 
struct SidebarButton: View {
    let label: String
    let systemImage: String
    let isSelected: Bool
    var disclosureExpanded: Bool? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .frame(width: 20)
                Text(label)
                    .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                Spacer()
                if let disclosureExpanded {
                    Image(systemName: disclosureExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 10)
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .background(RoundedRectangle(cornerRadius: 8).foregroundStyle(backgroundColor))
            .animation(.easeInOut(duration: 0.15), value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }

    private var backgroundColor: Color {
        if isSelected {
            return Color.accentColor.opacity(0.25)
        } else if isHovered {
            return Color.primary.opacity(0.08)
        } else {
            return Color.clear
        }
    }
}

// MARK: - Sidebar Section Enum
enum SidebarSection: String, CaseIterable, Identifiable {
    case home
    case legacyHome
    case patch
    case gameAssets
    case dataManagement
    case updateAssistant
    case faq
    case settings

    var id: String { rawValue }

    var isAdvanced: Bool {
        switch self {
        case .home, .legacyHome, .dataManagement, .settings: false
        default: true
        }
    }

    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .legacyHome: "person.2.fill"
        case .patch: "wrench.and.screwdriver.fill"
        case .gameAssets: "shippingbox.fill"
        case .dataManagement: "externaldrive.fill"
        case .updateAssistant: "arrow.triangle.2.circlepath"
        case .faq: "questionmark.circle.fill"
        case .settings: "gearshape.fill"
        }
    }

    var title: String {
        switch self {
        case .home:
            return "Dashboard"
        case .legacyHome:
            return "Credits"
        case .patch:
            return "Patch"
        case .gameAssets:
            return "Game Assets"
        case .dataManagement:
            return "Data Manager"
        case .updateAssistant:
            return "Update Assistant"
        case .faq:
            return "FAQ"
        case .settings:
            return "Settings"
        }
    }
}

private struct UpdatePromptSheet: View {
    let title: String
    let message: String
    let suppressLabel: String
    @Binding var suppressValue: Bool
    let primaryTitle: String
    let primaryAction: () -> Void
    let secondaryTitle: String
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(.title2)
                .bold()

            Text(message)
                .font(.system(size: 13))
                .foregroundColor(.secondary)

            Toggle(suppressLabel, isOn: $suppressValue)
                .toggleStyle(.checkbox)

            HStack {
                Spacer()
                Button(primaryTitle) {
                    primaryAction()
                    onDismiss()
                }
                Button(secondaryTitle) {
                    onDismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 420)
    }
}
