import SwiftUI
import AppKit

struct LibraryView: View {
    @Binding var selection: SidebarSection
    @ObservedObject private var installer = InstallerService.shared
    @ObservedObject private var patchManager = PatchManager.shared
    @ObservedObject private var downloadManager = DownloadManager.shared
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
    static let ipaFileName = "FallGuys-latest.ipa"
    static let downloadURL = URL(string: "https://drive.usercontent.google.com/download?id=1R68TC5xK1mZMGPPrW4nVwyIiSvWvWyO2&export=download&confirm=t")!

    static func appURL(fileManager: FileManager = .default) -> URL? {
        for path in [appPath, userAppPath] {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return nil
    }

    static func version(of app: URL) -> String? {
        for relative in ["Wrapper/FallGuys.app/Info.plist", "Info.plist"] {
            let url = app.appendingPathComponent(relative)
            if let data = try? Data(contentsOf: url),
               let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let version = info["CFBundleShortVersionString"] as? String {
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
                subtitle: "Not installed. Install an IPA from the Install section.",
                status: .notInstalled,
                tint: .blue,
                icon: nil,
                symbol: "gamecontroller.fill",
                actionTitle: "Install",
                enabled: true,
                action: {
                    selection.wrappedValue = .install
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
            let isDownloading = downloads.downloads.contains {
                $0.url == FallGuysInstall.downloadURL && ($0.state == .downloading || $0.state == .paused)
            }
            items.append(GameItem(
                id: "fallguys",
                name: "Fall Guys",
                title: "Fall Guys",
                subtitle: "Not installed. Download the latest IPA to your Downloads folder.",
                status: .notInstalled,
                tint: .orange,
                icon: nil,
                symbol: "figure.run",
                actionTitle: isDownloading ? "Downloading" : "Download IPA",
                enabled: !isDownloading,
                action: {
                    downloads.startDownload(from: FallGuysInstall.downloadURL, fileName: FallGuysInstall.ipaFileName)
                }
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
