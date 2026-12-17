//
//  SettingsView.swift
//  FnMacAssistant
//
//  Created by Isacucho on 06/11/25.
//

import SwiftUI

struct SettingsView: View {
    @ObservedObject private var fortDL = FortDLManager.shared
    @State private var confirmFortDLRemoval = false
    @StateObject private var containerLocator = FortniteContainerLocator.shared
    @State private var showResetConfirm = false
    @State private var showContainerAccessAlert = false
    @State private var showExtraContainersSheet = false
    @State private var autoSelectedContainer: FortniteContainerLocator.ContainerCandidate?
    @State private var extraContainers: [FortniteContainerLocator.ContainerCandidate] = []
    @State private var selectedExtraContainerPaths: Set<String> = []
    @State private var deleteExtrasErrorMessage: String?
    @State private var didAttemptInitialContainerDetection = false
    @AppStorage("showAdvancedTools") private var showAdvancedTools = false
    @AppStorage("notificationsEnabled") private var notificationsEnabled = true
    @AppStorage("fortdlUseDownloadOnly") private var fortDLUseDownloadOnly = true
    @AppStorage("fortdlGameDataDownloadPath") private var fortDLDownloadPath = ""
    @AppStorage("appTempFolderPath") private var appTempFolderPath = ""
    @AppStorage(SidebarSection.storageKey) private var startupSidebarSectionRaw = SidebarSection.home.rawValue
    @ObservedObject private var sparkleUpdater = SparkleUpdaterService.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {

                headerSection

                Text("Manage Fortnite setup, tools, storage locations, notifications, and updates.")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 16) {
                    glassSection { V3PreferencesView(category: .setup) }
                    glassSection { V3PreferencesView(category: .ipaTool) }
                    glassSection { V3PreferencesView(category: .unfairPlay) }
                    glassSection { V3PreferencesView(category: .sidelight) }
                    glassSection { V3PreferencesView(category: .tweaks) }

                    if fortDL.helperInstalled {
                        fortDLSettingsCard
                    }

                        glassSection {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("App Temp Folder")
                                    .font(.headline)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Current selected path: \(appTempPathLabel)")
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                HStack(spacing: 12) {
                                    Button("Change Folder…") {
                                        let panel = NSOpenPanel()
                                        panel.title = "Select App Temp Folder"
                                        panel.message = "Choose where FnMacAssistant should store temporary files."
                                        panel.canChooseDirectories = true
                                        panel.canChooseFiles = false
                                        panel.allowsMultipleSelection = false
                                        panel.prompt = "Select"

                                        if panel.runModal() == .OK, let url = panel.url {
                                            appTempFolderPath = url.path
                                        }
                                    }

                                    Button("Use Default") {
                                        appTempFolderPath = ""
                                    }

                                    Button("Open in Finder") {
                                        openAppTempInFinder()
                                    }
                                }
                            }
                        }
                }

                // MARK: - Fortnite Container
                glassSection {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Fortnite Container")
                            .font(.headline)

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Detected Path:")
                                    .font(.subheadline)

                                Text(containerLocator.cachedPath ?? "Not set")
                                    .font(.system(size: 13, weight: .regular, design: .monospaced))
                                    .foregroundColor(.secondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            Divider()

                            AdaptiveRow(spacing: 12) {
                                HStack(spacing: 12) {

                                    Button("Find Automatically") {
                                        let outcome = containerLocator.detectContainerOutcome()

                                        if outcome.accessDenied {
                                            showContainerAccessAlert = true
                                        } else if let result = containerLocator.locateContainerWithDetails() {
                                            containerLocator.cachedPath = result.selected.path
                                            autoSelectedContainer = result.selected
                                            extraContainers = result.additional
                                            selectedExtraContainerPaths = Set(result.additional.map(\.path).filter(FortniteContainerLocator.canDeleteDetectedContainer))
                                            showExtraContainersSheet = !result.additional.isEmpty
                                        } else {
                                            NotificationCenter.default.post(
                                                name: FortniteContainerLocator.requestAutoDetectionNotification,
                                                object: nil
                                            )
                                        }
                                    }
                                    Button("Select Manually…") {
                                        let panel = NSOpenPanel()
                                        panel.title = "Select Fortnite Container Folder"
                                        panel.canChooseDirectories = true
                                        panel.canChooseFiles = false
                                        panel.allowsMultipleSelection = false
                                        panel.directoryURL = FortniteContainerLocator.containersFolder

                                        panel.begin { response in
                                            if response == .OK, let url = panel.url {
                                                containerLocator.manuallySetContainer(path: url.path)
                                            }
                                        }
                                    }

                                    Button(role: .destructive) {
                                        containerLocator.resetContainer()
                                    } label: {
                                        Text("Reset")
                                    }
                                }
                            } trailing: {
                                Button("Show in Finder") {
                                    if let path = containerLocator.cachedPath {
                                        let url = URL(fileURLWithPath: path, isDirectory: true)
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    }
                                }
                                .disabled(containerLocator.cachedPath == nil)
                            }
                    }
                }

                // MARK: - Notifications
                glassSection {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Notifications")
                            .font(.headline)

                            Text("""
FnMacAssistant notifies you when an install, sideload, or download finishes or fails, and when a new Fortnite version is listed in the App Store.
You can disable them at any time.
""")
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)

                            Toggle("Enable notifications", isOn: $notificationsEnabled)
                                .onChange(of: notificationsEnabled) { _, enabled in
                                    if enabled {
                                        NotificationHelper.shared.requestAuthorization()
                                    }
                                }
                    }
                }

                // MARK: - App
                glassSection {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("App Settings")
                            .font(.headline)

                            Toggle("Show advanced tools", isOn: $showAdvancedTools)
                            HStack(spacing: 10) {
                                Text("Open on startup")
                                    .font(.system(size: 13))
                                    .foregroundColor(.secondary)

                                Picker("Open on startup", selection: startupSidebarSectionBinding) {
                                    ForEach(SidebarSection.tabs) { section in
                                        Text(section.title).tag(section.rawValue)
                                    }
                                }
                                .pickerStyle(.menu)
                                .controlSize(.small)
                                .labelsHidden()
                                .frame(minWidth: 120, idealWidth: 180, maxWidth: 180)
                            }
                    }
                }

                // MARK: - Updates
                glassSection {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Updates")
                            .font(.headline)

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Current version: \(sparkleUpdater.currentVersionWithBuild)")
                                    .font(.system(size: 13))
                                    .foregroundColor(.secondary)
                            }

                            if sparkleUpdater.isPrereleaseBuild {
                                Text("You're on a pre-release build.")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.orange)
                            }

                            AdaptiveRow(spacing: 16) {
                                VStack(alignment: .leading, spacing: 8) {
                                    Toggle("Automatically check for updates", isOn: autoCheckBinding)
                                    Toggle("Automatically download updates", isOn: autoDownloadBinding)
                                        .disabled(!sparkleUpdater.automaticallyChecksForUpdates)
                                }
                            } trailing: {
                                HStack(spacing: 8) {
                                    Text("Update Channel")
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary)
                                    Picker("Update Channel", selection: channelBinding) {
                                        ForEach(SparkleUpdaterService.UpdateChannel.allCases) { channel in
                                            Text(channel.title).tag(channel)
                                        }
                                    }
                                    .pickerStyle(.menu)
                                    .controlSize(.small)
                                    .labelsHidden()
                                    .frame(minWidth: 90, idealWidth: 110, maxWidth: 110)
                                }
                            }

                            HStack(spacing: 12) {
                                Button("Check for Updates…") {
                                    sparkleUpdater.checkForUpdates()
                                }
                                .disabled(!sparkleUpdater.canCheckForUpdates)

                                Button("Open Releases") {
                                    openReleasesPage()
                                }
                            }
                    }
                }

                Divider()

                HStack {
                    Spacer()
                    Button(role: .destructive) {
                        showResetConfirm = true
                    } label: {
                        Text("Reset All Settings")
                            .foregroundColor(.red)
                            .padding(.vertical, 6)
                            .padding(.horizontal, 10)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }
            .frame(maxWidth: 900, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onAppear {
            detectContainerIfNeeded()
        }
        .alert("Reset All Settings?", isPresented: $showResetConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                resetAllSettings()
            }
        } message: {
            Text("This will reset download location, container path, manual manifest settings, and warning preferences.")
        }
        .alert("Select a Fortnite Container", isPresented: $showContainerAccessAlert) {
            Button("Select Fortnite Container…") {
                if let url = containerLocator.chooseFortniteContainer() {
                    containerLocator.manuallySetContainer(path: url.path)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(FortniteContainerLocator.containerAccessFailureMessage)
        }
        .sheet(isPresented: $showExtraContainersSheet) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Multiple Fortnite Containers Found")
                    .font(.title3.weight(.semibold))

                Text("FnMacAssistant selected a container automatically. Do you want to delete the other detected containers?")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let selected = autoSelectedContainer {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(FortniteContainerLocator.containerRoleLabel(for: selected.path)) (kept):")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.secondary)
                        Text(selected.path)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(.secondary.opacity(0.75))
                            .textSelection(.enabled)
                        HStack(spacing: 14) {
                            Text("Last modified: \(formatDate(selected.modified))")
                            Text("Size: \(formatBytes(selected.dataSize))")
                        }
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }
                    .padding(10)
                    .background(.ultraThinMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                Text("If you want to use a different container, close this dialog and choose it with Select Manually.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(extraContainers) { candidate in
                            VStack(alignment: .leading, spacing: 6) {
                                Toggle(isOn: Binding(
                                    get: { selectedExtraContainerPaths.contains(candidate.path) },
                                    set: { isOn in
                                        if isOn {
                                            selectedExtraContainerPaths.insert(candidate.path)
                                        } else {
                                            selectedExtraContainerPaths.remove(candidate.path)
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
                                    Text("Last modified: \(formatDate(candidate.modified))")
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
                        showExtraContainersSheet = false
                    }

                    Spacer()

                    Button("Delete Selected", role: .destructive) {
                        deleteSelectedExtraContainers()
                    }
                    .disabled(selectedExtraContainerPaths.isEmpty)
                }
            }
            .padding(20)
            .frame(minWidth: 480, idealWidth: 640, maxWidth: 640)
        }
        .alert("Delete Failed", isPresented: Binding(
            get: { deleteExtrasErrorMessage != nil },
            set: { newValue in
                if !newValue {
                    deleteExtrasErrorMessage = nil
                }
            }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteExtrasErrorMessage ?? "Could not delete selected containers.")
        }
    }

    private var fortDLSettingsCard: some View {
        glassSection {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(fortDL.helperVersion.map { "fort-dl \($0)" } ?? "fort-dl", systemImage: "checkmark.circle")
                        .font(.headline)
                    Spacer()
                    if fortDL.isDownloadingHelper {
                        ProgressView().controlSize(.small)
                    }
                    Button("Update") { Task { await fortDL.downloadHelper() } }
                        .help("Check for and install the latest fort-dl release")
                        .disabled(!fortDL.canManageHelper)
                    Button("Delete…", role: .destructive) { confirmFortDLRemoval = true }
                        .disabled(!fortDL.canManageHelper)
                }
                .confirmationDialog("Delete fort-dl?", isPresented: $confirmFortDLRemoval) {
                    Button("Move to Trash", role: .destructive) { fortDL.removeHelper() }
                } message: {
                    Text("You can download it again from Game Assets.")
                }

                if let status = fortDL.helperError ?? fortDL.helperStatus {
                    Text(status).foregroundStyle(.secondary)
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Text("Game Data Download Path").font(.subheadline)
                    Text(fortDLDownloadPath.isEmpty
                         ? "$CONTAINER/Data/Documents/FortniteGame/PersistentDownloadDir"
                         : fortDLDownloadPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 12) {
                    Button("Change Path…", action: chooseFortDLDownloadPath)
                    Button("Use Default ($CONTAINER)") { fortDLDownloadPath = "" }
                        .disabled(fortDLDownloadPath.isEmpty)
                }

                Toggle("Install assets to ChunkDownload only", isOn: $fortDLUseDownloadOnly)
                if !fortDLUseDownloadOnly {
                    Text("Downloading and installing can temporarily use about twice as much storage.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func chooseFortDLDownloadPath() {
        let panel = NSOpenPanel()
        panel.title = "Select fort-dl Game Data Download Path"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Select"
        if panel.runModal() == .OK, let url = panel.url {
            fortDLDownloadPath = url.path
        }
    }

    // MARK: - Glass Section Builder
    @ViewBuilder
    private func glassSection<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(Color.white.opacity(0.1))
            )
    }

    private func resetAllSettings() {
        containerLocator.resetContainer()

        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "FortniteContainerPath")
        defaults.removeObject(forKey: "fortdlUseDownloadOnly")
        defaults.removeObject(forKey: "fortdlGameDataDownloadPath")
        defaults.removeObject(forKey: "appTempFolderPath")
        defaults.removeObject(forKey: "notificationsEnabled")
        defaults.removeObject(forKey: "startupSidebarSection")
        defaults.removeObject(forKey: "brCosmeticsWarningDisabled")
        defaults.removeObject(forKey: "brCosmeticsWarnedBattleRoyale")
        defaults.removeObject(forKey: "brCosmeticsWarnedRocketRacing")
        defaults.removeObject(forKey: "brCosmeticsWarnedCreative")
        defaults.removeObject(forKey: "brCosmeticsWarnedFestival")
    }

    private var appTempPathLabel: String {
        AppTempDirectory.rootURL().path
            .replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private func openAppTempInFinder() {
        let url = AppTempDirectory.rootURL()
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if !NSWorkspace.shared.open(url) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    private func deleteSelectedExtraContainers() {
        do {
            try containerLocator.deleteContainers(paths: Array(selectedExtraContainerPaths))
            extraContainers.removeAll { selectedExtraContainerPaths.contains($0.path) }
            selectedExtraContainerPaths.removeAll()
            showExtraContainersSheet = false
        } catch {
            deleteExtrasErrorMessage = error.localizedDescription
        }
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

    private func openReleasesPage() {
        if let url = URL(string: "https://github.com/isacucho/FnMacAssistant/releases/latest") {
            NSWorkspace.shared.open(url)
        }
    }

    private func detectContainerIfNeeded() {
        guard !didAttemptInitialContainerDetection else { return }
        didAttemptInitialContainerDetection = true

        guard containerLocator.cachedPath == nil else { return }

        DispatchQueue.global(qos: .userInitiated).async {
            let found = containerLocator.locateContainer()
            DispatchQueue.main.async {
                if containerLocator.cachedPath == nil {
                    containerLocator.cachedPath = found
                }
            }
        }
    }

    private var channelBinding: Binding<SparkleUpdaterService.UpdateChannel> {
        Binding(
            get: { sparkleUpdater.selectedChannel },
            set: { newValue in
                DispatchQueue.main.async {
                    sparkleUpdater.setChannel(newValue)
                }
            }
        )
    }

    private var autoCheckBinding: Binding<Bool> {
        Binding(
            get: { sparkleUpdater.automaticallyChecksForUpdates },
            set: { newValue in
                DispatchQueue.main.async {
                    sparkleUpdater.setAutomaticallyChecksForUpdates(newValue)
                }
            }
        )
    }

    private var autoDownloadBinding: Binding<Bool> {
        Binding(
            get: { sparkleUpdater.automaticallyDownloadsUpdates },
            set: { newValue in
                DispatchQueue.main.async {
                    sparkleUpdater.setAutomaticallyDownloadsUpdates(newValue)
                }
            }
        )
    }

    private var startupSidebarSectionBinding: Binding<String> {
        Binding(
            get: { SidebarSection.startupSection(from: startupSidebarSectionRaw).rawValue },
            set: { startupSidebarSectionRaw = SidebarSection.startupSection(from: $0).rawValue }
        )
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.15))
                    .frame(width: 42, height: 42)
                Image(systemName: "gearshape.fill")
                    .foregroundColor(.accentColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Settings")
                    .font(.largeTitle)
                    .bold()
                Text("Customize preferences")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()
        }
    }
}
