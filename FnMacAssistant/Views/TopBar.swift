import SwiftUI
import AppKit

struct BrandButton: View {
    @Binding var selection: SidebarSection
    @ObservedObject private var sparkleUpdater = SparkleUpdaterService.shared
    @State private var isHovered = false

    private let discordURL = URL(string: "https://discord.gg/nfEBGJBfHD")
    private let githubURL = URL(string: "https://github.com/isacucho/FnMacAssistant")

    var body: some View {
        StyledMenu(items: items, minWidth: 210) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 22, height: 22)
                .padding(4)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(isHovered ? 0.1 : 0))
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .animation(.easeInOut(duration: 0.12), value: isHovered)
        }
        .onHover { isHovered = $0 }
        .help("FnMacAssistant")
    }

    private var items: [StyledMenuItem] {
        var result: [StyledMenuItem] = [
            StyledMenuItem(title: "About FnMacAssistant", systemImage: "info.circle") {
                NSApp.orderFrontStandardAboutPanel(nil)
            },
            StyledMenuItem(
                title: "Check for Updates…",
                systemImage: "arrow.triangle.2.circlepath",
                isEnabled: sparkleUpdater.canCheckForUpdates
            ) {
                sparkleUpdater.checkForUpdates()
            },
            .separator("brand-1"),
            StyledMenuItem(
                title: SidebarSection.faq.title,
                systemImage: SidebarSection.faq.systemImage,
                isSelected: selection == .faq
            ) {
                selection = .faq
            },
            StyledMenuItem(
                title: SidebarSection.settings.title,
                systemImage: SidebarSection.settings.systemImage,
                isSelected: selection == .settings
            ) {
                selection = .settings
            },
            .separator("brand-2")
        ]
        if let discordURL {
            result.append(StyledMenuItem(title: "Discord", systemImage: "bubble.left.and.bubble.right") {
                NSWorkspace.shared.open(discordURL)
            })
        }
        if let githubURL {
            result.append(StyledMenuItem(title: "GitHub", systemImage: "chevron.left.forwardslash.chevron.right") {
                NSWorkspace.shared.open(githubURL)
            })
        }
        return result
    }
}

struct TopBar: View {
    @Binding var selection: SidebarSection
    let showsReleases: Bool
    let canGoBack: Bool
    let canGoForward: Bool
    let goBack: () -> Void
    let goForward: () -> Void

    var body: some View {
        ZStack {
            HStack(spacing: 8) {
                BrandButton(selection: $selection)
                HistoryButtons(
                    canGoBack: canGoBack,
                    canGoForward: canGoForward,
                    goBack: goBack,
                    goForward: goForward
                )
                Spacer(minLength: 0)
                TopBarIconButton(systemImage: "questionmark.circle", help: SidebarSection.faq.title) {
                    selection = .faq
                }
                TopBarIconButton(systemImage: "gearshape", help: SidebarSection.settings.title) {
                    selection = .settings
                }
            }

            TopTabBar(selection: $selection, showsReleases: showsReleases)
        }
        .padding(.leading, 80)
        .padding(.trailing, 12)
        .frame(height: 40)
        .frame(maxWidth: .infinity)
        .background(
            Rectangle()
                .fill(Color(nsColor: .windowBackgroundColor))
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(Color.white.opacity(0.08))
                        .frame(height: 1)
                }
                .gesture(WindowDragGesture())
        )
    }
}

private struct TopBarIconButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isHovered ? Color.primary : Color.secondary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(isHovered ? 0.1 : 0))
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { isHovered = $0 }
        .animation(.easeInOut(duration: 0.12), value: isHovered)
    }
}

struct HistoryButtons: View {
    let canGoBack: Bool
    let canGoForward: Bool
    let goBack: () -> Void
    let goForward: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            TopBarIconButton(systemImage: "chevron.left", help: "Back", action: goBack)
                .disabled(!canGoBack)
                .opacity(canGoBack ? 1 : 0.4)
                .keyboardShortcut("[", modifiers: .command)

            TopBarIconButton(systemImage: "chevron.right", help: "Forward", action: goForward)
                .disabled(!canGoForward)
                .opacity(canGoForward ? 1 : 0.4)
                .keyboardShortcut("]", modifiers: .command)
        }
    }
}

struct TopTabBar: View {
    @Binding var selection: SidebarSection
    let showsReleases: Bool
    @ObservedObject private var installer = InstallerService.shared
    @ObservedObject private var downloadManager = DownloadManager.shared

    var body: some View {
        HStack(spacing: 2) {
            ForEach(showsReleases ? SidebarSection.tabs + [.releases] : SidebarSection.tabs) { section in
                TopTabItem(
                    section: section,
                    isSelected: selection == section,
                    showsActivity: activity(for: section)
                ) {
                    selection = section
                }
            }
        }
        .padding(3)
        .fixedSize()
    }

    private func activity(for section: SidebarSection) -> Bool {
        switch section {
        case .install:
            return installer.job != nil || downloadManager.isDownloading
        default:
            return false
        }
    }
}

private struct TopTabItem: View {
    let section: SidebarSection
    let isSelected: Bool
    let showsActivity: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: section.systemImage)
                    .font(.system(size: 12, weight: .semibold))
                Text(section.tabTitle)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                if showsActivity {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                }
            }
            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .contentShape(Capsule())
            .background(
                Capsule(style: .continuous)
                    .fill(backgroundColor)
            )
            .animation(.easeInOut(duration: 0.15), value: isHovered)
        }
        .buttonStyle(.plain)
        .help(section.title)
        .onHover { isHovered = $0 }
    }

    private var backgroundColor: Color {
        if isSelected {
            return Color.accentColor.opacity(0.22)
        }
        if isHovered {
            return Color.primary.opacity(0.08)
        }
        return .clear
    }
}
