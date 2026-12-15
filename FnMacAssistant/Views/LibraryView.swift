import SwiftUI
import AppKit
import os
import Combine

struct LibraryView: View {
    @Binding var selection: SidebarSection
    @ObservedObject private var installer = InstallerService.shared
    @ObservedObject private var patchManager = PatchManager.shared
    @ObservedObject private var downloadManager = DownloadManager.shared
    @ObservedObject private var fallGuys = FallGuysInstaller.shared
    @State private var searchText = ""

    private let columns = [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: 16)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header

                if visibleItems.isEmpty {
                    Text("No games match your search.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .padding(.vertical, 8)
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                        ForEach(visibleItems) { item in
                            GameCard(item: item)
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            installer.refreshInstallState()
            installer.loadCatalog()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Library")
                .font(.title2.weight(.bold))

            Text("\(allItems.count)")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.white.opacity(0.1)))

            Spacer(minLength: 12)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.secondary)
                TextField("Search games", text: $searchText)
                    .textFieldStyle(.plain)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: 300)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.08)))
        }
    }

    private var allItems: [GameItem] {
        GameCatalog.items(installer: installer, patchManager: patchManager, downloads: downloadManager, selection: $selection)
    }

    private var visibleItems: [GameItem] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return allItems }
        return allItems.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.name.localizedCaseInsensitiveContains(query) }
    }
}

enum GameStatus {
    case installed
    case notInstalled
    case comingSoon

    var label: String {
        switch self {
        case .installed:
            return "Installed"
        case .notInstalled:
            return "Not installed"
        case .comingSoon:
            return "Coming soon"
        }
    }

    var systemImage: String {
        switch self {
        case .installed:
            return "checkmark.circle.fill"
        case .notInstalled:
            return "arrow.down.circle"
        case .comingSoon:
            return "clock.fill"
        }
    }

    var color: Color {
        switch self {
        case .installed:
            return .green
        case .notInstalled, .comingSoon:
            return .gray
        }
    }
}

struct GameItem: Identifiable {
    let id: String
    let name: String
    let title: String
    let subtitle: String
    let status: GameStatus
    let tint: Color
    let icon: NSImage?
    let symbol: String
    let actionTitle: String
    let enabled: Bool
    let action: () -> Void
}

enum FallGuysInstall {
    static let appPath = "/Applications/Fall Guys.app"
    static let userAppPath = (NSHomeDirectory() as NSString).appendingPathComponent("Applications/Fall Guys.app")
    static let sideloadFolder = URL(fileURLWithPath: "/Applications/iOS", isDirectory: true)
    static let bundleID = "uk.co.mediatonic.fallguys"
    static let ipaFileName = "FallGuys-latest.ipa"
    static let downloadURL = URL(string: "https://drive.usercontent.google.com/download?id=1R68TC5xK1mZMGPPrW4nVwyIiSvWvWyO2&export=download&confirm=t")!

    struct InstallError: LocalizedError {
        let errorDescription: String?
    }

    static func appURL(fileManager: FileManager = .default) -> URL? {
        for path in [appPath, userAppPath] {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return sideloadedAppURL(fileManager: fileManager)
    }

    static func sideloadedAppURL(fileManager: FileManager = .default) -> URL? {
        let children = (try? fileManager.contentsOfDirectory(at: sideloadFolder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let registered = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID)
        let matches = (children + registered).filter { $0.pathExtension == "app" && isFallGuys($0, fileManager: fileManager) }
        return matches.max { modificationDate($0) < modificationDate($1) }
    }

    static func version(of app: URL) -> String? {
        for info in infoDictionaries(of: app) {
            if let version = info["CFBundleShortVersionString"] as? String {
                return version
            }
        }
        return nil
    }

    static func launch(_ app: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [app.path]
        try? process.run()
    }

    static func sideload(ipa: URL, with cli: URL, status: @escaping (String, Double) -> Void) async throws -> URL {
        let files = FileManager.default
        guard files.isExecutableFile(atPath: cli.path) else { throw V3Sideloading.Failure.missingCLI }
        guard files.fileExists(atPath: ipa.path) else {
            throw InstallError(errorDescription: "The Fall Guys IPA is no longer in the download folder. Download it again.")
        }
        let temp = files.temporaryDirectory
        let directory = temp.appendingPathComponent("FnMacAssistant-sign-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }

        let process = Process()
        process.executableURL = cli
        process.environment = V3Sideloading.environment(for: cli)
        process.environment?["TMPDIR"] = temp.path
        process.currentDirectoryURL = directory
        process.arguments = ["sign", "--package", ipa.path, "--apple-id", "--mac", "--register-and-install"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()

        let stage = OSAllocatedUnfairLock(initialState: SidelightStage.preparing)
        try process.runLogged("Sidelight", "Sign and install Fall Guys on Mac", captureStages: true) { line in
            guard let next = SidelightStage.read(line) else { return }
            stage.withLock { if next.rawValue > $0.rawValue { $0 = next } }
        }
        defer {
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
        }

        let deadline = ContinuousClock.now + .seconds(900)
        var reported = -1
        while process.isRunning {
            let current = stage.withLock { $0 }
            if current.rawValue > reported {
                status(current.label, current.progress)
                reported = current.rawValue
            }
            guard ContinuousClock.now < deadline else { throw V3Sideloading.Failure.signingFailed }
            try await Task.sleep(for: .milliseconds(200))
        }

        status("Cleaning up Sidelight staging folders…", 0.95)
        await Task.detached(priority: .utility) { V3Sideloading.cleanStages(in: temp) }.value
        guard process.terminationStatus == 0 else { throw V3Sideloading.Failure.signingFailed }
        try Task.checkCancellation()

        guard let app = sideloadedAppURL() ?? appURL() else {
            throw InstallError(errorDescription: "Sidelight finished, but FnMacAssistant couldn’t find the installed Fall Guys app.")
        }
        ToolConsole.log("Sidelight", "Installed Fall Guys at \(app.path)")
        return app
    }

    private enum SidelightStage: Int {
        case preparing, registering, signing, installing, complete

        var label: String {
            switch self {
            case .preparing: return "Preparing Fall Guys for Sidelight…"
            case .registering: return "Registering this Mac…"
            case .signing: return "Signing Fall Guys…"
            case .installing: return "Installing Fall Guys on this Mac…"
            case .complete: return "Sidelight finished installing Fall Guys"
            }
        }

        var progress: Double {
            switch self {
            case .preparing: return 0.05
            case .registering: return 0.15
            case .signing: return 0.35
            case .installing: return 0.7
            case .complete: return 0.9
            }
        }

        nonisolated static func read(_ line: String) -> SidelightStage? {
            if line.contains("Installation complete!") { return .complete }
            if line.contains("Installing to device:") { return .installing }
            if line.contains("Signing bundle:") { return .signing }
            if line.contains("Registering device:") { return .registering }
            return nil
        }
    }

    private static func isFallGuys(_ app: URL, fileManager: FileManager = .default) -> Bool {
        infoDictionaries(of: app, fileManager: fileManager).contains { info in
            guard let id = (info["CFBundleIdentifier"] as? String)?.lowercased() else { return false }
            return id == bundleID || id.hasPrefix(bundleID + ".")
        }
    }

    private static func infoDictionaries(of app: URL, fileManager: FileManager = .default) -> [[String: Any]] {
        let wrapper = app.appendingPathComponent("Wrapper", isDirectory: true)
        let wrapped = ((try? fileManager.contentsOfDirectory(at: wrapper, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "app" }
            .map { $0.appendingPathComponent("Info.plist") }
        let candidates = wrapped + [app.appendingPathComponent("Info.plist"), app.appendingPathComponent("Contents/Info.plist")]
        return candidates.compactMap { url in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        }
    }

    private static func modificationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }
}

@MainActor
final class FallGuysInstaller: ObservableObject {
    static let shared = FallGuysInstaller()

    @Published private(set) var task: Task<Void, Never>?
    @Published private(set) var status: String?
    @Published private(set) var progress: Double?
    @Published private(set) var lastMessage: String?
    @Published var setupRequest: UUID?

    var isBusy: Bool { task != nil }

    func install(_ ipa: URL) {
        guard task == nil else { return }
        let setup = V3SetupModel.shared
        lastMessage = nil
        status = "Checking Sidelight sign-in…"
        progress = nil
        task = Task {
            defer {
                self.task = nil
                self.status = nil
                self.progress = nil
            }
            await setup.checkSidelightSession()
            guard let cli = setup.sidelight, setup.sidelightSignedIn else {
                self.lastMessage = "Set up Sidelight in the onboarding, then install Fall Guys again."
                self.setupRequest = UUID()
                return
            }
            do {
                let app = try await FallGuysInstall.sideload(ipa: ipa, with: cli) { label, value in
                    self.status = label
                    self.progress = value
                }
                let version = FallGuysInstall.version(of: app).map { " \($0)" } ?? ""
                self.lastMessage = "Installed Fall Guys\(version)."
            } catch is CancellationError {
                self.lastMessage = "Fall Guys installation canceled."
            } catch {
                self.lastMessage = error.localizedDescription
            }
        }
    }

    func cancel() {
        task?.cancel()
    }
}

enum DownloadedIPA {
    static func isFallGuys(_ file: URL) -> Bool {
        file.lastPathComponent == FallGuysInstall.ipaFileName
    }

    static func canInstall(_ file: URL) -> Bool {
        isFallGuys(file) ? !FallGuysInstaller.shared.isBusy : InstallerService.shared.canInstall
    }

    static func install(_ file: URL) {
        if isFallGuys(file) {
            FallGuysInstaller.shared.install(file)
        } else {
            InstallerService.shared.install(file: file)
        }
    }
}

enum GameCatalog {
    static func items(installer: InstallerService, patchManager: PatchManager, downloads: DownloadManager, selection: Binding<SidebarSection>) -> [GameItem] {
        var items: [GameItem] = []

        if let app = installer.installKind.appURL {
            let needsPatch = installer.installKind.isSideload && !patchManager.patchCompleted
            items.append(GameItem(
                id: "fortnite",
                name: "Fortnite",
                title: "Fortnite \(installer.installedVersion ?? "")",
                subtitle: installer.installKind.title,
                status: .installed,
                tint: .teal,
                icon: NSWorkspace.shared.icon(forFile: app.path),
                symbol: "gamecontroller.fill",
                actionTitle: needsPatch ? "Patch" : "Play",
                enabled: installer.job == nil,
                action: {
                    if needsPatch {
                        selection.wrappedValue = .patch
                    } else {
                        installer.launchFortnite()
                    }
                }
            ))
        } else {
            items.append(GameItem(
                id: "fortnite",
                name: "Fortnite",
                title: "Fortnite",
                subtitle: "Not installed. Install it from the Dashboard.",
                status: .notInstalled,
                tint: .blue,
                icon: nil,
                symbol: "gamecontroller.fill",
                actionTitle: "Install",
                enabled: true,
                action: {
                    selection.wrappedValue = .dashboard
                }
            ))
        }

        if let app = FallGuysInstall.appURL() {
            let version = FallGuysInstall.version(of: app).map { "Version \($0)" } ?? "Installed"
            items.append(GameItem(
                id: "fallguys",
                name: "Fall Guys",
                title: "Fall Guys",
                subtitle: version,
                status: .installed,
                tint: .orange,
                icon: NSWorkspace.shared.icon(forFile: app.path),
                symbol: "figure.run",
                actionTitle: "Play",
                enabled: true,
                action: { FallGuysInstall.launch(app) }
            ))
        } else {
            let fallGuys = FallGuysInstaller.shared
            let active = downloads.activeItem(for: FallGuysInstall.downloadURL)
            let downloaded = active == nil ? downloads.downloadedFile(named: FallGuysInstall.ipaFileName) : nil
            let actionTitle: String
            let enabled: Bool
            let action: () -> Void
            let subtitle: String
            if fallGuys.isBusy {
                actionTitle = fallGuys.status ?? "Installing…"
                enabled = false
                action = {}
                subtitle = "Installing Fall Guys with Sidelight."
            } else if let active {
                let percent = Int((active.progress * 100).rounded())
                actionTitle = active.state == .paused ? "Resume · \(percent)%" : "Pause · \(percent)%"
                enabled = true
                action = { downloads.pauseOrResume(active) }
                subtitle = "Downloading the Fall Guys IPA."
            } else if let downloaded {
                actionTitle = "Install"
                enabled = true
                action = { fallGuys.install(downloaded) }
                subtitle = fallGuys.lastMessage ?? "IPA downloaded. Install it with the Sidelight account from the onboarding setup."
            } else {
                actionTitle = "Download IPA"
                enabled = !downloads.isActive
                action = {
                    downloads.startDownload(from: FallGuysInstall.downloadURL, fileName: FallGuysInstall.ipaFileName)
                }
                subtitle = downloads.isActive
                    ? "Wait for the current download to finish."
                    : (fallGuys.lastMessage ?? "Not installed. Download the IPA, then install it with Sidelight.")
            }
            items.append(GameItem(
                id: "fallguys",
                name: "Fall Guys",
                title: "Fall Guys",
                subtitle: subtitle,
                status: .notInstalled,
                tint: .orange,
                icon: nil,
                symbol: "figure.run",
                actionTitle: actionTitle,
                enabled: enabled,
                action: action
            ))
        }

        return items
    }
}

struct GameCard: View {
    let item: GameItem

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                LinearGradient(
                    colors: [item.tint.opacity(0.95), item.tint.opacity(0.55)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                artwork

                HStack(spacing: 5) {
                    Image(systemName: item.status.systemImage)
                        .foregroundStyle(item.status.color)
                    Text(item.status.label)
                        .foregroundColor(.white)
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.black.opacity(0.35), in: Capsule())
                .padding(12)

                Text(item.name)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(14)
            }
            .frame(maxWidth: .infinity, minHeight: 116, maxHeight: 116)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .scaleEffect(isHovered ? 1.015 : 1)
            .animation(.easeOut(duration: 0.15), value: isHovered)

            HStack(spacing: 6) {
                Text(item.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "info.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.secondary)
            }
            .help(item.subtitle)

            Button(action: item.action) {
                Text(item.actionTitle)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(!item.enabled)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(isHovered ? 0.18 : 0.08))
        )
        .onHover { isHovered = $0 }
        .help(item.subtitle)
    }

    @ViewBuilder
    private var artwork: some View {
        if let icon = item.icon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        } else {
            Image(systemName: item.symbol)
                .font(.system(size: 60, weight: .semibold))
                .foregroundColor(.white.opacity(0.2))
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        }
    }
}
