import SwiftUI
import AppKit

struct BrandButton: View {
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
        .accessibilityLabel("FnMacAssistant Menu")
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
            }
        ]
        result.append(StyledMenuItem(title: "Release Notes", systemImage: "list.bullet.rectangle.portrait") {
            ReleaseNotesPresenter.shared.present()
        })
        result.append(.separator("brand-1"))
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
    @AppStorage("showAdvancedTools") private var showAdvancedTools = false
    @Environment(\.openWindow) private var openWindow
    @Binding var selection: SidebarSection
    let showsReleases: Bool
    let leadingInset: CGFloat
    let canGoBack: Bool
    let canGoForward: Bool
    let goBack: () -> Void
    let goForward: () -> Void

    private var sideReserve: CGFloat { showAdvancedTools ? 138 : 112 }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                HStack(spacing: 8) {
                    BrandButton()
                    HistoryButtons(
                        canGoBack: canGoBack,
                        canGoForward: canGoForward,
                        goBack: goBack,
                        goForward: goForward
                    )
                    Spacer(minLength: 0)
                    if showAdvancedTools {
                        let tools: [SidebarSection] = [.patch, .updateAssistant, .gameAssets]
                        StyledMenu(items: tools.map { section in
                            StyledMenuItem(title: section.title, systemImage: section.systemImage,
                                           isSelected: selection == section) {
                                selection = section
                            }
                        }, minWidth: 180) {
                            TopBarIconLabel(systemImage: "wrench.and.screwdriver", isSelected: tools.contains(selection))
                        }
                        .help("Advanced Tools")
                        .accessibilityLabel("Advanced Tools")
                    }
                    TopBarIconButton(systemImage: "terminal", help: "Show Console", isSelected: false) {
                        openWindow(id: "tool-console")
                    }
                    TopBarIconButton(systemImage: "questionmark.circle", help: SidebarSection.faq.title, isSelected: selection == .faq) {
                        selection = .faq
                    }
                    SettingsLink {
                        TopBarIconLabel(systemImage: "gearshape", isSelected: false)
                    }
                    .buttonStyle(.plain)
                    .help("Settings")
                    .accessibilityLabel("Settings")
                }

                ViewThatFits(in: .horizontal) {
                    TopTabBar(selection: $selection, showsReleases: showsReleases, compact: false)
                    TopTabBar(selection: $selection, showsReleases: showsReleases, compact: true)
                }
                .frame(maxWidth: max(0, proxy.size.width - 2 * sideReserve))
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .padding(.leading, leadingInset)
        .padding(.trailing, 12)
        .frame(height: 40)
        .frame(maxWidth: .infinity)
        .background(
            HStack(spacing: 0) {
                Color.clear
                    .frame(width: leadingInset)
                    .allowsHitTesting(false)
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(WindowDragGesture())
            }
            .overlay(alignment: .bottom) {
                Divider()
            }
        )
    }
}

struct WindowChromeConfigurator: NSViewRepresentable {
    @Binding var isFullScreen: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(isFullScreen: $isFullScreen)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { context.coordinator.attach(to: view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { context.coordinator.attach(to: nsView) }
    }

    final class Coordinator {
        private let isFullScreen: Binding<Bool>
        private weak var window: NSWindow?
        private weak var topBarAnchor: NSView?
        private var observers: [NSObjectProtocol] = []

        init(isFullScreen: Binding<Bool>) {
            self.isFullScreen = isFullScreen
        }

        func attach(to anchor: NSView) {
            guard let window = anchor.window, let frameView = window.contentView?.superview else { return }
            topBarAnchor = anchor
            if self.window === window {
                layoutButtons()
                return
            }
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            self.window = window
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            placements = types.compactMap { type in
                guard let button = window.standardWindowButton(type), let container = button.superview else { return nil }
                let rect = container.convert(button.frame, to: frameView)
                return Placement(button: button, x: rect.minX)
            }
            for placement in placements {
                placement.button.removeFromSuperview()
                frameView.addSubview(placement.button)
            }
            setFullScreen(window.styleMask.contains(.fullScreen))
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                    self?.setFullScreen(true)
                },
                center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                    self?.setFullScreen(false)
                },
                center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
                    self?.layoutButtons()
                }
            ]
        }

        private func setFullScreen(_ value: Bool) {
            isFullScreen.wrappedValue = value
            layoutButtons()
        }

        private func layoutButtons() {
            guard let window, let frameView = window.contentView?.superview,
                  let anchor = topBarAnchor, anchor.window === window else { return }
            let fullScreen = window.styleMask.contains(.fullScreen)
            let centerY = frameView.convert(NSPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), from: anchor).y
            for placement in placements {
                let size = placement.button.frame.size
                placement.button.isHidden = fullScreen
                placement.button.frame = NSRect(
                    x: placement.x,
                    y: centerY - size.height / 2,
                    width: size.width,
                    height: size.height
                )
            }
        }

        private struct Placement {
            let button: NSButton
            let x: CGFloat
        }

        private var placements: [Placement] = []
    }
}

private struct TopBarIconLabel: View {
    let systemImage: String
    let isSelected: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.body.weight(.medium))
            .imageScale(.large)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(isEnabled && (isHovered || isSelected) ? Color.primary : Color.secondary)
            .frame(width: 28, height: 28)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(isHovered && isEnabled ? 0.1 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .onHover { isHovered = $0 }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: isHovered)
    }
}

private struct TopBarIconButton: View {
    let systemImage: String
    let help: String
    var isSelected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            TopBarIconLabel(systemImage: systemImage, isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
    var compact = false
    @ObservedObject private var setup = V3SetupModel.shared

    var body: some View {
        HStack(spacing: 2) {
            ForEach(showsReleases ? SidebarSection.tabs + [.releases] : SidebarSection.tabs) { section in
                TopTabItem(
                    section: section,
                    isSelected: selection == section,
                    showsActivity: activity(for: section),
                    compact: compact
                ) {
                    selection = section
                }
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.05), in: Capsule(style: .continuous))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sections")
    }

    private func activity(for section: SidebarSection) -> Bool {
        section == .home && setup.installationTask != nil
    }
}

private struct TopTabItem: View {
    let section: SidebarSection
    let isSelected: Bool
    let showsActivity: Bool
    var compact = false
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: section.systemImage)
                    .font(.callout.weight(.semibold))
                    .symbolRenderingMode(.hierarchical)
                if !compact {
                    Text(section.tabTitle)
                        .font(.body.weight(isSelected ? .semibold : .medium))
                        .lineLimit(1)
                }
                if showsActivity {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                }
            }
            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
            .padding(.horizontal, compact ? 9 : 11)
            .padding(.vertical, 5)
            .contentShape(Capsule())
            .background(
                Capsule(style: .continuous)
                    .fill(backgroundColor)
            )
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: isHovered)
        }
        .buttonStyle(.plain)
        .help(section.title)
        .onHover { isHovered = $0 }
        .accessibilityLabel(section.tabTitle)
        .accessibilityValue(showsActivity ? "In progress" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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
