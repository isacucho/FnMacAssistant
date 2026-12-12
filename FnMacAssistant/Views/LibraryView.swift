import SwiftUI

struct LibraryView: View {
    @Binding var selection: SidebarSection

    var body: some View {
        ScrollView {
            LibraryGrid(selection: $selection, showsControls: true)
                .padding(24)
                .frame(maxWidth: 1180, alignment: .leading)
        }
    }
}

enum LibraryStatus: String, CaseIterable, Identifiable {
    case installed = "Installed"
    case tested = "Tested"
    case untested = "Untested"

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .installed:
            return .green
        case .tested:
            return .purple
        case .untested:
            return .orange
        }
    }

    var systemImage: String {
        switch self {
        case .installed:
            return "checkmark.circle.fill"
        case .tested:
            return "checkmark.seal.fill"
        case .untested:
            return "exclamationmark.triangle.fill"
        }
    }
}

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all = "All builds"
    case installed = "Installed"
    case tested = "Tested"
    case untested = "Untested"

    var id: String { rawValue }

    func matches(_ status: LibraryStatus) -> Bool {
        switch self {
        case .all:
            return true
        case .installed:
            return status == .installed
        case .tested:
            return status == .tested
        case .untested:
            return status == .untested
        }
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case newest = "Newest first"
    case oldest = "Oldest first"
    case name = "Name"

    var id: String { rawValue }
}

struct LibraryGrid: View {
    @Binding var selection: SidebarSection
    let showsControls: Bool

    @ObservedObject private var installer = InstallerService.shared
    @ObservedObject private var downloadManager = DownloadManager.shared
    @ObservedObject private var patchManager = PatchManager.shared
    @State private var searchText = ""
    @State private var filter: LibraryFilter = .all
    @State private var sort: LibrarySort = .newest

    private let columns = [GridItem(.adaptive(minimum: 190, maximum: 260), spacing: 16)]

    private struct Item: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let version: String?
        let status: LibraryStatus
        let icon: String
        let actionTitle: String
        let enabled: Bool
        let help: String?
        let action: () -> Void
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            if visibleItems.isEmpty {
                Text(emptyMessage)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .padding(.vertical, 8)
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                    ForEach(visibleItems) { item in
                        LibraryCard(
                            title: item.title,
                            subtitle: item.subtitle,
                            version: item.version,
                            status: item.status,
                            icon: item.icon,
                            actionTitle: item.actionTitle,
                            enabled: item.enabled,
                            action: item.action
                        )
                        .help(item.help ?? item.title)
                    }
                }
            }
        }
        .onAppear {
            installer.refreshInstallState()
            installer.loadCatalog()
        }
    }

    @ViewBuilder
    private var header: some View {
        HStack(spacing: 12) {
            Text("Library")
                .font(.title2.weight(.bold))

            if showsControls {
                Spacer(minLength: 12)

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                    TextField("Search library", text: $searchText)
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

                StyledMenu(
                    title: "Filter and sort",
                    systemImage: "line.3.horizontal.decrease",
                    items: filterSortItems
                )
                .fixedSize()
            } else {
                Spacer()

                Button("View all") { selection = .library }
                    .buttonStyle(.bordered)
                Button("Open Install") { selection = .install }
                    .buttonStyle(.bordered)
            }
        }
    }

    private var filterSortItems: [StyledMenuItem] {
        var items: [StyledMenuItem] = [.header("Show")]
        items += LibraryFilter.allCases.map { option in
            StyledMenuItem(id: "filter-\(option.rawValue)", title: option.rawValue, isSelected: filter == option) {
                filter = option
            }
        }
        items.append(.separator("library-sort"))
        items.append(.header("Sort"))
        items += LibrarySort.allCases.map { option in
            StyledMenuItem(id: "sort-\(option.rawValue)", title: option.rawValue, isSelected: sort == option) {
                sort = option
            }
        }
        return items
    }

    private var emptyMessage: String {
        if installer.isLoadingCatalog {
            return "Loading builds…"
        }
        if !searchText.isEmpty || filter != .all {
            return "No builds match the current search or filter."
        }
        return installer.catalogError ?? "No builds available yet."
    }

    private var visibleItems: [Item] {
        var items = allItems.filter { filter.matches($0.status) }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            items = items.filter {
                $0.title.localizedCaseInsensitiveContains(query)
                    || $0.subtitle.localizedCaseInsensitiveContains(query)
                    || ($0.version ?? "").localizedCaseInsensitiveContains(query)
            }
        }
        let installed = items.filter { $0.status == .installed }
        var others = items.filter { $0.status != .installed }
        switch sort {
        case .newest:
            others.sort { ($0.version ?? "").compare($1.version ?? "", options: .numeric) == .orderedDescending }
        case .oldest:
            others.sort { ($0.version ?? "").compare($1.version ?? "", options: .numeric) == .orderedAscending }
        case .name:
            others.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        return installed + others
    }

    private var allItems: [Item] {
        var items: [Item] = []
        if let app = installer.installKind.appURL {
            let needsPatch = installer.installKind.isSideload && !patchManager.patchCompleted
            items.append(Item(
                id: "installed",
                title: "Fortnite \(installer.installedVersion ?? "")",
                subtitle: installer.installKind.title,
                version: installer.installedVersion,
                status: .installed,
                icon: "gamecontroller.fill",
                actionTitle: needsPatch ? "Patch" : "Play",
                enabled: installer.job == nil,
                help: app.path,
                action: {
                    if needsPatch {
                        selection = .patch
                    } else {
                        installer.launchFortnite()
                    }
                }
            ))
        }

        for entry in installer.catalog {
            let file = downloadedFile(for: entry)
            items.append(Item(
                id: entry.name,
                title: entry.displayName,
                subtitle: entry.summary.isEmpty ? (entry.gameVersion.map { "Fortnite \($0)" } ?? "Fortnite IPA") : entry.summary,
                version: entry.gameVersion,
                status: installer.isTested(entry) ? .tested : .untested,
                icon: file == nil ? "icloud.and.arrow.down" : "doc.zipper",
                actionTitle: file == nil ? "Download" : "Install",
                enabled: file == nil ? !downloadManager.isDownloading : installer.canInstall,
                help: nil,
                action: {
                    if let file {
                        installer.install(file: file)
                    } else {
                        downloadManager.startDownload(from: entry.downloadURL)
                    }
                }
            ))
        }
        return items
    }

    private func downloadedFile(for entry: IPAEntry) -> URL? {
        guard let folder = downloadManager.defaultDownloadFolder
                ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return nil }
        let file = folder.appendingPathComponent(entry.downloadURL.lastPathComponent)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }
}

private struct LibraryCard: View {
    let title: String
    let subtitle: String
    let version: String?
    let status: LibraryStatus
    let icon: String
    let actionTitle: String
    let enabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .bottom) {
                LinearGradient(
                    colors: [Color.accentColor.opacity(0.75), Color.purple.opacity(0.7), Color.red.opacity(0.45)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                VStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 30, weight: .semibold))
                    Text("FORTNITE")
                        .font(.system(size: 20, weight: .heavy))
                        .tracking(1.2)
                    if let version {
                        Text(version)
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .opacity(0.85)
                    }
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.bottom, 28)

                HStack(spacing: 5) {
                    Image(systemName: status.systemImage)
                        .foregroundStyle(status.color)
                    Text(status.rawValue)
                        .foregroundColor(.white)
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.black.opacity(0.45), in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.15)))
                .padding(.bottom, 12)
            }
            .frame(height: 210)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .scaleEffect(isHovered ? 1.015 : 1)
            .animation(.easeOut(duration: 0.15), value: isHovered)

            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .lineLimit(2, reservesSpace: true)

            Button(action: action) {
                Text(actionTitle)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(!enabled)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(isHovered ? 0.18 : 0.08))
        )
        .onHover { isHovered = $0 }
    }
}
