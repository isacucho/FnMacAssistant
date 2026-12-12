import SwiftUI
import AppKit

struct StyledMenuItem: Identifiable {
    enum Kind {
        case action
        case header
        case separator
    }

    let id: String
    let kind: Kind
    let title: String
    let systemImage: String?
    let isSelected: Bool
    let isDestructive: Bool
    let isEnabled: Bool
    let action: () -> Void

    init(
        id: String? = nil,
        title: String,
        systemImage: String? = nil,
        isSelected: Bool = false,
        isDestructive: Bool = false,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) {
        self.id = id ?? title
        self.kind = .action
        self.title = title
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.isDestructive = isDestructive
        self.isEnabled = isEnabled
        self.action = action
    }

    private init(id: String, kind: Kind, title: String) {
        self.id = id
        self.kind = kind
        self.title = title
        self.systemImage = nil
        self.isSelected = false
        self.isDestructive = false
        self.isEnabled = false
        self.action = {}
    }

    static func separator(_ id: String = UUID().uuidString) -> StyledMenuItem {
        StyledMenuItem(id: "separator-\(id)", kind: .separator, title: "")
    }

    static func header(_ title: String) -> StyledMenuItem {
        StyledMenuItem(id: "header-\(title)", kind: .header, title: title)
    }
}

struct StyledMenu<Label: View>: View {
    let items: [StyledMenuItem]
    var minWidth: CGFloat = 200
    @ViewBuilder let label: () -> Label

    @State private var isPresented = false
    @State private var lastDismissal = Date.distantPast

    var body: some View {
        Button {
            if isPresented {
                isPresented = false
            } else if Date().timeIntervalSince(lastDismissal) > 0.25 {
                isPresented = true
            }
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .background(
            ArrowlessPopover(isPresented: $isPresented, onDismiss: { lastDismissal = Date() }) {
                StyledMenuList(items: items, minWidth: minWidth) {
                    isPresented = false
                }
            }
        )
    }
}

extension StyledMenu where Label == StyledMenuLabel {
    init(title: String, systemImage: String? = nil, minWidth: CGFloat = 200, items: [StyledMenuItem]) {
        self.items = items
        self.minWidth = minWidth
        self.label = { StyledMenuLabel(title: title, systemImage: systemImage) }
    }
}

struct StyledMenuLabel: View {
    let title: String
    let systemImage: String?

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
            }
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 4)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(isHovered ? 0.08 : 0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
        .onHover { isHovered = $0 }
        .animation(.easeInOut(duration: 0.12), value: isHovered)
    }
}

private struct StyledMenuList: View {
    let items: [StyledMenuItem]
    let minWidth: CGFloat
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(items) { item in
                switch item.kind {
                case .separator:
                    Rectangle()
                        .fill(Color.primary.opacity(0.1))
                        .frame(height: 1)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                case .header:
                    Text(item.title.uppercased())
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.top, 6)
                        .padding(.bottom, 2)
                case .action:
                    StyledMenuRow(item: item) {
                        dismiss()
                        DispatchQueue.main.async {
                            item.action()
                        }
                    }
                }
            }
        }
        .padding(6)
        .frame(minWidth: minWidth, alignment: .leading)
        .fixedSize()
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
                .padding(1)
        )
    }
}

private struct StyledMenuRow: View {
    let item: StyledMenuItem
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let systemImage = item.systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 16)
                }
                Text(item.title)
                    .font(.system(size: 13, weight: item.isSelected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 12)
                if item.isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(isHovered ? Color.white : Color.accentColor)
                }
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(highlight)
            )
        }
        .buttonStyle(.plain)
        .disabled(!item.isEnabled)
        .onHover { isHovered = $0 && item.isEnabled }
    }

    private var foreground: Color {
        if !item.isEnabled {
            return .secondary
        }
        if isHovered {
            return .white
        }
        return item.isDestructive ? .red : .primary
    }

    private var highlight: Color {
        guard isHovered else { return .clear }
        return item.isDestructive ? Color.red.opacity(0.85) : Color.accentColor.opacity(0.85)
    }
}

private struct ArrowlessPopover<Content: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    let onDismiss: () -> Void
    let content: () -> Content

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onClose = { [binding = $isPresented, onDismiss] in
            onDismiss()
            if binding.wrappedValue {
                binding.wrappedValue = false
            }
        }

        if isPresented {
            if let popover = coordinator.popover {
                (popover.contentViewController as? NSHostingController<Content>)?.rootView = content()
            } else {
                let hosting = NSHostingController(rootView: content())
                hosting.sizingOptions = [.preferredContentSize]
                let popover = NSPopover()
                popover.behavior = .transient
                popover.animates = true
                popover.contentViewController = hosting
                popover.delegate = coordinator
                let hideAnchor = NSSelectorFromString("setShouldHideAnchor:")
                if popover.responds(to: hideAnchor) {
                    popover.setValue(true, forKey: "shouldHideAnchor")
                }
                coordinator.popover = popover
                DispatchQueue.main.async {
                    guard nsView.window != nil, coordinator.popover === popover else { return }
                    popover.show(relativeTo: nsView.bounds, of: nsView, preferredEdge: .minY)
                }
            }
        } else if let popover = coordinator.popover {
            coordinator.popover = nil
            popover.performClose(nil)
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.popover?.close()
        coordinator.popover = nil
    }

    final class Coordinator: NSObject, NSPopoverDelegate {
        var popover: NSPopover?
        var onClose: () -> Void = {}

        func popoverDidClose(_ notification: Notification) {
            popover = nil
            onClose()
        }
    }
}
