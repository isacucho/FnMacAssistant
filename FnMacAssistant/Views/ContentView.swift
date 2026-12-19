//
//  ContentView.swift
//  FnMacAssistant
//
//  Created by Isacucho on 06/11/25.
//

import Combine
import SwiftUI

struct ContentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var router = AppRouter.shared
    @State private var dropTargeted = false
    @State private var selection: SidebarSection = .home
    @AppStorage(SidebarSection.storageKey) private var startupSidebarSectionRaw = SidebarSection.home.rawValue
    @State private var backStack: [SidebarSection] = []
    @State private var forwardStack: [SidebarSection] = []
    @State private var isTraversingHistory = false
    @State private var isFullScreen = false
    @AppStorage("v3ShowUnfinishedSetup") private var showUnfinishedSetup = true
    @State private var showingV3Setup = false
    @State private var v3SetupStep: V3SetupView.Step?
    @State private var v3SetupMethod: V3InstallMethod?
    @State private var didHandlePrereleaseSheet = false
    @State private var didHandleReleaseNotesSheet = false
    @ObservedObject private var releaseChecker = AppReleaseChecker.shared
    @ObservedObject private var releaseNotesPresenter = ReleaseNotesPresenter.shared
    @ObservedObject private var issueReportPresenter = IssueReportPresenter.shared
    @State private var showingReleaseNotes = false
    @ObservedObject private var sparkleUpdater = SparkleUpdaterService.shared
    @ObservedObject private var dataManager = DataManagementManager.shared
    @ObservedObject private var patchManager = PatchManager.shared
    @ObservedObject private var containerLocator = FortniteContainerLocator.shared
    @ObservedObject private var ipaFetcher = IPAFetcher.shared
    @AppStorage("suppressPrereleasePopupVersion") private var suppressPrereleasePopupVersion = ""
    @State private var startupSheet: StartupSheet?
    @State private var didPresentUnsupportedMacOSSheet = false
    @State private var showExternalDriveWarning = false
    @State private var showDataPathResetPrompt = false
    @State private var startupIssuePath = ""
    @AppStorage("showAdvancedTools") private var showAdvancedTools = false
    @State private var pendingContainerWorkflow: PendingContainerWorkflow?
    @State private var showStartupOperationError = false
    @State private var startupOperationErrorMessage = ""
    @State private var acknowledgedExternalDisconnectPath: String?
    @State private var showStartupFullDiskAlert = false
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

    var body: some View {
        ZStack {
            if reduceTransparency || colorSchemeContrast == .increased {
                Color(nsColor: .windowBackgroundColor)
                    .ignoresSafeArea()
            } else {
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
                .ignoresSafeArea()
            }

            VStack(spacing: 0) {
                TopBar(
                    selection: $selection,
                    showsReleases: selection == .releases,
                    leadingInset: isFullScreen ? 12 : 80,
                    canGoBack: !backStack.isEmpty,
                    canGoForward: !forwardStack.isEmpty,
                    goBack: goBack,
                    goForward: goForward
                )
                .background(WindowChromeConfigurator(isFullScreen: $isFullScreen))

                ZStack {
                    switch selection {
                    case .home:
                        HomeView(selection: $selection)
                    case .tweaks:
                        V3TweaksView()
                    case .updateAssistant:
                        UpdateAssistantView()
                    case .gameAssets:
                        GameAssetsView()
                    case .patch:
                        PatchView()
                    case .dataManagement:
                        DataManagementView()
                    case .releases:
                        ReleasesView()
                    case .faq:
                        FAQView()
                    case .settings:
                        SettingsView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: selection)

                DownloadTrayView()
            }
            .ignoresSafeArea(.container, edges: .top)

            if dropTargeted {
                IPADropHighlight(title: "Drop to use this IPA")
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: { $0.isFileURL && $0.pathExtension.lowercased() == "ipa" }) else { return false }
            return SystemIntegration.shared.openIPA(at: url)
        } isTargeted: { targeted in
            if reduceMotion {
                dropTargeted = targeted
            } else {
                withAnimation(.easeOut(duration: 0.15)) { dropTargeted = targeted }
            }
        }
        .onReceive(router.$request.compactMap { $0 }) { section in
            router.request = nil
            if showAdvancedTools || !section.isAdvanced { selection = section }
        }
        .onChange(of: showAdvancedTools) { _, enabled in
            if !enabled {
                if selection.isAdvanced { selection = .home }
                backStack.removeAll(where: \.isAdvanced)
                forwardStack.removeAll(where: \.isAdvanced)
            }
        }
        .onChange(of: selection) { oldValue, _ in
            if isTraversingHistory {
                isTraversingHistory = false
                return
            }
            if showAdvancedTools || !oldValue.isAdvanced { backStack.append(oldValue) }
            if backStack.count > 50 {
                backStack.removeFirst()
            }
            forwardStack.removeAll()
        }
        .containerBackground(
            colorScheme == .dark ? .ultraThickMaterial : .regularMaterial,
            for: .window
        )
        .sheet(isPresented: $showingV3Setup, onDismiss: {
            v3SetupStep = nil
            v3SetupMethod = nil
            Task {
                await V3SetupModel.shared.refreshSetupStatus()
                if !presentPendingReleaseNotes() {
                    queueNextStartupSheet()
                }
            }
        }) {
            V3SetupView(model: V3SetupModel.shared, initialStep: v3SetupStep, initialMethod: v3SetupMethod)
        }
        .sheet(item: $startupSheet, onDismiss: { presentPendingReleaseNotes() }) { sheet in
            switch sheet {
            case .prerelease:
                UpdatePromptSheet(
                    title: "Pre-release Build",
                    message: prereleaseMessage,
                    suppressLabel: "Do not show again",
                    suppressValue: prereleaseSuppressBinding,
                    primaryTitle: "Open Discord",
                    primaryAction: openDiscord,
                    secondaryTitle: "Close",
                    onDismiss: { startupSheet = nil }
                )
            case .unsupportedMacOS:
                StartupNoticeSheet(
                    title: ipaFetcher.macOSSupportStatus?.title ?? "Unsupported macOS Version",
                    message: ipaFetcher.macOSSupportStatus?.message ?? "This macOS version is not currently supported.",
                    primaryTitle: "Close",
                    onDismiss: {
                        didPresentUnsupportedMacOSSheet = true
                        startupSheet = nil
                    }
                )
            case .releaseNotes:
                if let prompt = releaseChecker.pendingPrompt {
                    ReleaseNotesPromptSheet(
                        prompt: prompt,
                        suppressValue: releaseNotesSuppressBinding(for: prompt),
                        openReleases: {
                            releaseNotesPresenter.isPresented = true
                            startupSheet = nil
                        },
                        installUpdate: {
                            startupSheet = nil
                            sparkleUpdater.checkForUpdates()
                        },
                        onDismiss: { startupSheet = nil }
                    )
                }
            }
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
        .alert("Full Disk Access Needed", isPresented: $showStartupFullDiskAlert) {
            Button("Open Privacy & Security") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
                    NSWorkspace.shared.open(url)
                } else if let fallback = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
                    NSWorkspace.shared.open(fallback)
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
        .sheet(isPresented: $showStartupDuplicateContainersSheet, onDismiss: { presentPendingReleaseNotes() }) {
            duplicateContainersSheet
        }
        .sheet(isPresented: $showStartupAmbiguousContainerSheet, onDismiss: { presentPendingReleaseNotes() }) {
            ambiguousContainersSheet
        }
        .sheet(isPresented: $showingReleaseNotes, onDismiss: {
            releaseNotesPresenter.dismiss()
            queueNextStartupSheet()
        }) {
            ReleasesView(onClose: { showingReleaseNotes = false })
                .frame(minWidth: 620, idealWidth: 680, maxWidth: .infinity, minHeight: 520, idealHeight: 640, maxHeight: .infinity)
                .background {
                    Button("") { showingReleaseNotes = false }
                        .keyboardShortcut(.cancelAction)
                        .opacity(0)
                        .accessibilityHidden(true)
                }
        }
        .sheet(isPresented: $issueReportPresenter.isPresented) {
            IssueReportSheet()
        }
        .onChange(of: releaseNotesPresenter.isPresented) { _, requested in
            if requested {
                presentPendingReleaseNotes()
            } else if showingReleaseNotes {
                showingReleaseNotes = false
            }
        }
        .toolbar(.hidden, for: .windowToolbar)
        .toolbar(removing: .title)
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
            if let raw = notification.userInfo?[FortniteContainerLocator.requestAutoDetectionWorkflowKey] as? String {
                pendingContainerWorkflow = PendingContainerWorkflow(rawValue: raw)
            }
            Task {
                await performStartupContainerDetectionIfNeeded(force: true)
            }
        }
        .task {
            let resolvedStartupSection = SidebarSection.startupSection(from: startupSidebarSectionRaw)
            if resolvedStartupSection.rawValue != startupSidebarSectionRaw {
                startupSidebarSectionRaw = resolvedStartupSection.rawValue
            }
            if resolvedStartupSection != selection {
                isTraversingHistory = true
                selection = resolvedStartupSection
            }

            RemoteBanner.shared.start()
            await presentUnfinishedSetupIfNeeded()
            await ipaFetcher.refreshMacOSSupport()
            queueNextStartupSheet()
            await releaseChecker.checkAtLaunch()
            queueNextStartupSheet()

            await performStartupContainerDetectionIfNeeded()
            performStartupDataPathCheck()
            await monitorExternalDriveDisconnects()
        }
        .task {
            while !Task.isCancelled {
                await V3SetupModel.shared.checkRelease()
                try? await Task.sleep(for: .seconds(7200))
            }
        }
        .onChange(of: startupSheet) { _, newValue in
            if newValue == nil {
                queueNextStartupSheet()
            }
        }
        .onChange(of: showStartupDuplicateContainersSheet) { _, isShown in
            if !isShown { queueNextStartupSheet() }
        }
        .onChange(of: showStartupAmbiguousContainerSheet) { _, isShown in
            if !isShown { queueNextStartupSheet() }
        }
    }

    private func presentUnfinishedSetupIfNeeded() async {
        let setup = V3SetupModel.shared
        await setup.ensureIPAToolChecked()
        await setup.waitUntilIdle()
        await setup.refreshSetupStatus()
        guard showUnfinishedSetup, setup.needsSetupAtLaunch else { return }
        if setup.method == nil {
            v3SetupStep = .welcome
            v3SetupMethod = nil
        } else if setup.method == .exportIPA && setup.email.isEmpty {
            v3SetupStep = .appleAccount
            v3SetupMethod = setup.method
        } else if setup.needsEnrollment && !setup.hasVerifiedEnrollment {
            v3SetupStep = .compatibility
            v3SetupMethod = setup.method
        } else {
            v3SetupStep = .method
            v3SetupMethod = setup.method
        }
        showingV3Setup = true
    }

    private func goBack() {
        guard let previous = backStack.popLast(), previous != selection else { return }
        forwardStack.append(selection)
        isTraversingHistory = true
        selection = previous
    }

    private func goForward() {
        guard let next = forwardStack.popLast(), next != selection else { return }
        backStack.append(selection)
        isTraversingHistory = true
        selection = next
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

    @discardableResult
    private func presentPendingReleaseNotes() -> Bool {
        guard releaseNotesPresenter.isPresented, !showingReleaseNotes, startupSheet == nil, !showingV3Setup,
              !showStartupDuplicateContainersSheet, !showStartupAmbiguousContainerSheet else { return false }
        showingReleaseNotes = true
        return true
    }

    private func queueNextStartupSheet() {
        guard startupSheet == nil, !showingV3Setup, !showingReleaseNotes, !releaseNotesPresenter.isPresented,
              !showStartupDuplicateContainersSheet, !showStartupAmbiguousContainerSheet else { return }

        if !didHandlePrereleaseSheet {
            didHandlePrereleaseSheet = true
            if sparkleUpdater.isPrereleaseBuild && !isPrereleaseSuppressedForCurrent {
                startupSheet = .prerelease
                return
            }
        }

        if ipaFetcher.macOSSupportStatus != nil && !didPresentUnsupportedMacOSSheet {
            startupSheet = .unsupportedMacOS
            return
        }

        if !didHandleReleaseNotesSheet, releaseChecker.pendingPrompt != nil {
            didHandleReleaseNotesSheet = true
            releaseChecker.markPresented()
            startupSheet = .releaseNotes
        }
    }

    private func releaseNotesSuppressBinding(for prompt: AppReleaseChecker.Prompt) -> Binding<Bool> {
        Binding(
            get: { releaseChecker.isSuppressed(prompt) },
            set: { releaseChecker.setSuppressed($0, for: prompt) }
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
        showStartupFullDiskAlert = false

        if outcome.accessDenied {
            startupContainerWasVerified = false
            showStartupFullDiskAlert = true
            return
        }

        if let selected = outcome.selected {
            showStartupAmbiguousContainerSheet = false
            containerLocator.cachedPath = selected.path
            resumePendingContainerWorkflow()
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
        resumePendingContainerWorkflow()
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

    private func resumePendingContainerWorkflow() {
        guard let workflow = pendingContainerWorkflow else { return }
        pendingContainerWorkflow = nil
        let notification = switch workflow {
        case .updateAssistantStart: FortniteContainerLocator.resumeUpdateAssistantNotification
        case .gameAssetsDownload: FortniteContainerLocator.resumeGameAssetsDownloadNotification
        }
        NotificationCenter.default.post(name: notification, object: nil)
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
        startupSelectedExtraContainerPaths = Set(extras.map(\.path).filter(FortniteContainerLocator.canDeleteDetectedContainer))
        DispatchQueue.main.async {
            showStartupDuplicateContainersSheet = true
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
                    title: "\(FortniteContainerLocator.containerRoleLabel(for: selected.path)) (kept):",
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
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(FortniteContainerLocator.containerRoleLabel(for: candidate.path))
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.secondary)
                                    Text(candidate.path)
                                        .font(.system(size: 12, design: .monospaced))
                                        .textSelection(.enabled)
                                }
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
        .frame(minWidth: 480, idealWidth: 640, maxWidth: 640)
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
        .frame(minWidth: 480, idealWidth: 680, maxWidth: 680)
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

private enum PendingContainerWorkflow: String {
    case updateAssistantStart
    case gameAssetsDownload
}

enum SidebarSection: String, CaseIterable, Identifiable {
    case home
    case tweaks
    case patch
    case updateAssistant
    case gameAssets
    case dataManagement
    case releases
    case faq
    case settings

    static let tabs: [SidebarSection] = [.home, .tweaks, .dataManagement]
    static let storageKey = "startupSidebarSection"

    var id: String { rawValue }

    var isAdvanced: Bool { self == .patch || self == .updateAssistant || self == .gameAssets }

    var isStartupSelectable: Bool {
        Self.tabs.contains(self)
    }

    static func startupSection(from raw: String) -> SidebarSection {
        if raw == "dashboard" { return .tweaks }
        guard let section = SidebarSection(rawValue: raw), section.isStartupSelectable else { return .home }
        return section
    }

    var title: String {
        switch self {
        case .home:
            return "Home"
        case .tweaks:
            return "Tweaks"
        case .updateAssistant:
            return "Update Assistant"
        case .gameAssets:
            return "Game Assets"
        case .patch:
            return "Patch"
        case .dataManagement:
            return "Data Manager"
        case .releases:
            return "Releases"
        case .faq:
            return "FAQ"
        case .settings:
            return "Settings"
        }
    }

    var tabTitle: String {
        switch self {
        case .dataManagement:
            return "Data"
        default:
            return title
        }
    }

    var systemImage: String {
        switch self {
        case .home:
            return "house.fill"
        case .releases:
            return "list.bullet.rectangle.portrait.fill"
        case .tweaks:
            return "slider.horizontal.3"
        case .updateAssistant:
            return "arrow.triangle.2.circlepath"
        case .gameAssets:
            return "externaldrive.badge.plus"
        case .patch:
            return "wrench.and.screwdriver.fill"
        case .dataManagement:
            return "externaldrive.fill"
        case .faq:
            return "questionmark.circle.fill"
        case .settings:
            return "gearshape.fill"
        }
    }
}

private enum StartupSheet: String, Identifiable {
    case prerelease
    case unsupportedMacOS
    case releaseNotes

    var id: String { rawValue }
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
        .frame(minWidth: 420, idealWidth: 420, maxWidth: 420)
    }
}

private struct StartupNoticeSheet: View {
    let title: String
    let message: String
    let primaryTitle: String
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(.title2)
                .bold()

            Text(message)
                .font(.system(size: 13))
                .foregroundColor(.secondary)

            HStack {
                Spacer()
                Button(primaryTitle) {
                    onDismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(minWidth: 430, idealWidth: 430, maxWidth: 430)
    }
}

private struct ReleaseNotesPromptSheet: View {
    let prompt: AppReleaseChecker.Prompt
    @Binding var suppressValue: Bool
    let openReleases: () -> Void
    let installUpdate: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(prompt.title)
                .font(.title2)
                .bold()

            Text(prompt.message)
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !prompt.notes.isEmpty {
                ScrollView {
                    Text(prompt.notes)
                        .font(.callout)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 280)
            }

            Toggle("Do not show again for this version", isOn: $suppressValue)
                .toggleStyle(.checkbox)

            HStack {
                Button("Open Release Notes", action: openReleases)
                Spacer()
                if prompt.isUpdate {
                    Button("Update Now", action: installUpdate)
                }
                Button("Close", action: onDismiss)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(minWidth: 480, idealWidth: 520, maxWidth: 520)
    }
}
