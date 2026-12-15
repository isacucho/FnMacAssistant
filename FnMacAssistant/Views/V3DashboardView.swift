import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct V3DashboardView: View {
    @ObservedObject private var setup = V3SetupModel.shared
    @AppStorage("v3TweakPythonPath") private var tweakPythonPath = ""
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingSetup = false
    @State private var setupStep: V3SetupView.Step?
    @State private var detectedVersion: String?
    @State private var source: (url: URL, metadata: V3IPAArchive.Metadata)?
    @State private var pinnedVersion: String?
    @State private var message: String?
    @State private var archiveBusy = false
    @State private var dropTargeted = false
    @State private var needsUnfairPlaySetup = false
    @StateObject private var tweaks = V3TweakSelection()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                dashboardHeader
                HStack(alignment: .top, spacing: 14) {
                    versionCard("Installed", icon: "internaldrive", version: detectedVersion, fallback: "Fortnite not installed") {
                        if detectedVersion != nil {
                            Text(setup.installedMethodLabel).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    versionCard("App Store", icon: "arrow.down.circle",
                                version: setup.publicVersion, fallback: "Availability unknown",
                                checking: setup.checkingRelease,
                                refresh: { Task { await setup.checkRelease() } }) {
                        if !setup.checkingRelease, let status = setup.releaseStatus {
                            Text(status).font(.callout).foregroundStyle(.secondary)
                        } else if setup.publicVersion != nil {
                            Text("Latest version available").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }

                V3TweakSelectionView(model: tweaks, method: setup.method,
                                     updateInstalledTweaks: tweakUpdateAction)
                    .padding(18)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .disabled(setup.installationTask != nil)

                installCard
            }
            .frame(maxWidth: 860)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $showingSetup) { V3SetupView(model: setup, initialStep: setupStep) }
        .task {
            refreshInstalledVersion()
            pinnedVersion = try? await V3IPAArchive.shared.pinned()?.metadata.version
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshInstalledVersion() }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !archiveBusy, setup.installationTask == nil,
                  let url = urls.first(where: { $0.isFileURL && $0.pathExtension.lowercased() == "ipa" }) else { return false }
            inspectIPA(url)
            return true
        } isTargeted: { dropTargeted = $0 }
        .onReceive(AppRouter.shared.$pendingIPA.compactMap { $0 }) { url in
            AppRouter.shared.pendingIPA = nil
            guard !archiveBusy, setup.installationTask == nil else { return }
            inspectIPA(url)
        }
        .onReceive(AppRouter.shared.$importIPARequested.filter { $0 }) { _ in
            AppRouter.shared.importIPARequested = false
            guard !archiveBusy, setup.installationTask == nil else { return }
            DispatchQueue.main.async { importIPA() }
        }
        .overlay {
            if dropTargeted {
                IPADropHighlight(title: "Drop to use this IPA")
            }
        }
    }

    private var systemAccent: Color { Color(nsColor: .controlAccentColor) }

    private var dashboardHeader: some View {
        HStack(spacing: 14) {
            Image(systemName: "gamecontroller.fill")
                .font(.system(size: 23, weight: .medium))
                .foregroundStyle(systemAccent)
                .frame(width: 54, height: 54)
                .background(systemAccent.opacity(0.14), in: RoundedRectangle(cornerRadius: 15))
            Text("Fortnite").font(.largeTitle.bold())
            Spacer()
            Button("Setup…", systemImage: "slider.horizontal.3") {
                setupStep = nil
                showingSetup = true
            }
                .disabled(setup.installationTask != nil)
        }
        .padding(18)
        .background {
            RoundedRectangle(cornerRadius: 18)
                .fill(LinearGradient(colors: [systemAccent.opacity(0.19), systemAccent.opacity(0.04)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        }
    }

    private func versionCard<Detail: View>(_ title: String, icon: String, version: String?, fallback: String,
                                           checking: Bool = false, refresh: (() -> Void)? = nil,
                                           @ViewBuilder detail: () -> Detail) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(title, systemImage: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if let refresh {
                    Button(action: refresh) {
                        ZStack {
                            if checking {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.callout.weight(.medium))
                            }
                        }
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .disabled(checking)
                    .accessibilityLabel(checking ? releaseLoadingMessage : "Check Again")
                    .help(checking ? releaseLoadingMessage : "Check Again")
                }
            }
            .frame(minHeight: 22)
            Text(version ?? fallback)
                .font(version == nil ? .headline : .title2.bold())
                .monospacedDigit()
                .frame(minHeight: 26)
            detail()
        }
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var installCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Installation method").font(.headline)
                    Text(setup.method?.title ?? "Choose an installation method in Setup.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    if needsMethod {
                        setupStep = .method
                        showingSetup = true
                    } else {
                        startInstall()
                    }
                } label: {
                    Group {
                        if needsMethod {
                            Label("Choose Method…", systemImage: "slider.horizontal.3")
                        } else {
                            Label(setup.method == .exportIPA ? "Export IPA…" : "Install",
                                  systemImage: setup.method == .exportIPA ? "square.and.arrow.up" : "arrow.down")
                        }
                    }
                        .font(.headline)
                        .frame(minWidth: 116)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(systemAccent)
                .disabled((!needsMethod && !canInstall) || archiveBusy || setup.installationTask != nil)
            }

            Divider()
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("IPA").font(.headline)
                    Text(sourceDetail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Menu {
                    Button {
                        source = nil
                    } label: {
                        Label("Latest from the App Store\(setup.publicVersion.map { " (\($0))" } ?? "")",
                              systemImage: source == nil ? "checkmark" : "bag")
                    }
                    if let pinnedVersion {
                        Button(action: useCachedIPA) {
                            Label("Saved IPA (\(pinnedVersion))", systemImage: "archivebox")
                        }
                    }
                    Button(action: importIPA) {
                        Label("Choose IPA File…", systemImage: "doc.badge.plus")
                    }
                    if setup.method == .sideloading, source != nil || setup.lastSideloadSource != nil {
                        Divider()
                        Button(action: cacheIPA) {
                            Label("Save This IPA for Reinstalling", systemImage: "square.and.arrow.down")
                        }
                    }
                } label: {
                    Text(sourceTitle)
                        .lineLimit(1)
                        .frame(minWidth: 180, alignment: .leading)
                }
                .menuStyle(.button)
                .fixedSize()
                .accessibilityLabel("IPA source: \(sourceTitle)")
            }
            .disabled(archiveBusy || setup.installationTask != nil)

            if setup.installationTask != nil {
                if let progress = setup.installationProgress {
                    ProgressView(value: progress)
                } else {
                    ProgressView()
                }
                HStack {
                    Text(setup.installationStatus ?? "Preparing…").font(.callout)
                    Spacer()
                    Button("Cancel") { setup.installationTask?.cancel() }
                }
            } else {
                if let message = message ?? setup.installationStatus {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if needsUnfairPlaySetup, setup.enrollmentPresence != .found {
                    Button("Finish UnfairPlay Setup…", systemImage: "lock.shield") {
                        setupStep = .compatibility
                        showingSetup = true
                    }
                }
                if setup.method != nil, let reason = installUnavailableReason, reason != (message ?? setup.installationStatus) {
                    if setup.checkingRelease && reason == releaseLoadingMessage {
                        ProgressView(reason).controlSize(.small)
                    } else {
                        Label(reason, systemImage: "info.circle").font(.callout)
                    }
                }
            }
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var needsMethod: Bool { setup.method == nil }

    private var sourceTitle: String {
        if let source { return "\(source.url.lastPathComponent) · \(source.metadata.version)" }
        return "App Store · \(setup.publicVersion ?? "Latest")"
    }

    private var sourceDetail: String {
        if source != nil { return "Installs the IPA you chose." }
        if setup.method == .sideloading {
            return "Downloads the latest version with IPATool. Save an IPA to reinstall the same version when signing expires."
        }
        return "Downloads the latest version with IPATool."
    }

    private let releaseLoadingMessage = "Fetching current App Store version…"

    private var canInstall: Bool { installUnavailableReason == nil }

    private var installUnavailableReason: String? {
        guard let method = setup.method else { return "Choose an installation method in Setup." }
        if selectedTweaks.contains(where: { $0.kind == .binaryPatch }) {
            return "Choose ZIP bundles with a main.py entry point for binary patches."
        }
        switch method {
        case .directInstall:
            if source == nil && setup.unfairPlay == nil { return "Set up UnfairPlay to decrypt App Store downloads." }
        case .exportIPA:
            guard setup.unfairPlay != nil else { return "Choose your enrolled UnfairPlay tool in Setup." }
        case .sideloading:
            if source == nil && setup.unfairPlay == nil { return "Set up UnfairPlay to decrypt App Store downloads." }
            guard setup.sidelight != nil else { return "Install or choose Sidelight in Setup." }
        }
        guard source != nil || (setup.publicVersion != nil && setup.ipaTool != nil && !setup.email.isEmpty) else {
            if setup.checkingRelease { return releaseLoadingMessage }
            return "Import an IPA or sign in to IPATool to download Fortnite."
        }
        return nil
    }

    private func prepareTweakPython(for selection: [V3Tweak]) async throws -> URL? {
        guard selection.contains(where: { $0.kind.runsScript }) else { return nil }
        setup.installationStatus = "Checking Python for selected tweaks…"
        let availability = try await V3TweakPython.availability(configuredPath: tweakPythonPath)
        try Task.checkCancellation()
        if case .ready(let url) = availability { return url }

        let alert = NSAlert()
        alert.messageText = "Python \(V3TweakPython.minimumVersionLabel) or Later Required"
        switch availability {
        case .ready:
            return nil
        case .update(let interpreter, let brew):
            alert.informativeText = "Homebrew Python \(interpreter.versionLabel) is too old for the selected tweaks. Install the current Homebrew Python to continue."
            alert.addButton(withTitle: "Update with Homebrew")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { throw CancellationError() }
            setup.installationStatus = "Updating Python with Homebrew…"
            return try await V3TweakPython.update(using: brew)
        case .download:
            alert.informativeText = "Download the standalone Python runtime for Apple Silicon (about 23.4 MB). FnMacAssistant will keep it in its Application Support folder for future tweaks."
            alert.addButton(withTitle: "Download Python")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { throw CancellationError() }
            setup.installationStatus = "Downloading the standalone Python runtime…"
            return try await V3ToolDownload().installTweakPython(to: V3TweakPython.managedDirectory) { _ in }
        }
    }

    private var selectedTweaks: [V3Tweak] {
        guard setup.method != nil else { return [] }
        return tweaks.tweaks.filter { tweaks.selected.contains($0.id) }
    }

    private func refreshInstalledVersion() {
        detectedVersion = V3Sideloading.installed()?.version
        setup.reconcileInstalledMethod()
    }

    private var canUpdateInstalledTweaks: Bool {
        setup.method == .directInstall && detectedVersion != nil && setup.installedMethodLabel == "Direct Install"
    }

    private var tweakUpdateAction: (() -> Void)? {
        guard canUpdateInstalledTweaks else { return nil }
        return { updateInstalledTweaks() }
    }

    private func updateInstalledTweaks() {
        guard canUpdateInstalledTweaks, setup.installationTask == nil, !tweaks.tweaks.isEmpty else { return }
        message = nil
        setup.installationStatus = "Checking for tweak updates…"
        setup.installationTask = Task {
            defer {
                setup.installationTask = nil
                setup.installationProgress = nil
            }
            do {
                await tweaks.refresh()
                try Task.checkCancellation()
                guard !tweaks.tweaks.isEmpty else {
                    setup.installationStatus = tweaks.status ?? "The tweak catalogue could not be loaded."
                    return
                }
                let selection = selectedTweaks
                guard !selection.contains(where: { $0.kind == .binaryPatch }) else {
                    setup.installationStatus = "Choose ZIP bundles with a main.py entry point for binary patches."
                    return
                }
                let receipt = scriptReceipt(for: selection)
                guard let installed = V3DirectInstall.installedScripts() else {
                    setup.installationStatus = "Update Tweaks requires a launcher-free Direct Install."
                    return
                }
                let scriptsChanged = installed != receipt
                let python = scriptsChanged ? try await prepareTweakPython(for: selection) : nil
                setup.installationStatus = "Preparing selected tweaks…"
                let required = scriptsChanged ? selection : selection.filter { $0.kind == .dylib || $0.kind == .both }
                let artifacts = try await tweaks.artifacts(for: required)
                let patches = V3DirectInstall.BinaryPatches(
                    scripts: artifacts.filter { $0.lastPathComponent == "main.py" },
                    python: python, receipt: receipt
                )
                let substrate = try await tweaks.substrate(for: selection)
                try await V3DirectInstall.updateTweaks(
                    dylibs: artifacts.filter { $0.pathExtension == "dylib" } + tweaks.selectedLocalDylibs,
                    patches: patches, substrate: substrate
                ) { status, progress in
                    setup.installationStatus = status
                    setup.installationProgress = progress
                }
            } catch is CancellationError {
                setup.installationStatus = "Tweak update canceled."
            } catch {
                await reportInstallFailure(error)
            }
        }
    }

    private func scriptReceipt(for selection: [V3Tweak]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: selection.filter { $0.kind.runsScript }.map { ($0.id, $0.sha256.lowercased()) })
    }

    private func reportInstallFailure(_ error: Error) async {
        if case V3IPAExport.Failure.notEnrolled = error {
            needsUnfairPlaySetup = true
            await setup.refreshEnrollment()
        }
        setup.installationStatus = error.localizedDescription
    }

    private func startInstall() {
        guard canInstall, setup.installationTask == nil else { return }
        needsUnfairPlaySetup = false
        if setup.method == .exportIPA {
            startExport()
            return
        }
        let directInstall = setup.method == .directInstall
        let localDylibs = directInstall ? tweaks.selectedLocalDylibs : []
        let sidelight = directInstall ? nil : setup.sidelight
        let input = source?.url
        let executable = setup.ipaTool
        let release = setup.publicVersion
        let selection = selectedTweaks
        let expectedVersion = source?.metadata.version ?? release
        message = nil
        setup.installationStatus = directInstall ? "Preparing Direct Install…" : "Checking Sidelight sign-in…"
        setup.installationTask = Task {
            defer { setup.installationTask = nil; setup.installationProgress = nil }
            do {
                if !directInstall {
                    await setup.checkSidelightSession()
                    guard let sidelight, setup.sidelight == sidelight, setup.sidelightSignedIn else {
                        setup.installationStatus = setup.sidelightStatus ?? "Sign in to Sidelight in Setup before installing."
                        return
                    }
                }
                let python = try await prepareTweakPython(for: selection)
                setup.installationStatus = input == nil ? "Downloading from the App Store…" : "Preparing the imported IPA…"
                let artifacts = try await tweaks.artifacts(for: selection)
                let dylibs = artifacts.filter { $0.pathExtension == "dylib" }
                let scripts = artifacts.filter { $0.lastPathComponent == "main.py" }
                let prepared = try await V3Sideloading.prepare(source: input, executable: executable, expectedVersion: release,
                                                                  progress: showDownloadProgress)
                var keepIPA = input == nil
                defer { if !keepIPA { try? FileManager.default.removeItem(at: prepared.cleanupURL) } }
                guard prepared.metadata.version == expectedVersion else { throw V3Sideloading.Failure.versionChanged }
                var installIPA = prepared.url
                defer {
                    if installIPA != prepared.url { try? FileManager.default.removeItem(at: installIPA) }
                }
                if input == nil, let unfairPlay = setup.unfairPlay {
                    setup.installationProgress = nil
                    setup.installationStatus = "Decrypting the App Store IPA…"
                    let decrypted = prepared.url.deletingLastPathComponent()
                        .appendingPathComponent("decrypted.ipa")
                    _ = try await V3IPAExport.export(source: prepared.url, to: decrypted, unfairPlay: unfairPlay,
                                                     directTemporaryOutput: true) {
                        keepIPA = false
                        try? FileManager.default.removeItem(at: prepared.url)
                    }
                    installIPA = decrypted
                    setup.markEnrollmentVerified(for: unfairPlay)
                }
                if directInstall {
                    setup.installationStatus = "Preparing Direct Install…"
                    setup.installationProgress = nil
                    let patches = V3DirectInstall.BinaryPatches(scripts: scripts, python: python,
                                                                receipt: scriptReceipt(for: selection))
                    let substrate = try await tweaks.substrate(for: selection)
                    try await V3DirectInstall.install(ipa: installIPA, dylibs: dylibs + localDylibs,
                                                      patches: patches, substrate: substrate) { status, progress in
                        setup.installationStatus = status
                        setup.installationProgress = progress
                    }
                    refreshInstalledVersion()
                    setup.installationStatus = "Installed Fortnite \(prepared.metadata.version) with Direct Install."
                    return
                }
                let patchDirectory = prepared.url.deletingLastPathComponent()
                    .appendingPathComponent(".TweakPatches-\(UUID().uuidString)")
                var removePatchDirectory = false
                defer { if removePatchDirectory { try? FileManager.default.removeItem(at: patchDirectory) } }
                var patchedIPA = installIPA
                if !scripts.isEmpty {
                    setup.installationProgress = nil
                    setup.installationStatus = "Applying selected binary patches…"
                    try FileManager.default.createDirectory(at: patchDirectory, withIntermediateDirectories: false)
                    removePatchDirectory = true
                    patchedIPA = try await V3IPAExport.applyScripts(scripts, python: python, to: installIPA,
                                                                   expected: prepared.metadata, in: patchDirectory,
                                                                   allowStoreMetadata: input != nil)
                }
                guard let sidelight else { return }
                guard FortniteContainerWriteGuard.confirmCanModifyContainer() else { throw CancellationError() }
                setup.installationStatus = "Signing and installing with Sidelight…"
                setup.installationProgress = 0
                let installed = try await V3Sideloading.install(
                    ipa: patchedIPA, version: prepared.metadata.version, with: sidelight, dylibs: dylibs
                ) { status, progress in
                    setup.installationStatus = status
                    setup.installationProgress = progress
                }
                if input != nil {
                    setup.rememberSideloadSource(prepared.url)
                    keepIPA = true
                }
                setup.recordSideload(installed)
                refreshInstalledVersion()
                setup.installationStatus = "Installed and patched Fortnite \(installed.version)."
            } catch is CancellationError {
                setup.installationStatus = "Installation canceled."
            } catch {
                await reportInstallFailure(error)
            }
        }
    }

    private func showDownloadProgress(_ received: Int64, _ total: Int64?, _ reportedFraction: Double?,
                                      _ reportedSpeed: String?) {
        let downloaded = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
        let speed = reportedSpeed.map { " · \($0)" } ?? ""
        if let total, total > 0 {
            let fraction = reportedFraction ?? min(1, Double(received) / Double(total))
            setup.installationProgress = fraction
            let size = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            setup.installationStatus = "Downloading IPA · \(downloaded) of \(size) (\(fraction.formatted(.percent.precision(.fractionLength(1)))))\(speed)"
        } else {
            setup.installationProgress = nil
            setup.installationStatus = "Downloading IPA · \(downloaded) downloaded\(speed)"
        }
    }

    private func startExport() {
        guard let unfairPlay = setup.unfairPlay else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "ipa") ?? .zip]
        let version = source?.metadata.version ?? setup.publicVersion ?? "Fortnite"
        panel.nameFieldStringValue = "Fortnite-\(version).ipa"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let replaceExisting = FileManager.default.fileExists(atPath: destination.path)
        let input = source?.url
        let executable = setup.ipaTool
        let release = setup.publicVersion
        let selection = selectedTweaks
        message = nil
        setup.installationStatus = input == nil ? "Downloading from the App Store…" : "Preparing the imported IPA…"
        setup.installationTask = Task {
            defer { setup.installationTask = nil; setup.installationProgress = nil }
            var downloaded: URL?
            defer {
                if let downloaded { try? FileManager.default.removeItem(at: downloaded) }
            }
            do {
                let python = try await prepareTweakPython(for: selection)
                setup.installationStatus = input == nil ? "Downloading from the App Store…" : "Preparing the imported IPA…"
                let ipa: URL
                let prepared = try await V3Sideloading.prepare(source: input, executable: executable, expectedVersion: release, progress: showDownloadProgress)
                if input != nil { downloaded = prepared.cleanupURL }
                guard prepared.metadata.version == version else { throw V3Sideloading.Failure.versionChanged }
                ipa = prepared.url
                let artifacts = try await tweaks.artifacts(for: selection)
                let substrate = try await tweaks.substrate(for: selection)
                let dylibs = artifacts.filter { $0.pathExtension == "dylib" }
                let scripts = artifacts.filter { $0.lastPathComponent == "main.py" }
                setup.installationProgress = nil
                setup.installationStatus = "Decrypting and preparing the IPA for export…"
                _ = try await V3IPAExport.export(source: ipa, to: destination, unfairPlay: unfairPlay,
                                                 dylibs: dylibs, substrate: substrate, scripts: scripts, python: python,
                                                 replaceExisting: replaceExisting) {
                    if input == nil { try? FileManager.default.removeItem(at: ipa) }
                }
                setup.markEnrollmentVerified(for: unfairPlay)
                setup.installationStatus = "Saved \(destination.lastPathComponent). Open it with your external signing and installation tool."
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch is CancellationError {
                setup.installationStatus = "Export canceled."
            } catch {
                await reportInstallFailure(error)
            }
        }
    }

    private func importIPA() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "ipa") ?? .zip]
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        inspectIPA(url)
    }

    private func inspectIPA(_ url: URL) {
        archiveBusy = true
        Task {
            defer { archiveBusy = false }
            do {
                source = (url, try await V3IPAArchive.shared.inspect(url))
                message = nil
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func cacheIPA() {
        guard let url = source?.url ?? setup.lastSideloadSource else { return }
        archiveBusy = true
        Task {
            defer { archiveBusy = false }
            do {
                pinnedVersion = try await V3IPAArchive.shared.pin(url).version
                message = "IPA saved for reinstalling."
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func useCachedIPA() {
        archiveBusy = true
        Task {
            defer { archiveBusy = false }
            do {
                guard let cached = try await V3IPAArchive.shared.pinned() else {
                    pinnedVersion = nil
                    message = "The saved IPA is no longer available."
                    return
                }
                source = cached
                message = nil
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
