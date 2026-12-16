import AppKit
import Combine
import UniformTypeIdentifiers

enum FortniteState: Equatable {
    case busy(status: String, progress: Double?)
    case notInstalled
    case updateAvailable(installed: String, to: String)
    case ready(version: String)
}

@MainActor
final class V3InstallController: ObservableObject {
    static let shared = V3InstallController()

    let setup = V3SetupModel.shared
    let tweaks = V3TweakSelection()

    @Published var source: (url: URL, metadata: V3IPAArchive.Metadata)?
    @Published private(set) var installation: V3Sideloading.Installation?
    @Published private(set) var pinnedVersion: String?
    @Published var message: String?
    @Published private(set) var archiveBusy = false
    @Published private(set) var needsUnfairPlaySetup = false
    @Published var pendingTweakPrompt = false
    @Published private(set) var tweakAutoUpdateStatus: String?
    @Published private(set) var pendingSideloadTweakUpdate: String?

    private var cancellables = Set<AnyCancellable>()
    private var autoUpdatePeriodicTask: Task<Void, Never>?
    private var checkingTweakUpdates = false

    private init() {
        setup.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        installation = V3Sideloading.installed()
    }

    var state: FortniteState {
        if setup.installationTask != nil {
            return .busy(status: setup.installationStatus ?? "Working…", progress: setup.installationProgress)
        }
        guard let installation else { return .notInstalled }
        if let latest = setup.publicVersion,
           AppReleaseChecker.compareVersions(installation.version, latest) == .orderedAscending {
            return .updateAvailable(installed: installation.version, to: latest)
        }
        return .ready(version: installation.version)
    }

    var stateTitle: String {
        switch state {
        case .busy(let status, _): status
        case .notInstalled: "Not installed"
        case .updateAvailable(_, let latest): "Update to \(latest) available"
        case .ready(let version): "Version \(version) · Ready to play"
        }
    }

    var installActionTitle: String {
        setup.method == .exportIPA ? "Export IPA" : "Install"
    }

    var selectedTweaks: [V3Tweak] {
        guard setup.method != nil else { return [] }
        return tweaks.tweaks.filter { tweaks.selected.contains($0.id) }
    }

    private var tweakPythonPath: String {
        UserDefaults.standard.string(forKey: "v3TweakPythonPath") ?? ""
    }

    let releaseLoadingMessage = "Fetching current App Store version…"
    let ipaToolLoadingMessage = "Checking IPATool…"

    var canInstall: Bool { installUnavailableReason == nil }

    var installUnavailableReason: String? {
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
        guard source == nil else { return nil }
        if setup.ipaTool == nil {
            if !setup.ipaToolChecked || setup.busy { return ipaToolLoadingMessage }
            if setup.outdatedIPATool != nil { return "Update IPATool in Settings or import an IPA." }
            return "Install IPATool in Settings or import an IPA."
        }
        if setup.email.isEmpty { return "Sign in to IPATool in Settings or import an IPA." }
        if setup.publicVersion == nil {
            if setup.checkingRelease { return releaseLoadingMessage }
            return "Couldn’t read the App Store version. Check again or import an IPA."
        }
        return nil
    }

    func refreshInstalledVersion() {
        installation = V3Sideloading.installed()
        setup.reconcileInstalledMethod()
    }

    func refreshPinnedVersion() async {
        pinnedVersion = try? await V3IPAArchive.shared.pinned()?.metadata.version
    }

    var canUpdateInstalledTweaks: Bool {
        setup.method == .directInstall && installation != nil && setup.installedMethodLabel == "Direct Install"
    }

    var isSideloadInstallation: Bool {
        setup.method == .sideloading && installation != nil && setup.installedMethodLabel == "Sideloading"
    }

    func confirmSideloadTweakUpdate() {
        guard pendingSideloadTweakUpdate != nil, isSideloadInstallation, setup.installationTask == nil else { return }
        guard !FortniteContainerWriteGuard.isFortniteRunning() else {
            tweakAutoUpdateStatus = "Close Fortnite, then reinstall with Sidelight to apply the tweak updates."
            return
        }
        guard canInstall else {
            tweakAutoUpdateStatus = installUnavailableReason
            return
        }
        startInstall()
    }

    func runPrimaryAction() {
        if setup.method == .exportIPA {
            startExport()
        } else {
            startInstall()
        }
    }

    private func loadTweaksIfNeeded() async throws -> [V3Tweak] {
        if tweaks.tweaks.isEmpty { await tweaks.refresh() }
        try Task.checkCancellation()
        let selection = selectedTweaks
        if selection.contains(where: { $0.kind == .binaryPatch }) {
            throw V3InstallFailure.unsupportedBinaryPatch
        }
        return selection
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

    func applyPostInstallTweaks() {
        pendingTweakPrompt = false
        if canUpdateInstalledTweaks { updateInstalledTweaks() }
    }

    func updateInstalledTweaks() {
        guard canUpdateInstalledTweaks, setup.installationTask == nil, !tweaks.tweaks.isEmpty else { return }
        message = nil
        tweakAutoUpdateStatus = nil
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
                if let warning = tweaks.sourceWarning { tweakAutoUpdateStatus = warning }
                let selection = selectedTweaks
                guard !selection.contains(where: { $0.kind == .binaryPatch }) else {
                    setup.installationStatus = V3InstallFailure.unsupportedBinaryPatch.localizedDescription
                    return
                }
                guard let installed = V3DirectInstall.installedScripts() else {
                    setup.installationStatus = "Update Tweaks requires a launcher-free Direct Install."
                    return
                }
                let scriptsChanged = installed != scriptReceipt(for: selection)
                let python = scriptsChanged ? try await prepareTweakPython(for: selection) : nil
                try await applyTweakUpdate(selection, scriptsChanged: scriptsChanged, python: python)
                recordInstalledTweaks(selection)
            } catch is CancellationError {
                setup.installationStatus = "Tweak update canceled."
            } catch {
                await reportInstallFailure(error)
            }
        }
    }

    private func applyTweakUpdate(_ selection: [V3Tweak], scriptsChanged: Bool, python: URL?) async throws {
        setup.installationStatus = "Preparing selected tweaks…"
        let required = scriptsChanged ? selection : selection.filter { $0.kind == .dylib || $0.kind == .both }
        let artifacts = try await tweaks.artifacts(for: required)
        let patches = V3DirectInstall.BinaryPatches(
            scripts: artifacts.filter { $0.lastPathComponent == "main.py" },
            python: python, receipt: scriptReceipt(for: selection)
        )
        let substrate = try await tweaks.substrate(for: selection)
        try await V3DirectInstall.updateTweaks(
            dylibs: artifacts.filter { $0.pathExtension == "dylib" } + tweaks.selectedLocalDylibs,
            patches: patches, substrate: substrate
        ) { status, progress in
            self.setup.installationStatus = status
            self.setup.installationProgress = progress
        }
    }

    private enum AutoUpdateKey {
        static let installedVersions = "v3InstalledTweakVersions"
        static let lastCheck = "v3TweakAutoUpdateLastCheck"
    }

    private static let tweakCheckInterval: TimeInterval = 3 * 3600
    private static let tweakActivationInterval: TimeInterval = 15 * 60

    private static func versionLabel(_ tweak: V3Tweak) -> String? {
        tweak.version ?? tweak.revision
    }

    private var installedTweakVersions: [String: String]? {
        UserDefaults.standard.dictionary(forKey: AutoUpdateKey.installedVersions) as? [String: String]
    }

    private func recordInstalledTweaks(_ selection: [V3Tweak]) {
        let versions = Dictionary(uniqueKeysWithValues: selection.map { ($0.id, Self.versionLabel($0) ?? "") })
        UserDefaults.standard.set(versions, forKey: AutoUpdateKey.installedVersions)
    }

    func startTweakAutoUpdates() {
        guard autoUpdatePeriodicTask == nil else { return }
        Task { await checkTweakUpdates(force: true) }
        autoUpdatePeriodicTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.tweakCheckInterval))
                guard !Task.isCancelled else { return }
                await self?.checkTweakUpdates(force: true)
            }
        }
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in Task { await self?.checkTweakUpdates(force: false) } }
            .store(in: &cancellables)
    }

    func checkTweakUpdates(force: Bool) async {
        guard !checkingTweakUpdates, setup.installationTask == nil else { return }
        let defaults = UserDefaults.standard
        if !force, let last = defaults.object(forKey: AutoUpdateKey.lastCheck) as? Date,
           Date().timeIntervalSince(last) < Self.tweakActivationInterval {
            return
        }
        checkingTweakUpdates = true
        defer { checkingTweakUpdates = false }
        refreshInstalledVersion()
        let sideload = isSideloadInstallation
        let installedScripts = canUpdateInstalledTweaks ? V3DirectInstall.installedScripts() : nil
        guard sideload || installedScripts != nil else {
            pendingSideloadTweakUpdate = nil
            return
        }
        await tweaks.refresh()
        guard !tweaks.tweaks.isEmpty, setup.installationTask == nil else { return }
        defaults.set(Date(), forKey: AutoUpdateKey.lastCheck)
        if let warning = tweaks.sourceWarning { tweakAutoUpdateStatus = warning }
        let selection = selectedTweaks
        guard !selection.isEmpty, !selection.contains(where: { $0.kind == .binaryPatch }) else { return }
        guard let installed = installedTweakVersions else {
            recordInstalledTweaks(selection)
            return
        }
        guard Set(installed.keys) == Set(selection.map(\.id)) else { return }
        let updates: [(tweak: V3Tweak, from: String, to: String)] = selection.compactMap { tweak in
            guard let current = installed[tweak.id], !current.isEmpty, let latest = tweak.version,
                  AppReleaseChecker.compareVersions(current, latest) == .orderedAscending else { return nil }
            return (tweak, current, latest)
        }
        guard !updates.isEmpty else {
            pendingSideloadTweakUpdate = nil
            return
        }
        let summary = updates.map { "\($0.tweak.name) \($0.from) → \($0.to)" }.joined(separator: ", ")
        guard let installedScripts else {
            let isNew = pendingSideloadTweakUpdate != summary
            pendingSideloadTweakUpdate = summary
            tweakAutoUpdateStatus = "Tweak updates available: \(summary). A sideloaded Fortnite must be signed again with Sidelight to apply them."
            if isNew, !NSApp.isActive {
                SystemIntegration.shared.notify(title: "Tweak updates available",
                                                body: "\(summary). Reinstall with Sidelight from the Dashboard.")
            }
            return
        }
        guard !FortniteContainerWriteGuard.isFortniteRunning() else {
            defaults.removeObject(forKey: AutoUpdateKey.lastCheck)
            tweakAutoUpdateStatus = "Tweak updates are waiting for Fortnite to close: \(summary)."
            return
        }
        let scriptsChanged = installedScripts != scriptReceipt(for: selection)
        var python: URL?
        if scriptsChanged, selection.contains(where: { $0.kind.runsScript }) {
            guard case .ready(let url) = try? await V3TweakPython.availability(configuredPath: tweakPythonPath) else {
                tweakAutoUpdateStatus = "Tweak updates need Python. Use Update Tweaks in the Dashboard: \(summary)."
                return
            }
            python = url
        }
        guard setup.installationTask == nil, !FortniteContainerWriteGuard.isFortniteRunning() else { return }
        message = nil
        setup.installationStatus = "Updating tweaks automatically…"
        let task = Task {
            defer {
                setup.installationTask = nil
                setup.installationProgress = nil
            }
            do {
                try await applyTweakUpdate(selection, scriptsChanged: scriptsChanged, python: python)
                recordInstalledTweaks(selection)
                let status = "Tweaks updated automatically: \(summary)."
                tweakAutoUpdateStatus = status
                setup.installationStatus = status
                if !NSApp.isActive {
                    SystemIntegration.shared.notify(title: "Tweaks updated", body: summary)
                }
            } catch is CancellationError {
                defaults.removeObject(forKey: AutoUpdateKey.lastCheck)
                tweakAutoUpdateStatus = "Automatic tweak update canceled."
            } catch {
                defaults.removeObject(forKey: AutoUpdateKey.lastCheck)
                tweakAutoUpdateStatus = "Automatic tweak update failed: \(error.localizedDescription) The installed tweaks were kept."
            }
        }
        setup.installationTask = task
        await task.value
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

    func startInstall() {
        guard canInstall, setup.installationTask == nil else { return }
        needsUnfairPlaySetup = false
        pendingTweakPrompt = false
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
                let selection = try await loadTweaksIfNeeded()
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
                        self.setup.installationStatus = status
                        self.setup.installationProgress = progress
                    }
                    refreshInstalledVersion()
                    recordInstalledTweaks(selection)
                    tweakAutoUpdateStatus = nil
                    setup.installationStatus = "Installed Fortnite \(prepared.metadata.version) with Direct Install."
                    pendingTweakPrompt = true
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
                    self.setup.installationStatus = status
                    self.setup.installationProgress = progress
                }
                if input != nil {
                    setup.rememberSideloadSource(prepared.url)
                    keepIPA = true
                }
                setup.recordSideload(installed)
                refreshInstalledVersion()
                recordInstalledTweaks(selection)
                tweakAutoUpdateStatus = nil
                pendingSideloadTweakUpdate = nil
                setup.installationStatus = "Installed and patched Fortnite \(installed.version)."
                pendingTweakPrompt = true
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

    func startExport() {
        guard canInstall, setup.installationTask == nil, let unfairPlay = setup.unfairPlay else { return }
        needsUnfairPlaySetup = false
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "ipa") ?? .zip]
        let version = source?.metadata.version ?? setup.publicVersion ?? "Fortnite"
        panel.nameFieldStringValue = "Fortnite-\(version).ipa"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let replaceExisting = FileManager.default.fileExists(atPath: destination.path)
        let input = source?.url
        let executable = setup.ipaTool
        let release = setup.publicVersion
        message = nil
        setup.installationStatus = input == nil ? "Downloading from the App Store…" : "Preparing the imported IPA…"
        setup.installationTask = Task {
            defer { setup.installationTask = nil; setup.installationProgress = nil }
            var downloaded: URL?
            defer {
                if let downloaded { try? FileManager.default.removeItem(at: downloaded) }
            }
            do {
                let selection = try await loadTweaksIfNeeded()
                let python = try await prepareTweakPython(for: selection)
                setup.installationStatus = input == nil ? "Downloading from the App Store…" : "Preparing the imported IPA…"
                let prepared = try await V3Sideloading.prepare(source: input, executable: executable, expectedVersion: release,
                                                               progress: showDownloadProgress)
                if input != nil { downloaded = prepared.cleanupURL }
                guard prepared.metadata.version == version else { throw V3Sideloading.Failure.versionChanged }
                let ipa = prepared.url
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

    func importIPA() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "ipa") ?? .zip]
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        inspectIPA(url)
    }

    func inspectIPA(_ url: URL) {
        guard !archiveBusy, setup.installationTask == nil else { return }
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

    func cacheIPA() {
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

    func useCachedIPA() {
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

enum V3InstallFailure: LocalizedError {
    case unsupportedBinaryPatch

    var errorDescription: String? {
        switch self {
        case .unsupportedBinaryPatch: "Choose ZIP bundles with a main.py entry point for binary patches."
        }
    }
}
