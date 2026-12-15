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
    @Published var pendingRuntimeCheck: InstalledRuntimeCheck?
    @Published var selectedProfile: FnMacCompatibilityProfile = .recommended
    @Published var allowUntested: Bool = false {
        didSet {
            guard allowUntested != oldValue else { return }
            FnMacOptions.set(allowUntested, key: FnMacOptions.untestedIPAKey, in: FnMacOptions.defaults, legacy: FnMacOptions.legacyDefaults)
        }
    }

    var isBusy: Bool { job != nil }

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

    private init() {
        let store = FnMacOptions.defaults
        selectedProfile = FnMacCompatibilityProfile.selected(in: store)
        allowUntested = FnMacOptions.allowUntestedIPAs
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
}
