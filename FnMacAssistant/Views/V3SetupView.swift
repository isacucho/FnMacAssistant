import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct V3PreferencesView: View {
    enum Category {
        case setup, ipaTool, unfairPlay, sidelight, tweaks
    }

    let category: Category
    @ObservedObject private var model = V3SetupModel.shared
    @AppStorage("v3ShowUnfinishedSetup") private var showUnfinishedSetup = true
    @State private var showingSetup = false
    @State private var showingMethodSelector = false
    @State private var setupStep: V3SetupView.Step?
    @State private var confirmingAccountChange = false
    @State private var confirmingEnrollmentReset = false
    @State private var confirmingExecutableRemoval = false
    @State private var showingUnfairPlaySetup = false
    @State private var confirmingSidelightDeletion = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch category {
            case .setup:
                Text("Fortnite Setup").font(.headline)
                Toggle("Show unfinished setup at launch", isOn: $showUnfinishedSetup)
                LabeledContent("Installation method", value: model.method?.title ?? "Choose in Setup")
                Label(model.setupStatusSummary, systemImage: model.completed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(model.completed ? Color.green : Color.orange)
                HStack {
                    Button("Open Setup…") { openSetup(nil) }
                    Button("Change Installation Method…") { showingMethodSelector = true }
                }
            case .ipaTool:
                ipaToolSettings
            case .unfairPlay:
                Text("UnfairPlay").font(.headline)
                LabeledContent("Enrollment", value: model.enrollmentPresence == .found ? "Saved enrollment found" : "Setup required")
                if let tool = model.unfairPlay {
                    LabeledContent("Executable") {
                        Text(tool.path).lineLimit(1).truncationMode(.middle).help(tool.path)
                        Button("Replace Binary…") {
                            guard let url = chooseExecutable(named: "UnfairPlay") else { return }
                            Task {
                                if await model.selectUnfairPlay(url) {
                                    await model.refreshEnrollment()
                                    await model.checkDownloadOwnership(.unfairPlay)
                                }
                            }
                        }
                        .disabled(model.busy || model.installationTask != nil)
                    }
                }
                HStack {
                    Button("UnfairPlay Setup…") { showingUnfairPlaySetup = true }
                    Button("Reset Enrollment…") { confirmingEnrollmentReset = true }
                    Button(model.hasManagedUnfairPlay ? "Delete Executable…" : "Clear Executable") {
                        if model.hasManagedUnfairPlay {
                            confirmingExecutableRemoval = true
                        } else {
                            Task { await model.clearUnfairPlayExecutable() }
                        }
                    }
                    .disabled(model.unfairPlay == nil)
                }
                if let status = model.enrollmentStatus {
                    Text(status).font(.callout).foregroundStyle(.secondary)
                }
            case .sidelight:
                Text("Sidelight").font(.headline)
                LabeledContent("Sidelight CLI", value: model.sidelight?.path ?? "Unavailable")
                Text("Only sideloading requires the Sidelight CLI. Download it or select an existing installation.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Sideloading Setup…") { openSetup(.method) }
                    if model.canDeleteSidelight {
                        Button("Delete Sidelight…", role: .destructive) { confirmingSidelightDeletion = true }
                        .disabled(model.downloadingSidelight || model.checkingSidelightSession)
                    }
                }
            case .tweaks:
                Text("Tweaks").font(.headline)
                Text("Python tweaks require Python \(V3TweakPython.minimumVersionLabel) or later. FnMacAssistant checks for Python when you install or export with a script selected.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let tool = settingsTool, tool != .ipaTool {
                toolUpdateControls(tool)
                V3ToolGitHubLink(tool: tool)
            }
        }
        .disabled(model.busy || model.installationTask != nil)
        .task {
            if category == .unfairPlay { await model.refreshEnrollment() }
            if category == .setup { await model.refreshSetupStatus() }
            if category == .ipaTool { await model.ensureIPAToolChecked() }
        }
        .task(id: settingsTool.flatMap(model.toolURL)) {
            if let tool = settingsTool { await model.checkDownloadOwnership(tool) }
        }
        .sheet(isPresented: $showingSetup, onDismiss: {
            if category == .setup { Task { await model.refreshSetupStatus() } }
        }) {
            if category == .ipaTool {
                IPAToolSheet(model: model)
            } else {
                V3SetupView(model: model, initialStep: setupStep, initialMethod: category == .sidelight ? .sideloading : nil)
            }
        }
        .sheet(isPresented: $showingMethodSelector, onDismiss: {
            Task { await model.refreshSetupStatus() }
        }) {
            V3SetupView(model: model, methodOnly: true)
        }
        .confirmationDialog("Switch the IPATool Apple Account?", isPresented: $confirmingAccountChange, titleVisibility: .visible) {
            Button("Sign Out and Switch") {
                Task {
                    await model.signOut()
                    if model.email.isEmpty { openSetup(.appleAccount) }
                }
            }
        } message: {
            Text("This signs out the current IPATool session and opens the sign-in form.")
        }
        .sheet(isPresented: $showingUnfairPlaySetup) {
            V3UnfairPlaySetupSheet(model: model)
        }
        .confirmationDialog("Delete saved UnfairPlay enrollment?", isPresented: $confirmingEnrollmentReset, titleVisibility: .visible) {
            Button("Delete Enrollment", role: .destructive) {
                Task { await model.resetEnrollment() }
            }
        } message: {
            Text("This deletes the saved enrollment models in UnfairPlay’s models folder. The selected executable stays configured.")
        }
        .confirmationDialog("Delete UnfairPlay executable?", isPresented: $confirmingExecutableRemoval,
                            titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) { Task { await model.clearUnfairPlayExecutable() } }
        } message: {
            Text("Move the copy of UnfairPlay downloaded by FnMacAssistant to the Trash.")
        }
        .confirmationDialog("Delete Sidelight?", isPresented: $confirmingSidelightDeletion, titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) { Task { await model.deleteSidelight() } }
        } message: {
            Text("Move the copy of Sidelight downloaded by FnMacAssistant to the Trash.")
        }
    }

    private var ipaToolSettings: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("IPATool").font(.headline)
                Spacer()
                Link(destination: V3Tool.ipaTool.githubURL) {
                    HStack(spacing: 4) {
                        Text("GitHub")
                        Image(systemName: "arrow.up.right").font(.caption)
                    }
                }
                .font(.callout)
                .help("View IPATool by majd on GitHub")
            }

            HStack(spacing: 12) {
                settingsIcon("person.crop.circle")
                VStack(alignment: .leading, spacing: 3) {
                    Text("Apple Account").fontWeight(.medium)
                    Text(model.email.isEmpty ? "Signed out" : model.email)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    if model.ipaToolSignedIn {
                        Label("Signed in and ready", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }
                Spacer(minLength: 8)
                if model.ipaToolSignedIn {
                    Button("IPATool Setup…") { openSetup(.appleAccount) }
                        .fixedSize()
                } else {
                    Button("IPATool Setup…") { openSetup(.appleAccount) }
                        .buttonStyle(.borderedProminent)
                        .fixedSize()
                }
                if !model.email.isEmpty {
                    Menu {
                        Button("Switch Account…") { confirmingAccountChange = true }
                        Button("Sign Out") { Task { await model.signOut() } }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Account options")
                    .help("Switch account or sign out")
                }
            }
            if let error = model.ipaAccountError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            Divider()

            HStack(spacing: 12) {
                settingsIcon("terminal")
                VStack(alignment: .leading, spacing: 3) {
                    Text(installationTitle).fontWeight(.medium).foregroundStyle(.primary)
                    if let tool = model.ipaTool {
                        Text(tool.path)
                            .font(.system(.callout, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(tool.path)
                    } else {
                        Text(model.toolStatus).font(.callout)
                    }
                }
                .foregroundStyle(.secondary)
                Spacer()
                if model.canUpdateTool(.ipaTool) {
                    updateButton(.ipaTool, title: model.ipaToolBrew == nil ? "Update" : "Update via Homebrew")
                        .fixedSize()
                }
            }
            if let message = model.toolUpdateMessages[.ipaTool] {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
            Label("IPATool manages your session in Keychain. FnMacAssistant never saves your password.",
                  systemImage: "lock.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var installationTitle: String {
        if model.outdatedIPATool != nil { return "Update required" }
        if model.ipaToolBrew != nil { return "Installed with Homebrew" }
        if model.ipaTool == nil { return "Installation" }
        return model.canUpdateTool(.ipaTool) ? "Installed locally" : "Manual updates"
    }

    private func settingsIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(Color.accentColor)
            .frame(width: 32, height: 32)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityHidden(true)
    }

    private func updateButton(_ tool: V3Tool, title: String) -> some View {
        HStack(spacing: 8) {
            if model.updatingTool == tool {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Checking for updates")
            }
            Button(title) { Task { await model.updateTool(tool) } }
                .disabled(model.downloadingSidelight || model.checkingSidelightSession)
        }
    }

    private var settingsTool: V3Tool? {
        switch category {
        case .setup: nil
        case .ipaTool: .ipaTool
        case .unfairPlay: .unfairPlay
        case .sidelight: .sidelight
        case .tweaks: nil
        }
    }

    @ViewBuilder
    private func toolUpdateControls(_ tool: V3Tool) -> some View {
        if model.toolURL(tool) != nil {
            if model.canUpdateTool(tool) {
                updateButton(tool, title: "Update \(tool.name)")
                if let message = model.toolUpdateMessages[tool] {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                }
            } else {
                Text("This tool wasn't downloaded by FnMacAssistant. You'll have to update it manually.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func openSetup(_ step: V3SetupView.Step?) {
        setupStep = step
        showingSetup = true
    }
}

@MainActor
private func chooseExecutable(named name: String) -> URL? {
    let panel = NSOpenPanel()
    panel.message = "Choose the \(name) executable you trust."
    panel.canChooseDirectories = false
    guard panel.runModal() == .OK, let url = panel.url,
          (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
          FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
    return url
}

struct V3SetupView: View {
    enum Step: String, CaseIterable {
        case welcome, appleAccount, compatibility, method, containers, tweaks

        var title: String {
            switch self {
            case .welcome: "Welcome"
            case .appleAccount: "Apple Account"
            case .compatibility: "UnfairPlay"
            case .method: "Installation Method"
            case .containers: "Review Containers"
            case .tweaks: "Choose Tweaks"
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var model: V3SetupModel
    @ObservedObject private var tweaks = V3InstallController.shared.tweaks
    var initialStep: Step? = nil
    var initialMethod: V3InstallMethod? = nil
    var methodOnly = false
    @AppStorage("v3SetupStep") private var step = Step.welcome
    @State private var hoveredStep: Step?
    @AppStorage("v3DraftInstallMethod") private var draftMethod = ""
    @State private var signingEmail = ""
    @State private var selectedMethod: V3InstallMethod = .directInstall
    @State private var contentHeight: CGFloat = 170
    @State private var confirmingSidelightDeletion = false
    @State private var confirmingSidelightDownload = false
    @State private var confirmingSidelightLogout = false
    @State private var candidates: [FortniteContainerLocator.ReviewCandidate] = []
    @State private var selectedPaths: Set<String> = []
    @State private var containersBlockedFromTrash: Set<String> = []
    @State private var emptiedContainerPaths: Set<String> = []
    @State private var showingCleanupNotice = false
    @State private var scanMessage: String?
    @State private var scanning = false
    @State private var removingContainers = false
    @State private var confirmingRemoval = false
    @State private var confirmingSkip = false

    private struct ContentHeight: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = max(value, nextValue())
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !methodOnly {
                HStack(spacing: 10) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(systemAccent)
                    Text("FnMacAssistant Setup").font(.subheadline.weight(.semibold))
                    Spacer()
                    if let hoveredStep {
                        Text(hoveredStep.title)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .accessibilityHidden(true)
                    }
                    stepNavigation
                }
                .padding(12)
                .background(systemAccent.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch methodOnly ? .method : step {
                    case .welcome: welcome
                    case .appleAccount: IPAToolPane(model: model)
                    case .compatibility: V3UnfairPlayControls(model: model)
                    case .method: methods
                    case .containers: containers
                    case .tweaks: chooseTweaks
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(key: ContentHeight.self, value: geometry.size.height)
                    }
                }
            }
            .frame(height: min(contentHeight + 4, viewportLimit))
            .scrollBounceBehavior(.basedOnSize)
            .onPreferenceChange(ContentHeight.self) { height in
                if height > 0 { contentHeight = height }
            }

            Divider()
            HStack {
                Button(methodOnly ? "Cancel" : "Close") { dismiss() }
                    .disabled(model.busy || scanning || model.downloadingSidelight)
                if !methodOnly && step != .welcome {
                    Button("Back", action: goBack).disabled(model.busy || scanning || model.downloadingSidelight)
                }
                Spacer()
                switch methodOnly ? .method : step {
                case .welcome:
                    Button("Continue") { step = .appleAccount }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                case .appleAccount:
                    setupContinueButton(ready: model.ipaToolSignedIn, next: .compatibility)
                case .compatibility:
                    setupContinueButton(ready: model.hasVerifiedEnrollment, next: .method)
                case .method:
                    if methodOnly {
                        Button("Save") {
                            model.setMethod(selectedMethod)
                            dismiss()
                        }
                        .setupPrimaryAction(enabled: canReviewContainers, defaultAction: true)
                    } else {
                        Button(previousInstallation == nil ? "Continue" : "Review Containers") {
                            navigate(to: previousInstallation == nil ? .tweaks : .containers)
                        }
                        .setupPrimaryAction(enabled: canReviewContainers)
                    }
                case .containers:
                    if candidates.isEmpty || !blockedPathsToReveal.isEmpty {
                        if !blockedPathsToReveal.isEmpty {
                            Button("Show in Finder", action: revealBlockedContainers)
                                .disabled(scanning)
                        }
                        Button("Continue", action: proceedToTweaks)
                            .setupPrimaryAction(enabled: !scanning && canReviewContainers)
                    } else {
                        Button("Skip Deletion") { confirmingSkip = true }
                            .disabled(scanning || !canReviewContainers)
                        Button("Delete Selected…", action: reviewSelected)
                            .setupPrimaryAction(enabled: !scanning && canReviewContainers && !selectedPaths.isEmpty)
                    }
                case .tweaks:
                    Button("Finish Setup", action: finish)
                        .setupPrimaryAction(enabled: canReviewContainers, defaultAction: true)
                }
            }
        }
        .padding(24)
        .frame(minWidth: 480, idealWidth: 580, maxWidth: 580)
        .interactiveDismissDisabled(model.busy || scanning || model.downloadingSidelight)
        .task(id: step) {
            if !methodOnly && step == .appleAccount && model.ipaTool == nil { await model.checkTool() }
        }
        .onAppear {
            if !methodOnly, let initialStep { step = initialStep }
            signingEmail = model.email
            selectedMethod = initialMethod ?? (!methodOnly && initialStep == nil ? V3InstallMethod(rawValue: draftMethod) : nil)
                ?? model.method ?? .directInstall
            if !methodOnly && step == .containers {
                scan()
            }
        }
        .task(id: shouldCheckSidelight ? model.sidelight : nil) {
            if shouldCheckSidelight { await model.checkSidelightSession() }
        }
        .onChange(of: selectedMethod) { _, method in
            if !methodOnly { draftMethod = method.rawValue }
        }
        .modifier(AccountVerification(model: model))
        .alert("Download Sidelight CLI?", isPresented: $confirmingSidelightDownload) {
            Button("Download", action: model.downloadSidelight)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The official Sidelight CLI is a 23.06 MB download. Would you like to proceed?")
        }
        .alert("Sign out of Sidelight?", isPresented: $confirmingSidelightLogout) {
            Button("Sign Out") { Task { await model.signOutOfSidelight() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the selected signing account from this Sidelight installation.")
        }
        .confirmationDialog("Delete Sidelight?", isPresented: $confirmingSidelightDeletion, titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) { Task { await model.deleteSidelight() } }
        } message: {
            Text("Move the copy of Sidelight downloaded by FnMacAssistant to the Trash.")
        }
        .alert("Skip deleting old containers?", isPresented: $confirmingSkip) {
            Button("Go Back", role: .cancel) {}
            Button("Skip Deletion", action: proceedToTweaks)
        } message: {
            Text("Skipping this step isn’t recommended. Unused files from your previous installation will stay on your Mac and take up disk space.")
        }
        .confirmationDialog("Remove selected containers?",
                            isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button("Remove Selected Containers", role: .destructive, action: { trashSelected() })
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("FnMacAssistant will try to move these folders to the Trash. If it can’t move a folder, it will permanently delete its contents.\n\n"
                 + selectedPaths.sorted().joined(separator: "\n"))
        }
        .alert(containersBlockedFromTrash.isEmpty ? "Container Contents Removed" : "Container Cleanup Incomplete",
               isPresented: $showingCleanupNotice) {
            Button("OK", role: .cancel) {}
        } message: {
            if containersBlockedFromTrash.isEmpty {
                Text("macOS kept the container folders, but their contents were removed. The old game data in those folders no longer takes up disk space.")
            } else if emptiedContainerPaths.isEmpty {
                Text("macOS blocked access to the selected folders. Game data may still take up disk space. You can check the folders in Finder or continue setup.")
            } else {
                Text("The emptied folders no longer contain game data. macOS blocked access to other folders, which may still use disk space. You can check them in Finder or continue setup.")
            }
        }
    }

    @ViewBuilder
    private func setupContinueButton(ready: Bool, next: Step) -> some View {
        if !ready {
            Button("Skip Step…") { navigate(to: next) }
                .disabled(model.busy)
        }
        Button("Continue") { navigate(to: next) }
            .setupPrimaryAction(enabled: ready && !model.busy)
    }

    private var systemAccent: Color { Color(nsColor: .controlAccentColor) }

    private var steps: [Step] {
        Step.allCases.filter { $0 != .containers || previousInstallation != nil }
    }

    private var stepNavigation: some View {
        let visibleSteps = steps
        let current = visibleSteps.firstIndex(of: step) ?? 0
        return HStack(spacing: 0) {
            ForEach(Array(visibleSteps.enumerated()), id: \.element) { index, destination in
                Button {
                    navigate(to: destination)
                } label: {
                    Capsule()
                        .fill(index <= current ? systemAccent : Color.secondary.opacity(0.2))
                        .frame(width: destination == step ? 19 : 8, height: 4)
                        .padding(.horizontal, 2.5)
                        .frame(height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside {
                        hoveredStep = destination
                    } else if hoveredStep == destination {
                        hoveredStep = nil
                    }
                }
                .accessibilityLabel("\(destination.title), step \(index + 1) of \(visibleSteps.count)")
                .accessibilityAddTraits(destination == step ? .isSelected : [])
            }
        }
        .disabled(model.busy || scanning || model.downloadingSidelight)
    }

    private func confirmSkippingRequirements(before destination: Step) -> Bool {
        let visibleSteps = steps
        guard let current = visibleSteps.firstIndex(of: step),
              let target = visibleSteps.firstIndex(of: destination), target > current else { return true }
        let crossed = visibleSteps[current..<target]
        var warnings: [String] = []
        if crossed.contains(.appleAccount) && !model.ipaToolSignedIn {
            warnings.append("Without signing in to IPATool, you won’t be able to download Fortnite from the App Store.")
        }
        if crossed.contains(.compatibility) && !model.hasVerifiedEnrollment {
            warnings.append("Without setting up UnfairPlay, you won’t be able to decrypt IPAs downloaded from the App Store.")
        }
        guard !warnings.isEmpty else { return true }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = warnings.count == 1 ? "Skip this step?" : "Skip both setup steps?"
        alert.informativeText = warnings.joined(separator: "\n\n")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: warnings.count == 1 ? "Skip Step" : "Skip Both")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func navigate(to destination: Step) {
        guard destination != step, confirmSkippingRequirements(before: destination) else { return }
        if destination == .tweaks && step == .containers && !candidates.isEmpty && blockedPathsToReveal.isEmpty {
            confirmingSkip = true
            return
        }
        if destination == .containers {
            selectedPaths.removeAll()
            containersBlockedFromTrash.removeAll()
            emptiedContainerPaths.removeAll()
            candidates.removeAll()
        }
        step = destination
        if destination == .containers { scan() }
    }

    private var chooseTweaks: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Choose Tweaks").font(.title.bold())
            Text("Choose the tweaks to include with your installation or IPA export. You can browse the catalogue and change your selection later on the Tweaks tab.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            V3TweakSelectionView(model: tweaks, method: selectedMethod)
            DiscordPresenceRow()
        }
    }

    private var viewportLimit: CGFloat {
        min(490, max(200, (NSScreen.main?.visibleFrame.height ?? 760) - 230))
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Welcome to FnMacAssistant v3").font(.largeTitle.bold())
            Text("Set up the tools you’ll use to get Fortnite from the App Store and choose how to install it.")
            Text("After completing this onboarding, clicking install will download the latest version of Fortnite from the App Store, decrypt it, inject the proper tweaks and install it, with only one click.")
            Text("You can reopen setup and change your installation method in Settings.")
                .foregroundStyle(.secondary)
        }
    }

    private var shouldCheckSidelight: Bool {
        (methodOnly || step == .method) && selectedMethod == .sideloading
    }

    private var canReviewContainers: Bool {
        !model.busy && !model.downloadingSidelight && (selectedMethod != .sideloading
            || (model.sidelightSignedIn && !model.checkingSidelightSession))
    }

    private var methods: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Installation Method").font(.title.bold())
            methodSelector.disabled(model.downloadingSidelight || model.busy)

            VStack(alignment: .leading, spacing: 10) {
                Label(selectedMethod.title, systemImage: methodIcon)
                    .font(.headline)
                Text(selectedMethod.detail).foregroundStyle(.secondary)
                switch selectedMethod {
                case .directInstall:
                    Text("Direct Install builds on the installation techniques developed by Pardox for FnMacInstaller.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                case .sideloading:
                    sideloadingSetup
                case .exportIPA:
                    Label(model.unfairPlay == nil ? (methodOnly ? "Choose UnfairPlay in Settings." : "Choose UnfairPlay in the previous step.") : "UnfairPlay selected", systemImage: "shippingbox")
                        .font(.callout)
                    Text("Selected tweaks are applied to the exported IPA.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 14))

            if !methodOnly {
                Text("You can change this in Settings.").font(.callout).foregroundStyle(.secondary)
            }
            if selectedMethod == .sideloading { V3ToolGitHubLink(tool: .sidelight) }
        }
    }

    @ViewBuilder
    private var methodSelector: some View {
        let options: [V3InstallMethod] = [.directInstall, .sideloading, .exportIPA]
        if #available(macOS 26, *) {
            HStack(spacing: 0) {
                ForEach(options) { method in
                    Button {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                            selectedMethod = method
                        }
                    } label: {
                        Text(method.title)
                            .font(.subheadline.weight(selectedMethod == method ? .semibold : .regular))
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedMethod == method ? .isSelected : [])
                }
            }
            .background {
                GeometryReader { geometry in
                    let width = geometry.size.width / CGFloat(options.count)
                    let index = options.firstIndex(of: selectedMethod) ?? 0
                    Color.clear
                        .frame(width: width, height: geometry.size.height)
                        .glassEffect(.regular.tint(systemAccent.opacity(0.35)).interactive())
                        .offset(x: width * CGFloat(index))
                }
                .allowsHitTesting(false)
            }
            .padding(4)
            .glassEffect(.regular)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Installation Method")
        } else {
            Picker("Installation Method", selection: $selectedMethod) {
                ForEach(options) { method in
                    Text(method.title).tag(method)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.large)
        }
    }

    private var methodIcon: String {
        switch selectedMethod {
        case .directInstall: "desktopcomputer"
        case .sideloading: "signature"
        case .exportIPA: "square.and.arrow.up"
        }
    }

    private var sideloadingSetup: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.downloadingSidelight {
                HStack {
                    ProgressView(value: model.sidelightProgress)
                        .accessibilityLabel("Sidelight download progress")
                    Button("Cancel Download", action: model.cancelSidelightDownload)
                }
                Text(model.sidelightProgress == 1 ? "Verifying Sidelight…" : "Downloading Sidelight…")
                    .font(.callout).foregroundStyle(.secondary)
            } else if model.checkingSidelightSession {
                ProgressView("Checking Sidelight sign-in…")
            } else if let name = model.sidelightName {
                HStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.fill.badge.checkmark")
                        .font(.largeTitle)
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: name)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(name)
                        Text("Signed in")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Sign Out") { confirmingSidelightLogout = true }
                        .disabled(model.busy)
                }
                .modifier(AccountCardStyle())
            } else if model.sidelightValidated, model.sidelight != nil {
                AppleAccountSignInCard(
                    email: $signingEmail,
                    busy: model.busy,
                    buttonTitle: "Sign In to Sidelight",
                    privacyNote: "Sidelight manages your signing session. Some versions save it in a local file. FnMacAssistant doesn’t save your password.",
                    submit: model.signInToSidelight
                )
            } else if model.sidelight == nil {
                Text("Download Sidelight for sideloading or choose an existing CLI. Other installation methods don’t need it.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !model.downloadingSidelight {
                HStack {
                    if !model.canDeleteSidelight {
                        if V3Sideloading.hasManagedCLI {
                            Button("Use Official CLI") { model.setSidelight(V3Sideloading.managedCLI) }
                        } else {
                            Button("Download Official CLI…") { confirmingSidelightDownload = true }
                        }
                    }
                    Button("Choose CLI…") {
                        if let url = chooseExecutable(named: "sidelight-cli") {
                            if url == model.sidelight {
                                Task { await model.checkSidelightSession() }
                            } else {
                                model.setSidelight(url)
                            }
                        }
                    }
                    if model.canDeleteSidelight {
                        Button("Delete Sidelight…", role: .destructive) { confirmingSidelightDeletion = true }
                    }
                }
                .disabled(model.busy || model.checkingSidelightSession)
            }
            if let status = model.sidelightStatus {
                Text(status)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private var previousInstallation: FortniteContainerLocator.PreviousInstallation? {
        switch selectedMethod {
        case .directInstall: .sideloaded
        case .sideloading: .direct
        case .exportIPA: nil
        }
    }

    private var blockedPathsToReveal: Set<String> {
        containersBlockedFromTrash.union(emptiedContainerPaths)
    }

    private var containers: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(previousInstallation == .sideloaded ? "Sideloaded Containers" : "Direct Install Containers")
                .font(.title.bold())
            if !candidates.isEmpty {
                Text(previousInstallation == .sideloaded
                     ? "These containers were used by a previous sideloaded installation. Deselect any you want to keep before switching to Direct Install."
                     : "These containers were used by a previous Direct Install. Deselect any you want to keep before switching to sideloading.")
            }
            if let scanMessage {
                Text(scanMessage).foregroundStyle(.secondary)
            }
            if scanning {
                ProgressView(removingContainers ? "Removing selected containers…" : "Checking for containers…")
            }
            if !blockedPathsToReveal.isEmpty && !candidates.isEmpty {
                Button("Delete Selected…", action: reviewSelected)
                    .disabled(scanning || !canReviewContainers || selectedPaths.isEmpty)
            }
            ForEach(candidates) { candidate in
                Toggle(isOn: Binding(
                    get: { selectedPaths.contains(candidate.path) },
                    set: { selected in
                        if selected { selectedPaths.insert(candidate.path) }
                        else { selectedPaths.remove(candidate.path) }
                    }
                )) {
                    VStack(alignment: .leading) {
                        Text(FortniteContainerLocator.containerRoleLabel(for: candidate.path))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(candidate.path)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        let size = candidate.size.map {
                            ByteCountFormatter.string(fromByteCount: Int64(clamping: $0), countStyle: .file)
                        } ?? "Size unavailable"
                        Text(size).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(scanning)
            }
            HStack {
                Button("Check Again") { scan() }.disabled(scanning)
                Button("Select Fortnite Container…") {
                    guard let url = FortniteContainerLocator.shared.chooseFortniteContainer() else { return }
                    guard previousInstallation?.includes(url.lastPathComponent) == true else {
                        scanMessage = "That container doesn’t belong to the previous installation method."
                        return
                    }
                    scan()
                }
                .disabled(scanning)
            }
        }
    }

    private func revealBlockedContainers() {
        let urls = blockedPathsToReveal.sorted().map { URL(fileURLWithPath: $0, isDirectory: true) }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func scan() {
        guard !scanning, let previousInstallation else { return }
        scanning = true
        scanMessage = nil
        let authorized = FortniteContainerLocator.shared.authorizedContainers
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                FortniteContainerLocator.reviewContainers(in: FortniteContainerLocator.containersFolder,
                                                           from: previousInstallation, authorized: authorized)
            }.value
            emptiedContainerPaths.subtract(FortniteContainerLocator.missingReviewedContainers(emptiedContainerPaths))
            let present = outcome.candidates.filter { !emptiedContainerPaths.contains($0.path) || $0.size != 0 }
            let previousPaths = Set(candidates.map(\.path))
            let detectedPaths = Set(present.map(\.path))
            emptiedContainerPaths.subtract(detectedPaths)
            containersBlockedFromTrash.formIntersection(detectedPaths)
            selectedPaths.formIntersection(detectedPaths)
            selectedPaths.formUnion(detectedPaths.subtracting(previousPaths))
            candidates = present
            if outcome.needsFolderAccess {
                scanMessage = "If macOS asks to access other app data, allow access to check Fortnite’s containers. You can also select a missing Fortnite container directly."
            } else if candidates.isEmpty {
                scanMessage = "No old containers need cleanup. Click Continue to choose your tweaks."
            }
            scanning = false
        }
    }

    private func reviewSelected() {
        guard !scanning, canReviewContainers, !selectedPaths.isEmpty else { return }
        let missing = FortniteContainerLocator.missingReviewedContainers(selectedPaths)
        if !missing.isEmpty {
            removeFromReview(missing)
            scanMessage = selectedPaths.isEmpty
                ? "The selected containers are already gone."
                : "Containers that are already gone were removed from the review."
        }
        confirmingRemoval = !selectedPaths.isEmpty
    }

    private func removeFromReview(_ paths: Set<String>) {
        if let cached = FortniteContainerLocator.shared.cachedPath, paths.contains(cached) {
            FortniteContainerLocator.shared.resetContainer()
        }
        candidates.removeAll { paths.contains($0.path) }
        selectedPaths.subtract(paths)
        containersBlockedFromTrash.subtract(paths)
    }

    private func trashSelected() {
        let requested = selectedPaths
        guard !scanning, let previousInstallation, !requested.isEmpty, canReviewContainers,
              FortniteContainerWriteGuard.confirmCanModifyContainer() else { return }
        removingContainers = true
        scanMessage = nil
        scanning = true
        Task {
            let results = await FortniteContainerLocator.trashReviewedContainers(requested, from: previousInstallation)
            removeFromReview(results.removed.union(results.emptied))
            emptiedContainerPaths.formUnion(results.emptied)
            containersBlockedFromTrash.subtract(requested)
            containersBlockedFromTrash.formUnion(results.permissionDenied)
            scanMessage = results.message.isEmpty ? nil : results.message
            removingContainers = false
            scanning = false
            showingCleanupNotice = !results.emptied.isEmpty || !results.permissionDenied.isEmpty
        }
    }

    private func goBack() {
        let visibleSteps = steps
        guard let index = visibleSteps.firstIndex(of: step), index > 0 else { return }
        navigate(to: visibleSteps[index - 1])
    }

    private func proceedToTweaks() {
        guard canReviewContainers else { return }
        step = .tweaks
    }

    private func finish() {
        guard canReviewContainers else { return }
        model.setMethod(selectedMethod)
        draftMethod = ""
        if UserDefaults.standard.object(forKey: "notificationsEnabled") as? Bool ?? true {
            NotificationHelper.shared.requestAuthorization()
        }
        step = .welcome
        dismiss()
    }
}

private extension View {
    @ViewBuilder
    func setupPrimaryAction(enabled: Bool, defaultAction: Bool = false) -> some View {
        if enabled {
            if defaultAction {
                buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            } else {
                buttonStyle(.borderedProminent)
            }
        } else {
            buttonStyle(.bordered).disabled(true)
        }
    }
}

private struct V3UnfairPlaySetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: V3SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            V3UnfairPlayControls(model: model)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy)
            }
        }
        .padding(24)
        .frame(minWidth: 480, idealWidth: 540, maxWidth: 540)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(model.busy)
    }
}

private struct V3UnfairPlayControls: View {
    @ObservedObject var model: V3SetupModel
    @State private var checking = true
    @State private var detectedEnrollmentApp: V3UnfairPlaySetup.InstalledApp?
    @State private var confirmingDetectedApp = false
    @State private var confirmingWeather = false

    private var accent: Color { model.enrollmentPresence == .found ? .teal : .accentColor }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: model.enrollmentPresence == .found ? "checkmark.shield.fill" : "lock.shield.fill")
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(accent)
                    .frame(width: 54, height: 54)
                    .background(accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("UnfairPlay Setup").font(.title2.bold())
                    Text("Prepare this Mac to use IPAs from your Apple Account.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 10) {
                if let progress = model.enrollmentProgress {
                    ProgressView(progress).controlSize(.small)
                } else if checking {
                    ProgressView("Checking for enrollment and installed apps…").controlSize(.small)
                } else {
                    enrollmentDetails
                }
                if let status = model.enrollmentStatus {
                    Text(status)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))

            if !checking, model.enrollmentPresence != .unavailable {
                controls
                    .disabled(model.busy || model.installationTask != nil)
            }

            V3ToolGitHubLink(tool: .unfairPlay)
        }
        .task { await prepare() }
        .alert("Set Up with Weather?", isPresented: $confirmingWeather) {
            Button("Continue") { Task { await model.enrollUsingWeather(confirmCustomBuild: confirmCustomBuild) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("FnMacAssistant uses the iPhone version of Weather. If needed, it downloads and installs a temporary copy, then removes it after enrollment. macOS will ask for administrator approval for setup and cleanup.")
        }
    }

    @ViewBuilder
    private var enrollmentDetails: some View {
        switch model.enrollmentPresence {
        case .checking:
            ProgressView("Checking enrollment…").controlSize(.small)
        case .unavailable:
            Label("Can’t read the enrollment folder", systemImage: "exclamationmark.circle")
                .font(.headline)
            Button("Check Again") { Task { await prepare() } }
        case .found:
            Label("Saved enrollment found", systemImage: "checkmark.circle.fill")
                .font(.headline)
                .foregroundStyle(.teal)
            if model.unfairPlay == nil {
                detail("Select or download UnfairPlay to use this enrollment.")
            } else {
                detail("This Mac is ready to use UnfairPlay.")
            }
        case .missing:
            if let app = detectedEnrollmentApp {
                Label(app.name, systemImage: "iphone").font(.headline)
                detail("Use this app if it was downloaded with the same Apple Account as IPATool. Otherwise, set up with Weather.")
            } else {
                Label("No eligible iPhone or iPad app found", systemImage: "iphone").font(.headline)
                detail("Use Weather to complete enrollment.")
            }
        }
    }

    @ViewBuilder
    private var controls: some View {
        if !model.hasUnfairPlayExecutable {
            HStack {
                Button("Download UnfairPlay") {
                    Task {
                        await model.downloadUnfairPlay()
                        await prepare()
                    }
                }
                .buttonStyle(.borderedProminent)
                Button("Select Binary…", action: selectBinary)
            }
        } else if model.enrollmentPresence == .missing {
            VStack(spacing: 8) {
                if let app = detectedEnrollmentApp {
                    Button {
                        confirmingDetectedApp = true
                    } label: {
                        ViewThatFits(in: .horizontal) {
                            Text("Set Up with \(app.name)").fixedSize()
                            Text("Use Detected App")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .help("Set Up with \(app.name)")
                    .alert("Set Up with \(app.name)?", isPresented: $confirmingDetectedApp) {
                        Button("Continue") { enroll(with: app.url) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("UnfairPlay requires administrator privileges to complete setup with \(app.name). If you continue, macOS will ask for administrator approval.")
                    }
                    weatherButton
                } else {
                    weatherButton.buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private var weatherButton: some View {
        Button {
            confirmingWeather = true
        } label: {
            Text("Set Up with Weather…").frame(maxWidth: .infinity)
        }
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func prepare() async {
        checking = true
        await model.validateStoredUnfairPlay()
        await model.refreshEnrollment()
        if model.unfairPlay == nil,
           FileManager.default.isExecutableFile(atPath: V3UnfairPlaySetup.managedExecutable.path),
           await model.selectUnfairPlay(V3UnfairPlaySetup.managedExecutable) {
            await model.refreshEnrollment()
        }
        await model.checkDownloadOwnership(.unfairPlay)
        if model.enrollmentPresence == .missing {
            detectedEnrollmentApp = await V3UnfairPlaySetup.discoverApps().first
        }
        checking = false
    }

    private func enroll(with url: URL) {
        Task { await model.enrollUsingInstalledApp(at: url, confirmCustomBuild: confirmCustomBuild) }
    }

    private func selectBinary() {
        guard let url = chooseExecutable(named: "UnfairPlay") else { return }
        Task {
            guard await model.selectUnfairPlay(url) else { return }
            await prepare()
        }
    }

}

@MainActor
private func confirmCustomBuild(_ executable: URL) -> Bool {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "Run Custom UnFairPlay Build?"
    alert.informativeText = """
    This build will run with administrator privileges. Continue only if you trust it.

    \(executable.path)
    """
    alert.addButton(withTitle: "Continue")
    alert.addButton(withTitle: "Cancel")
    alert.buttons[0].keyEquivalent = ""
    alert.buttons[1].keyEquivalent = "\u{1b}"
    return alert.runModal() == .alertFirstButtonReturn
}

private struct V3ToolGitHubLink: View {
    let tool: V3Tool

    var body: some View {
        Link("View \(tool.name) by \(tool.author) on GitHub", destination: tool.githubURL)
            .font(.callout)
    }
}

private struct AccountVerification: ViewModifier {
    @ObservedObject var model: V3SetupModel
    @State private var verificationCode = ""

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $model.verificationRequested) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Apple Account Verification").font(.title2.bold())
                    Text("Enter the verification code requested by \(model.verificationTool).")
                    SecureField("Verification code", text: $verificationCode)
                    if model.verificationTool == "IPATool" {
                        VStack(alignment: .leading, spacing: 5) {
                            Label("Didn’t receive a code?", systemImage: "exclamationmark.triangle")
                                .font(.callout.weight(.semibold))
                            Text("IPATool may request a verification code even if your Apple Account email or password is incorrect. If you haven’t received a code, go back and check your credentials.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12)
                        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                    }
                    HStack {
                        Button(model.verificationTool == "IPATool" ? "Back to Sign In" : "Cancel") {
                            verificationCode = ""
                            model.respondToVerification(nil)
                        }
                        Spacer()
                        Button("Verify") {
                            let code = verificationCode
                            verificationCode = ""
                            model.respondToVerification(code)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(verificationCode.count != 6 || !verificationCode.allSatisfy { $0.isASCII && $0.isNumber })
                    }
                }
                .padding(24)
                .frame(minWidth: 360, idealWidth: 400, maxWidth: 400)
                .interactiveDismissDisabled()
            }
    }
}

private struct IPAToolSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: V3SetupModel

    var body: some View {
        VStack(alignment: .trailing, spacing: 18) {
            IPAToolPane(model: model)
            Divider()
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(model.busy)
        }
        .padding(24)
        .frame(minWidth: 480, idealWidth: 560, maxWidth: 560)
        .interactiveDismissDisabled(model.busy)
        .modifier(AccountVerification(model: model))
        .task { if model.ipaTool == nil { await model.checkTool() } }
    }
}

private struct IPAToolPane: View {
    @ObservedObject var model: V3SetupModel
    @State private var email = ""
    @State private var needsHomebrew = false
    @State private var plan: V3SetupModel.IPAInstallPlan?
    @State private var confirmingDownload = false

    private func prepareDownload(brew: URL? = nil) {
        Task {
            plan = await model.prepareIPAInstall(brew: brew)
            confirmingDownload = plan != nil
        }
    }

    private func downloadMessage(_ plan: V3SetupModel.IPAInstallPlan) -> String {
        guard let bytes = plan.bytes, bytes > 0 else {
            return "The download size is unavailable. Would you like to proceed anyway?"
        }
        let size = (Double(bytes) / 1_000_000).formatted(.number.precision(.fractionLength(2)))
        if plan.brew != nil {
            return "The IPATool package is \(size) MB. Homebrew may use a cached copy or download additional dependencies."
        }
        return "The download is \(size) MB. Allow extra disk space for installation."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "shippingbox.fill")
                    .font(.title)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 44, height: 44)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text("IPATool").font(.title.bold())
                    Text(model.toolStatus).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if model.busy && model.ipaDownload == nil && !model.installingWithBrew {
                    ProgressView().controlSize(.small)
                }
            }

            if model.ipaDownload != nil || model.installingWithBrew {
                HStack(spacing: 14) {
                    ProgressView(value: model.ipaProgress)
                        .progressViewStyle(.linear)
                        .accessibilityLabel("IPATool download")
                    if let progress = model.ipaProgress {
                        Text(progress, format: .percent.precision(.fractionLength(2))).monospacedDigit()
                    }
                    if let download = model.ipaDownload {
                        Button("Cancel") { download.cancel() }
                    }
                }
            } else if model.ipaTool != nil {
                account
                    .disabled(model.busy)
            } else if model.outdatedIPATool != nil {
                if model.canUpdateTool(.ipaTool) {
                    Button(model.ipaToolBrew == nil ? "Update IPATool" : "Update via Homebrew") {
                        Task { await model.updateTool(.ipaTool) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy || model.downloadingSidelight || model.checkingSidelightSession || model.installationTask != nil)
                    if let message = model.toolUpdateMessages[.ipaTool] {
                        Text(message).font(.callout).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Update IPATool manually or select a newer binary.").font(.callout)
                }
            } else if model.toolMissing && !model.busy {
                installOptions
            }

            HStack {
                V3ToolGitHubLink(tool: .ipaTool)
                Spacer()
                Button("Check Again") { Task { await model.checkTool() } }
                Divider().frame(height: 12)
                Button("Select Binary…") {
                    if let url = chooseExecutable(named: "ipatool") {
                        Task { await model.checkTool(selection: url) }
                    }
                }
            }
            .font(.callout)
            .buttonStyle(.link)
            .disabled(model.busy)
        }
        .alert(plan?.brew == nil ? "Download IPATool locally?" : "Install IPATool with Homebrew?",
               isPresented: $confirmingDownload, presenting: plan) { pending in
            Button("Download and Install") { model.installIPATool(pending) }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(downloadMessage(pending))
        }
        .alert("Homebrew is required to install globally", isPresented: $needsHomebrew) {
            Button("Download Homebrew…") { NSWorkspace.shared.open(URL(string: "https://brew.sh/")!) }
            Button("Install Locally") { prepareDownload() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Open the Homebrew website for installation instructions, then try again. You can also install IPATool just for FnMacAssistant without Homebrew.")
        }
    }

    private var installOptions: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Label("Keep a private copy for FnMacAssistant. No Homebrew required.", systemImage: "app")
                Spacer()
                Button("Install Locally") { prepareDownload() }
                    .buttonStyle(.borderedProminent)
            }
            Divider()
            HStack(spacing: 12) {
                Label("Use Homebrew to make IPATool available in Terminal and other apps.", systemImage: "terminal")
                Spacer()
                Button("Install Globally") {
                    guard let brew = IPAToolHomebrew.executable else {
                        needsHomebrew = true
                        return
                    }
                    prepareDownload(brew: brew)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private var account: some View {
        let privacyNote = "Your login token is stored in your keychain and managed by IPATool. Your password isn't saved by FnMacAssistant or IPATool."
        if model.email.isEmpty {
            AppleAccountSignInCard(email: $email, busy: model.busy, buttonTitle: "Sign In",
                                   privacyNote: privacyNote, submit: model.signIn)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.fill.badge.checkmark")
                        .font(.largeTitle)
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Signed in").font(.callout).foregroundStyle(.secondary)
                        Text(model.email).font(.headline).textSelection(.enabled)
                    }
                    Spacer()
                    Button("Sign Out") { Task { await model.signOut() } }
                }
                Divider()
                AccountPrivacyNote(text: privacyNote)
            }
            .modifier(AccountCardStyle())
        }
    }
}

private struct AppleAccountSignInCard: View {
    @Binding var email: String
    let busy: Bool
    let buttonTitle: String
    let privacyNote: String
    let submit: @MainActor (String, String) async -> Void
    @State private var password = ""
    @FocusState private var passwordFocused: Bool

    private var canSignIn: Bool {
        !busy && !email.isEmpty && !password.isEmpty
    }

    private func signIn() {
        guard canSignIn else { return }
        let submittedEmail = email
        let submittedPassword = password
        Task {
            await submit(submittedEmail, submittedPassword)
            password = ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Sign in with your Apple Account", systemImage: "person.crop.circle")
                .font(.headline)
            TextField("Apple Account email", text: $email)
                .textContentType(.emailAddress)
                .onSubmit {
                    if password.isEmpty {
                        passwordFocused = true
                    } else {
                        signIn()
                    }
                }
            SecureField("Password", text: $password)
                .textContentType(.password)
                .focused($passwordFocused)
                .onSubmit(signIn)
            HStack(spacing: 12) {
                Button(buttonTitle, action: signIn)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSignIn)
                Text("First login might take a few minutes.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Divider()
            AccountPrivacyNote(text: privacyNote)
        }
        .modifier(AccountCardStyle())
        .disabled(busy)
    }
}

private struct AccountPrivacyNote: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "lock.fill")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct AccountCardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.roundedBorder)
            .controlSize(.large)
            .padding(16)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
    }
}
