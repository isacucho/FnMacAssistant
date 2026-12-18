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
    @Published private(set) var availableTweakUpdates: String?

    private var cancellables = Set<AnyCancellable>()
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
        installUnavailableReason(downloadFromStore: source == nil)
    }

    private func installUnavailableReason(downloadFromStore: Bool) -> String? {
        guard let method = setup.method else { return "Choose an installation method in Setup." }
        if selectedTweaks.contains(where: { $0.kind == .binaryPatch }) {
            return "Choose ZIP bundles with a main.py entry point for binary patches."
        }
        switch method {
        case .directInstall, .exportIPA:
            if downloadFromStore && setup.unfairPlay == nil { return "Set up UnfairPlay to decrypt App Store downloads." }
        case .sideloading:
            if downloadFromStore && setup.unfairPlay == nil { return "Set up UnfairPlay to decrypt App Store downloads." }
            guard setup.sidelight != nil else { return "Install or choose Sidelight in Setup." }
        }
        guard downloadFromStore else { return nil }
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

    private var updateHandoffPending = false

    func handleUpdateHandoff() async {
        AppRouter.shared.show(.home)
        guard !updateHandoffPending, setup.installationTask == nil else { return }
        updateHandoffPending = true
        defer { updateHandoffPending = false }

        await setup.ensureIPAToolChecked()
        await setup.checkRelease()
        refreshInstalledVersion()
        guard setup.installationTask == nil, !Task.isCancelled else { return }
        guard let method = setup.method else {
            message = "Choose an installation method in Setup."
            return
        }
        guard !archiveBusy else {
            message = "Wait for the IPA archive operation to finish, then try again."
            return
        }
        if method == .exportIPA {
            confirmLatestExport()
            return
        }
        guard source == nil else {
            message = "Remove the imported IPA to update Fortnite from the App Store."
            return
        }
        guard installation != nil else {
            message = "Couldn't find an installed copy of Fortnite."
            return
        }
        if let reason = setup.releaseStatus ?? installUnavailableReason {
            message = reason
            return
        }
        guard case .updateAvailable(let installed, let latest) = state else {
            message = "The App Store lists no newer version of Fortnite."
            return
        }

        message = nil
        let running = FortniteContainerWriteGuard.isMainFortniteAppRunning()
        let alert = NSAlert()
        alert.messageText = "Update Fortnite to \(latest)?"
        alert.informativeText = "FnMacAssistant will update Fortnite \(installed) using \(method.title) and your selected tweaks."
            + (running ? " Fortnite will close first. Finish your match before continuing." : "")
        alert.addButton(withTitle: running ? "Close Fortnite and Update" : "Update")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        if running {
            guard await FortniteContainerWriteGuard.requestFortniteQuit() else {
                message = "Close Fortnite manually, then start the update from the Dashboard."
                return
            }
        }
        refreshInstalledVersion()
        guard setup.installationTask == nil, !Task.isCancelled else { return }
        guard setup.method == method, !archiveBusy, source == nil, canInstall,
              state == .updateAvailable(installed: installed, to: latest),
              !FortniteContainerWriteGuard.isMainFortniteAppRunning() else {
            message = "Update conditions changed. Review the Dashboard and try again."
            return
        }
        runPrimaryAction()
    }

    private func confirmLatestExport() {
        if let reason = setup.releaseStatus ?? installUnavailableReason(downloadFromStore: true) {
            message = reason
            return
        }
        guard let latest = setup.publicVersion else { return }
        message = nil
        let alert = NSAlert()
        alert.messageText = "Export Fortnite \(latest)?"
        alert.informativeText = "Would you like FnMacAssistant to download the latest IPA from the App Store, patch it with your selected tweaks, and export it?"
        alert.addButton(withTitle: "Download, Patch, and Export")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        startExport(storeVersion: latest)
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

    func updateInstalledTweaks() {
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
            adapters: V3InstallMethod.directInstall.compatibilitySelection, patches: patches, substrate: substrate
        ) { status, progress in
            self.setup.installationStatus = status
            self.setup.installationProgress = progress
        }
    }

    private static let installedTweakVersionsKey = "v3InstalledTweakVersions"

    private static func versionLabel(_ tweak: V3Tweak) -> String? {
        tweak.version ?? tweak.revision
    }

    private func recordInstalledTweaks(_ selection: [V3Tweak]) {
        let versions = Dictionary(uniqueKeysWithValues: selection.map { ($0.id, Self.versionLabel($0) ?? "") })
        UserDefaults.standard.set(versions, forKey: Self.installedTweakVersionsKey)
        availableTweakUpdates = nil
    }

    func refreshTweakUpdateAvailability() async {
        guard !checkingTweakUpdates, setup.installationTask == nil else { return }
        refreshInstalledVersion()
        guard isSideloadInstallation || (canUpdateInstalledTweaks && V3DirectInstall.installedScripts() != nil) else {
            availableTweakUpdates = nil
            return
        }
        checkingTweakUpdates = true
        defer { checkingTweakUpdates = false }

        await tweaks.refresh(prefetchArtifacts: false)
        guard !Task.isCancelled, setup.installationTask == nil else { return }
        let selection = selectedTweaks
        guard !selection.isEmpty else {
            availableTweakUpdates = nil
            return
        }

        let defaults = UserDefaults.standard
        guard let installed = defaults.dictionary(forKey: Self.installedTweakVersionsKey) as? [String: String] else {
            // Older installations did not record catalogue versions.
            if !tweaks.isUsingCachedCatalogue { recordInstalledTweaks(selection) }
            return
        }
        let updates = selection.compactMap { tweak -> String? in
            guard let current = installed[tweak.id], !current.isEmpty,
                  let latest = tweak.version,
                  AppReleaseChecker.compareVersions(current, latest) == .orderedAscending else { return nil }
            return "\(tweak.name) \(current) → \(latest)"
        }
        availableTweakUpdates = updates.isEmpty ? nil : updates.joined(separator: ", ")
    }

    func applyAvailableTweakUpdates() {
        guard availableTweakUpdates != nil, setup.installationTask == nil else { return }
        if isSideloadInstallation {
            guard !FortniteContainerWriteGuard.isFortniteRunning() else {
                message = "Close Fortnite, then reinstall with Sidelight to update the tweaks."
                return
            }
            guard canInstall else {
                message = installUnavailableReason
                return
            }
            startInstall()
        } else if selectedTweaks.contains(where: { $0.kind == .binaryPatch }) {
            guard canInstall else {
                message = installUnavailableReason
                return
            }
            startInstall()
        } else {
            updateInstalledTweaks()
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

    func startInstall() {
        guard canInstall, setup.installationTask == nil else { return }
        needsUnfairPlaySetup = false
        if setup.method == .exportIPA {
            startExport()
            return
        }
        guard let method = setup.method else { return }
        let directInstall = method == .directInstall
        let adapters = method.compatibilitySelection
        let localDylibs = directInstall ? tweaks.selectedLocalDylibs : []
        let sidelight = directInstall ? nil : setup.sidelight
        let input = source?.url
        let executable = setup.ipaTool
        let release = setup.publicVersion
        let expectedVersion = source?.metadata.version ?? release
        message = nil
        setup.installationStatus = directInstall ? "Preparing Direct Install…" : "Checking Sidelight sign-in…"
        setup.installationTask = Task {
            var skippedTweakNotice: String?
            defer {
                setup.installationTask = nil
                setup.installationProgress = nil
                if let skippedTweakNotice {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "Fortnite installed with tweaks skipped"
                    alert.informativeText = skippedTweakNotice
                    alert.addButton(withTitle: "OK")
                    alert.runModal()
                }
            }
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
                setup.installationStatus = input == nil ? "Starting Download…" : "Preparing the imported IPA…"
                var selectedArtifacts: [(tweak: V3Tweak, urls: [URL])] = []
                for tweak in selection {
                    selectedArtifacts.append((tweak, try await tweaks.artifacts(for: [tweak])))
                }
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
                let replacement = directInstall ? try V3DirectInstall.confirmReplacement() : nil
                var skippedTweaks: [String] = []
                while true {
                    try Task.checkCancellation()
                    let selection = selectedArtifacts.map { $0.tweak }
                    let artifacts = selectedArtifacts.flatMap { $0.urls }
                    let dylibs = artifacts.filter { $0.pathExtension == "dylib" }
                    let scripts = artifacts.filter { $0.lastPathComponent == "main.py" }
                    do {
                        if directInstall {
                            setup.installationStatus = "Preparing Direct Install…"
                            setup.installationProgress = nil
                            let patches = V3DirectInstall.BinaryPatches(scripts: scripts, python: python,
                                                                        receipt: scriptReceipt(for: selection))
                            let substrate = try await tweaks.substrate(for: selection)
                            try await V3DirectInstall.install(ipa: installIPA, dylibs: dylibs + localDylibs,
                                                              adapters: adapters, patches: patches, substrate: substrate,
                                                              replacement: replacement) { status, progress in
                                self.setup.installationStatus = status
                                self.setup.installationProgress = progress
                            }
                            refreshInstalledVersion()
                            recordInstalledTweaks(selection)
                            setup.installationStatus = "Installed Fortnite \(prepared.metadata.version) with Direct Install."
                            break
                        }
                        let patchDirectory = prepared.url.deletingLastPathComponent()
                            .appendingPathComponent(".TweakPatches-\(UUID().uuidString)")
                        setup.installationProgress = nil
                        setup.installationStatus = "Applying IPA tweaks…"
                        try FileManager.default.createDirectory(at: patchDirectory, withIntermediateDirectories: false,
                                                                attributes: [.posixPermissions: 0o700])
                        defer { try? FileManager.default.removeItem(at: patchDirectory) }
                        let patchedIPA = try await V3IPAExport.applyScripts(scripts, python: python, to: installIPA,
                                                                           expected: prepared.metadata, in: patchDirectory,
                                                                           allowStoreMetadata: input != nil)
                        let sideloadIPA: URL
                        if patchedIPA == installIPA {
                            sideloadIPA = patchDirectory.appendingPathComponent("Prepared.ipa")
                            try FileManager.default.copyItem(at: installIPA, to: sideloadIPA)
                        } else {
                            sideloadIPA = patchedIPA
                        }
                        try await V3IPAExport.applyMacPlistTweaks(to: sideloadIPA, expected: prepared.metadata,
                                                                 in: patchDirectory, allowStoreMetadata: input != nil)
                        guard let sidelight else { return }
                        let compatibility = try adapters.optionalNames.map(V3DirectInstall.bundledAdapter(named:))
                        guard FortniteContainerWriteGuard.confirmCanModifyContainer() else { throw CancellationError() }
                        setup.installationStatus = "Signing and installing with Sidelight…"
                        setup.installationProgress = 0
                        let installed = try await V3Sideloading.install(
                            ipa: sideloadIPA, version: prepared.metadata.version, with: sidelight, dylibs: dylibs + compatibility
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
                        setup.installationStatus = "Installed Fortnite \(installed.version) with Sidelight."
                        break
                    } catch let failure as V3TweakScriptFailure {
                        try Task.checkCancellation()
                        guard let index = selectedArtifacts.firstIndex(where: { $0.urls.contains(failure.script) }) else {
                            throw failure
                        }
                        let skipped = selectedArtifacts.remove(at: index).tweak
                        skippedTweaks.append(skipped.name)
                        ToolConsole.log("Python tweak", "\(skipped.name): \(failure.localizedDescription)", failed: true)
                        setup.installationStatus = "Retrying installation without \(skipped.name)…"
                    }
                }
                if !skippedTweaks.isEmpty {
                    let names = skippedTweaks.joined(separator: ", ")
                    let notice = "Couldn’t install: \(names). Try a different tweak for now. "
                        + "Wait for an update before retrying any skipped tweaks."
                    skippedTweakNotice = notice
                    message = notice
                }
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

    private func startExport(storeVersion: String? = nil) {
        let exportSource = storeVersion == nil ? source : nil
        guard setup.method == .exportIPA, !archiveBusy, setup.installationTask == nil,
              installUnavailableReason(downloadFromStore: exportSource == nil) == nil else { return }
        let input = exportSource?.url
        let unfairPlay = input == nil ? setup.unfairPlay : nil
        needsUnfairPlaySetup = false
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "ipa") ?? .zip]
        let version = exportSource?.metadata.version ?? storeVersion ?? setup.publicVersion ?? "Fortnite"
        panel.nameFieldStringValue = "Fortnite-\(version).ipa"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        guard setup.method == .exportIPA, !archiveBusy, setup.installationTask == nil,
              storeVersion == nil || setup.publicVersion == storeVersion else {
            message = "Export settings or the latest version changed. Try again."
            return
        }
        let adapters = V3InstallMethod.exportIPA.compatibilitySelection
        let replaceExisting = FileManager.default.fileExists(atPath: destination.path)
        let executable = setup.ipaTool
        let release = setup.publicVersion
        message = nil
        setup.installationStatus = input == nil ? "Starting Download…" : "Preparing the imported IPA…"
        setup.installationTask = Task {
            defer { setup.installationTask = nil; setup.installationProgress = nil }
            var downloaded: URL?
            defer {
                if let downloaded { try? FileManager.default.removeItem(at: downloaded) }
            }
            do {
                let selection = try await loadTweaksIfNeeded()
                let python = try await prepareTweakPython(for: selection)
                setup.installationStatus = input == nil ? "Starting Download…" : "Preparing the imported IPA…"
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
                setup.installationStatus = input == nil
                    ? "Decrypting and preparing the IPA for export…"
                    : "Preparing the imported IPA for export…"
                let compatibility = try adapters.optionalNames.map(V3DirectInstall.bundledAdapter(named:))
                _ = try await V3IPAExport.export(source: ipa, to: destination, unfairPlay: unfairPlay,
                                                 dylibs: dylibs + compatibility, substrate: substrate, scripts: scripts, python: python,
                                                 replaceExisting: replaceExisting) {
                    if input == nil { try? FileManager.default.removeItem(at: ipa) }
                }
                if let unfairPlay { setup.markEnrollmentVerified(for: unfairPlay) }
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
