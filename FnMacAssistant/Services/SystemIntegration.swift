import AppIntents
import AppKit
import Combine
import UserNotifications

nonisolated enum UpdateHandoffRequest {
    static let scheme = "fnmacassistant"
    static let appID = "6483539426"

    static func accepts(_ url: URL) -> Bool {
        guard url.absoluteString.count <= 64,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == scheme,
              components.host?.lowercased() == "update",
              components.user == nil, components.password == nil, components.port == nil,
              components.path.isEmpty, components.fragment == nil,
              let items = components.queryItems, items.count == 1,
              items[0].name == "appid", items[0].value == appID
        else { return false }
        return true
    }
}

@MainActor
final class AppRouter: ObservableObject {
    static let shared = AppRouter()

    @Published var request: SidebarSection?
    @Published var pendingIPA: URL?
    @Published var importIPARequested = false

    private init() {}

    func openIPA(_ url: URL) {
        pendingIPA = url
        show(.home)
    }

    func chooseIPA() {
        importIPARequested = true
        show(.home)
    }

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
    private var setupTaskActive = false
    private var dockView: DockProgressView?
    private var lastDockProgress: Double?? = .none

    private init() {}

    static var notificationsEnabled: Bool {
        UserDefaults.standard.object(forKey: notificationsKey) as? Bool ?? true
    }

    func start() {
        guard cancellables.isEmpty else { return }
        let setup = V3SetupModel.shared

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
        V3SetupModel.shared.installationTask != nil
    }

    private var currentProgress: Double? {
        V3SetupModel.shared.installationProgress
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
        V3Sideloading.installed()?.url
    }

    func playFortnite() {
        guard let url = installedAppURL else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func revealFortnite() {
        guard let url = installedAppURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    var canOpenIPA: Bool {
        V3SetupModel.shared.installationTask == nil
    }

    func openIPA(at url: URL) -> Bool {
        guard url.isFileURL, url.pathExtension.lowercased() == "ipa", canOpenIPA else { return false }
        AppRouter.shared.openIPA(url)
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
        guard SystemIntegration.shared.installedAppURL != nil else { throw FortniteIntentError.notInstalled }
        SystemIntegration.shared.playFortnite()
        return .result()
    }
}

struct OpenHomeIntent: AppIntent {
    static var title: LocalizedStringResource = "Open FnMacAssistant Home"
    static var description = IntentDescription("Opens FnMacAssistant on the Home tab.")
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRouter.shared.show(.home)
        return .result()
    }
}

struct OpenDashboardIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Fortnite Tweaks"
    static var description = IntentDescription("Opens FnMacAssistant on the Tweaks tab.")
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRouter.shared.show(.tweaks)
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
            intent: OpenHomeIntent(),
            phrases: ["Open \(.applicationName) Home"],
            shortTitle: "FnMacAssistant Home",
            systemImageName: "house.fill"
        )
        AppShortcut(
            intent: OpenDashboardIntent(),
            phrases: ["Open the Fortnite tweaks in \(.applicationName)"],
            shortTitle: "Fortnite Tweaks",
            systemImageName: "slider.horizontal.3"
        )
    }
}
