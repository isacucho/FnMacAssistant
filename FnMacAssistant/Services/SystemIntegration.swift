import AppIntents
import AppKit
import Combine
import UserNotifications

@MainActor
final class AppRouter: ObservableObject {
    static let shared = AppRouter()

    @Published var request: SidebarSection?

    private init() {}

    func show(_ section: SidebarSection) {
        request = section
        bringMainWindowForward()
    }

    func bringMainWindowForward() {
        NSApp.activate()
        if let window = NSApp.windows.first(where: { $0.isMiniaturized && $0.canBecomeMain }) {
            window.deminiaturize(nil)
        }
    }
}

@MainActor
final class SystemIntegration {
    static let shared = SystemIntegration()
    static let notificationsKey = "notificationsEnabled"

    private var cancellables = Set<AnyCancellable>()
    private var activity: NSObjectProtocol?
    private var lastJobKind: InstallerService.Job.Kind?
    private var downloadStates: [UUID: DownloadState] = [:]
    private var setupTaskActive = false
    private var dockView: DockProgressView?
    private var lastDockProgress: Double?? = .none

    private init() {}

    static var notificationsEnabled: Bool {
        UserDefaults.standard.object(forKey: notificationsKey) as? Bool ?? true
    }

    func start() {
        guard cancellables.isEmpty else { return }
        let installer = InstallerService.shared
        let downloads = DownloadManager.shared
        let setup = V3SetupModel.shared

        installer.$job
            .receive(on: DispatchQueue.main)
            .sink { [weak self] job in self?.installerJobChanged(job) }
            .store(in: &cancellables)
        downloads.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.downloadsChanged() }
            .store(in: &cancellables)
        setup.$installationTask
            .map { $0 != nil }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active in self?.setupTaskChanged(active) }
            .store(in: &cancellables)
        setup.$installationProgress
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshActivity() }
            .store(in: &cancellables)
        AppReleaseChecker.shared.$latestRelease
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshBadge() }
            .store(in: &cancellables)

        refreshActivity()
        refreshBadge()
    }

    func notify(title: String, body: String) {
        guard Self.notificationsEnabled else { return }
        NotificationHelper.shared.post(title: title, body: body)
    }

    private func requestNotificationAuthorizationIfNeeded() {
        guard Self.notificationsEnabled else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            DispatchQueue.main.async {
                NotificationHelper.shared.requestAuthorization()
            }
        }
    }

    private func installerJobChanged(_ job: InstallerService.Job?) {
        let installer = InstallerService.shared
        if let job {
            if lastJobKind == nil { requestNotificationAuthorizationIfNeeded() }
            lastJobKind = job.kind
        } else if let previous = lastJobKind {
            lastJobKind = nil
            if let error = installer.lastError, previous == .install || previous == .download {
                notify(title: previous == .install ? "Fortnite Couldn’t Be Installed" : "Download Failed", body: error)
            } else if previous == .install, installer.lastResult?.hasPrefix("Installed") == true {
                notify(title: "Fortnite Installed", body: "Fortnite.app is ready to play.")
            }
        }
        refreshActivity()
    }

    private func downloadsChanged() {
        var states: [UUID: DownloadState] = [:]
        for item in DownloadManager.shared.downloads {
            let previous = downloadStates[item.id]
            states[item.id] = item.state
            guard previous != item.state else { continue }
            switch item.state {
            case .downloading where previous == nil:
                requestNotificationAuthorizationIfNeeded()
            case .finished where previous != nil:
                notify(title: "Download Finished", body: "\(item.fileName) is ready to install.")
            case .failed where previous != nil:
                notify(title: "Download Failed", body: item.errorMessage ?? item.fileName)
            default:
                break
            }
        }
        downloadStates = states
        refreshActivity()
    }

    private func setupTaskChanged(_ active: Bool) {
        if active {
            requestNotificationAuthorizationIfNeeded()
        } else if setupTaskActive, let status = V3SetupModel.shared.installationStatus, !status.isEmpty {
            notify(title: "FnMacAssistant Task Finished", body: status)
        }
        setupTaskActive = active
        refreshActivity()
    }

    private var isWorking: Bool {
        InstallerService.shared.job != nil
            || DownloadManager.shared.isDownloading
            || V3SetupModel.shared.installationTask != nil
    }

    private var currentProgress: Double? {
        if let job = InstallerService.shared.job { return job.progress }
        if let item = DownloadManager.shared.downloads.first(where: { $0.state == .downloading }) {
            return item.totalBytesExpected > 0 ? item.progress : nil
        }
        return V3SetupModel.shared.installationProgress
    }

    private func refreshActivity() {
        let working = isWorking
        if working, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "Downloading or installing Fortnite"
            )
        } else if !working, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
        refreshDockProgress(working: working)
    }

    private func refreshDockProgress(working: Bool) {
        let tile = NSApp.dockTile
        guard working else {
            if dockView != nil {
                dockView = nil
                lastDockProgress = .none
                tile.contentView = nil
                tile.display()
            }
            return
        }
        let progress = currentProgress.map { (min(max($0, 0), 1) * 100).rounded() / 100 }
        if case .some(let last) = lastDockProgress, last == progress { return }
        lastDockProgress = .some(progress)
        let view = dockView ?? DockProgressView(frame: NSRect(origin: .zero, size: tile.size))
        dockView = view
        view.progress = progress
        if tile.contentView !== view { tile.contentView = view }
        tile.display()
    }

    private func refreshBadge() {
        let current = SparkleUpdaterService.shared.currentVersion
        let updateAvailable = AppReleaseChecker.shared.latestRelease.map {
            AppReleaseChecker.compareVersions($0.version, current) == .orderedDescending
        } ?? false
        NSApp.dockTile.badgeLabel = updateAvailable ? "1" : nil
    }

    var installedAppURL: URL? {
        InstallerService.shared.installKind.appURL
    }

    func playFortnite() {
        InstallerService.shared.launchFortnite()
    }

    func revealFortnite() {
        InstallerService.shared.refreshInstallState()
        InstallerService.shared.revealInstalledApp()
    }

    func installIPA(at url: URL) -> Bool {
        let installer = InstallerService.shared
        guard url.isFileURL, url.pathExtension.lowercased() == "ipa", !installer.isBusy else { return false }
        installer.install(file: url)
        return true
    }
}

final class DockProgressView: NSView {
    var progress: Double? {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage?.draw(in: bounds)
        let inset = bounds.width * 0.12
        let height = max(bounds.height * 0.1, 8)
        let track = NSRect(x: inset, y: bounds.height * 0.08, width: bounds.width - inset * 2, height: height)
        let radius = height / 2
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()
        let inner = track.insetBy(dx: 2, dy: 2)
        let fraction = progress ?? 1
        let fill = NSRect(x: inner.minX, y: inner.minY, width: max(inner.height, inner.width * fraction), height: inner.height)
        (progress == nil ? NSColor.white.withAlphaComponent(0.45) : NSColor.controlAccentColor).setFill()
        NSBezierPath(roundedRect: fill, xRadius: inner.height / 2, yRadius: inner.height / 2).fill()
    }
}

enum FortniteIntentError: Error, CustomLocalizedStringResourceConvertible {
    case notInstalled

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notInstalled:
            return "Fortnite is not installed. Install it with FnMacAssistant first."
        }
    }
}

struct PlayFortniteIntent: AppIntent {
    static var title: LocalizedStringResource = "Play Fortnite"
    static var description = IntentDescription("Launches the installed Fortnite app.")

    @MainActor
    func perform() async throws -> some IntentResult {
        let installer = InstallerService.shared
        installer.refreshInstallState()
        guard installer.installKind.appURL != nil else { throw FortniteIntentError.notInstalled }
        installer.launchFortnite()
        return .result()
    }
}

struct OpenVersionsIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Fortnite Versions"
    static var description = IntentDescription("Opens FnMacAssistant on the Versions tab.")
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRouter.shared.show(.downloads)
        return .result()
    }
}

struct FnMacAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayFortniteIntent(),
            phrases: [
                "Play Fortnite with \(.applicationName)",
                "Launch Fortnite with \(.applicationName)"
            ],
            shortTitle: "Play Fortnite",
            systemImageName: "gamecontroller.fill"
        )
        AppShortcut(
            intent: OpenVersionsIntent(),
            phrases: ["Open Fortnite versions in \(.applicationName)"],
            shortTitle: "Fortnite Versions",
            systemImageName: "shippingbox.fill"
        )
    }
}
