import Foundation
import AppKit
import Combine
import UniformTypeIdentifiers

@MainActor
final class InstallerService: ObservableObject {
    static let shared = InstallerService()

    struct Job: Equatable {
        enum Kind: Equatable {
            case download
            case install
            case profile
            case repair
            case runtime
        }

        var kind: Kind
        var title: String
        var message: String
        var progress: Double?
        var bytesText: String?
    }

    struct PendingReplacement {
        let file: URL
        let identity: InstallIdentity
        let target: URL
        let cleanup: TemporaryIPA?
    }

    @Published private(set) var catalog: [IPAEntry] = []
    @Published private(set) var isLoadingCatalog = false
    @Published private(set) var catalogError: String?
    @Published private(set) var installKind: FortniteInstallKind = .none
    @Published private(set) var installedVersion: String?
    @Published private(set) var installedRuntimeVersion: String?
    @Published private(set) var job: Job?
    @Published private(set) var lastResult: String?
    @Published var lastError: String?
    @Published private(set) var optionalDylibs: [OptionalDylib] = []
    @Published private(set) var profileStatus = ""
    @Published private(set) var runtimeStatus = ""
    @Published private(set) var repairStatus = ""
    @Published private(set) var backupURL: URL?
    @Published private(set) var testedVersions: [String] = []
    @Published var pendingReplacement: PendingReplacement?
    @Published var pendingRuntimeCheck: InstalledRuntimeCheck?
    @Published var selectedProfile: FnMacCompatibilityProfile = .recommended
    @Published var allowUntested: Bool = false {
        didSet {
            guard allowUntested != oldValue else { return }
            FnMacOptions.set(allowUntested, key: FnMacOptions.untestedIPAKey, in: FnMacOptions.defaults, legacy: FnMacOptions.legacyDefaults)
        }
    }

    private var transfer: IPATransfer?
    private var catalogTask: Task<Void, Never>?

    var isBusy: Bool { job != nil || pendingReplacement != nil }

    var destinationFolder: URL {
        (try? Installer.destination()) ?? URL(fileURLWithPath: "/Applications", isDirectory: true)
    }

    var targetApp: URL {
        destinationFolder.appendingPathComponent("Fortnite.app", isDirectory: true)
    }

    var templateURL: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("Fortnite.app", isDirectory: true)
    }

    var isTemplateAvailable: Bool {
        guard let templateURL else { return false }
        return FileManager.default.fileExists(atPath: templateURL.appendingPathComponent("Contents/MacOS/Fortnite").path)
    }

    var canInstall: Bool {
        !isBusy && isTemplateAvailable && !installKind.isSideloadAtTarget(targetApp)
    }

    private init() {
        let store = FnMacOptions.defaults
        selectedProfile = FnMacCompatibilityProfile.selected(in: store)
        allowUntested = FnMacOptions.allowUntestedIPAs
        testedVersions = sortedTestedVersions()
        refreshInstallState()
    }

    func refreshInstallState() {
        installKind = FortniteInstallKind.detect()
        installedVersion = installKind.gameVersion
        if case .installer(let app) = installKind,
           let info = try? ReleaseUpdater.plist(app.appendingPathComponent("Contents/Info.plist")) {
            installedRuntimeVersion = info["CFBundleShortVersionString"] as? String
        } else {
            installedRuntimeVersion = nil
        }
        refreshProfileStatus()
    }

    func refreshTestedBuilds() {
        DispatchQueue.global(qos: .utility).async {
            _ = SupportedBuilds.refresh()
            DispatchQueue.main.async {
                self.testedVersions = self.sortedTestedVersions()
            }
        }
    }

    func isTested(_ entry: IPAEntry) -> Bool {
        guard let version = entry.gameVersion else { return false }
        return testedVersions.contains(version)
    }

    private func sortedTestedVersions() -> [String] {
        SupportedBuilds.supportedVersions.sorted { $0.compare($1, options: .numeric) == .orderedAscending }
    }

    func loadCatalog(force: Bool = false) {
        guard !isLoadingCatalog, force || catalog.isEmpty else { return }
        isLoadingCatalog = true
        catalogError = nil
        refreshTestedBuilds()
        catalogTask = Task { [weak self] in
            let result = await Self.fetchCatalog()
            guard let self else { return }
            self.isLoadingCatalog = false
            switch result {
            case .success(let entries):
                self.catalog = entries
            case .failure(let error):
                self.catalogError = error.localizedDescription
            }
        }
    }

    nonisolated private static func fetchCatalog() async -> Result<[IPAEntry], Error> {
        do {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 30
            configuration.urlCache = nil
            let session = URLSession(configuration: configuration)
            var request = URLRequest(url: IPAEntry.catalogURL)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let final = http.url, IPAEntry.secure(final) else {
                throw DownloadError("The IPA list could not be downloaded.")
            }
            return .success(try IPAEntry.decode(data))
        } catch {
            return .failure(error)
        }
    }

    func downloadAndInstall(_ entry: IPAEntry) {
        guard !isBusy else { return }
        guard prepareForInstall() else { return }
        lastError = nil
        lastResult = nil
        job = Job(kind: .download, title: entry.displayName, message: "Starting download…", progress: 0, bytesText: nil)
        let transfer = IPATransfer(maximum: 5 * 1024 * 1024 * 1024, progress: { received, total in
            DispatchQueue.main.async {
                guard var job = self.job, job.kind == .download else { return }
                job.message = "Downloading IPA…"
                job.progress = total > 0 ? Double(received) / Double(total) : nil
                job.bytesText = Self.bytesText(received, total)
                self.job = job
            }
        }) { result in
            DispatchQueue.main.async {
                self.transfer = nil
                switch result {
                case .success(let temporary):
                    self.beginInstall(temporary.file, displayName: entry.displayName, cleanup: temporary)
                case .failure(let error):
                    self.job = nil
                    self.lastError = error.localizedDescription
                }
            }
        }
        self.transfer = transfer
        transfer.start(entry.downloadURL)
    }

    func cancelDownload() {
        guard let transfer, job?.kind == .download else { return }
        transfer.cancel()
        self.transfer = nil
        job = nil
        lastResult = "Download cancelled."
    }

    func chooseAndInstallIPA() {
        guard !isBusy else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose a Fortnite IPA"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let ipa = UTType(filenameExtension: "ipa") {
            panel.allowedContentTypes = [ipa]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        install(file: url)
    }

    func install(file: URL) {
        guard !isBusy else { return }
        guard prepareForInstall() else { return }
        lastError = nil
        lastResult = nil
        let name = file.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        beginInstall(file, displayName: name, cleanup: nil)
    }

    private func prepareForInstall() -> Bool {
        refreshInstallState()
        guard isTemplateAvailable else {
            lastError = "The bundled Fortnite.app template is missing from FnMacAssistant. Rebuild FnMacAssistant with FnMacInstaller next to it (see README, Building from source)."
            return false
        }
        if installKind.isSideloadAtTarget(targetApp) {
            lastError = "A sideloaded Fortnite.app already exists in Applications. It is managed by the Patch section and will not be replaced. Remove it first to install with FnMacAssistant."
            return false
        }
        return true
    }

    private func beginInstall(_ file: URL, displayName: String, cleanup: TemporaryIPA?) {
        let target = targetApp
        do {
            if let identity = try InstallTransaction.existing(at: target) {
                try InstallTransaction.ensureClosed(target)
                job = nil
                pendingReplacement = PendingReplacement(file: file, identity: identity, target: target, cleanup: cleanup)
                return
            }
        } catch {
            cleanup?.cleanup()
            job = nil
            lastError = error.localizedDescription
            return
        }
        performInstall(file, displayName: displayName, replacement: nil, cleanup: cleanup)
    }

    func confirmReplacement() {
        guard let pending = pendingReplacement else { return }
        pendingReplacement = nil
        let name = pending.file.deletingPathExtension().lastPathComponent
        performInstall(pending.file, displayName: name, replacement: pending.identity, cleanup: pending.cleanup)
    }

    func cancelReplacement() {
        pendingReplacement?.cleanup?.cleanup()
        pendingReplacement = nil
        lastResult = "Installation cancelled. The existing Fortnite.app was not changed."
    }

    private func performInstall(_ file: URL, displayName: String, replacement: InstallIdentity?, cleanup: TemporaryIPA?) {
        job = Job(kind: .install, title: displayName, message: "Preparing \(file.lastPathComponent)…", progress: nil, bytesText: nil)
        let destination = destinationFolder
        let allowUntested = FnMacOptions.allowUntestedIPAs
        let dylibs = optionalDylibs
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try Installer.extract(file, to: destination, patch: true, replacement: replacement, allowUntested: allowUntested, optionalDylibs: dylibs) { message in
                    DispatchQueue.main.async {
                        self.job?.message = message
                    }
                }
            }
            DispatchQueue.main.async {
                cleanup?.cleanup()
                self.job = nil
                switch result {
                case .success(let installation):
                    self.lastResult = "Installed at \(installation.app.path)" + (installation.experimental ? ". Experimental build: compatibility has not been validated." : ".")
                    if UserDefaults.standard.object(forKey: "notificationsEnabled") as? Bool ?? true { NotificationHelper.shared.post(title: "Fortnite installed", body: "Fortnite.app is ready to play.") }
                case .failure(let error):
                    self.lastError = error.localizedDescription
                }
                self.refreshInstallState()
            }
        }
    }

    func addOptionalDylibs() {
        let panel = NSOpenPanel()
        panel.title = "Choose optional dylibs"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if let dylib = UTType(filenameExtension: "dylib") {
            panel.allowedContentTypes = [dylib]
        }
        guard panel.runModal() == .OK else { return }
        var entries = optionalDylibs
        do {
            for url in panel.urls {
                entries.append(try OptionalDylibs.read(url))
            }
            try OptionalDylibs.validateSelection(entries)
            optionalDylibs = entries
        } catch {
            lastError = error.localizedDescription
        }
    }

    func removeOptionalDylib(_ dylib: OptionalDylib) {
        optionalDylibs.removeAll { $0.id == dylib.id }
    }

    func refreshProfileStatus() {
        let profile = FnMacCompatibilityProfile.selected(in: FnMacOptions.defaults)
        guard case .installer(let app) = installKind else {
            profileStatus = "Current: \(profile.title). This choice will be used for new installations."
            return
        }
        if let templateURL, isTemplateAvailable, !CompatibilityRuntime.needsUpdate(app, from: templateURL) {
            profileStatus = "Current: \(profile.title). Ready for the next launch."
        } else if isTemplateAvailable {
            profileStatus = "Updated compatibility components are available. Quit Fortnite, then click Apply Profile. Your game and downloads are preserved."
        } else {
            profileStatus = "Current: \(profile.title)."
        }
    }

    func applyProfile() {
        guard !isBusy else { return }
        let profile = selectedProfile
        let target = targetApp
        guard let templateURL, isTemplateAvailable else {
            FnMacCompatibilityProfile.select(profile, in: FnMacOptions.defaults)
            refreshProfileStatus()
            return
        }
        do {
            let installed = try InstallTransaction.existing(at: target) != nil
            if !installed || !CompatibilityRuntime.needsUpdate(target, from: templateURL) {
                FnMacCompatibilityProfile.select(profile, in: FnMacOptions.defaults)
                refreshProfileStatus()
                return
            }
            try InstallTransaction.ensureClosed(target)
        } catch {
            lastError = error.localizedDescription
            return
        }
        job = Job(kind: .profile, title: "Compatibility profile", message: "Updating compatibility components only…", progress: nil, bytesText: nil)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try CompatibilityRuntime.enable(in: target, from: templateURL, supportedGameVersions: SupportedBuilds.supportedVersions) }
            DispatchQueue.main.async {
                self.job = nil
                switch result {
                case .success:
                    FnMacCompatibilityProfile.select(profile, in: FnMacOptions.defaults)
                case .failure(let error):
                    self.lastError = "Profile was not applied. " + error.localizedDescription
                }
                self.refreshInstallState()
            }
        }
    }

    func repairInstalled() {
        guard !isBusy, case .installer(let target) = installKind, let templateURL, isTemplateAvailable else { return }
        let allowUntested = FnMacOptions.allowUntestedIPAs
        job = Job(kind: .repair, title: "Repair Fortnite", message: "Checking the installed application…", progress: nil, bytesText: nil)
        repairStatus = "Checking the installed application…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try InstalledGameRepair.repair(target, trustedKey: ReleaseUpdater.key(templateURL), supportedVersions: SupportedBuilds.supportedVersions, allowUntested: allowUntested, progress: { message in
                    DispatchQueue.main.async {
                        self.job?.message = message
                        self.repairStatus = message
                    }
                })
            }
            DispatchQueue.main.async {
                self.job = nil
                switch result {
                case .success(let receipt):
                    self.backupURL = receipt.backup
                    self.repairStatus = "Base library \(receipt.version) repaired. Previous application kept as backup."
                case .failure(let error):
                    self.repairStatus = "Repair did not complete. " + error.localizedDescription
                    self.lastError = error.localizedDescription
                }
                self.refreshInstallState()
            }
        }
    }

    func checkRuntimeUpdate() {
        guard !isBusy, case .installer(let target) = installKind else {
            runtimeStatus = "Install Fortnite with FnMacAssistant to check its runtime."
            return
        }
        let keys: [Data]
        do {
            keys = try ReleaseUpdater.keys(Bundle.main.bundleURL)
        } catch {
            runtimeStatus = "Runtime check did not complete. " + error.localizedDescription
            return
        }
        job = Job(kind: .runtime, title: "Runtime update", message: "Checking the installed Fortnite runtime…", progress: nil, bytesText: nil)
        runtimeStatus = "Checking the installed Fortnite runtime…"
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try InstalledRuntimeUpdate.check(target, trustedKeys: keys) }
            DispatchQueue.main.async {
                self.job = nil
                switch result {
                case .success(let check):
                    if let update = check.update {
                        self.runtimeStatus = "Runtime \(update.manifest.version) is available for \(check.app.lastPathComponent)."
                        self.pendingRuntimeCheck = check
                    } else {
                        self.runtimeStatus = "Fortnite runtime \(check.version) (\(check.build)) is up to date."
                    }
                case .failure(let error):
                    self.runtimeStatus = "Runtime check did not complete. " + error.localizedDescription
                }
            }
        }
    }

    func applyRuntimeUpdate() {
        guard let check = pendingRuntimeCheck else { return }
        pendingRuntimeCheck = nil
        guard !isBusy else { return }
        do {
            try InstallTransaction.ensureClosed(check.app)
        } catch {
            runtimeStatus = error.localizedDescription
            lastError = error.localizedDescription
            return
        }
        job = Job(kind: .runtime, title: "Runtime update", message: "Downloading and applying the verified runtime update…", progress: nil, bytesText: nil)
        runtimeStatus = "Downloading and applying the verified runtime update…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try InstalledRuntimeUpdate.apply(check) }
            DispatchQueue.main.async {
                self.job = nil
                switch result {
                case .success(let backup):
                    self.backupURL = backup
                    self.runtimeStatus = "Runtime \(check.update?.manifest.version ?? "") installed. The previous app is kept as a backup."
                case .failure(let error):
                    self.runtimeStatus = "Runtime update did not complete. " + error.localizedDescription
                }
                self.refreshInstallState()
            }
        }
    }

    func revealBackup() {
        guard let backupURL, FileManager.default.fileExists(atPath: backupURL.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([backupURL])
    }

    func revealInstalledApp() {
        guard let url = installKind.appURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func launchFortnite() {
        refreshInstallState()
        guard let url = installKind.appURL else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = [url.path]
            do {
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus != 0 {
                    DispatchQueue.main.async {
                        self.lastError = "Fortnite could not be launched (open exited with status \(process.terminationStatus))."
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    func clearMessages() {
        lastError = nil
        lastResult = nil
    }

    nonisolated static func bytesText(_ received: Int64, _ total: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        let done = formatter.string(fromByteCount: received)
        guard total > 0 else { return done }
        return "\(done) / \(formatter.string(fromByteCount: total))"
    }
}

nonisolated extension FortniteInstallKind {
    func isSideloadAtTarget(_ target: URL) -> Bool {
        if case .sideload(let url) = self {
            return url.standardizedFileURL.path == target.standardizedFileURL.path
        }
        return false
    }
}
