import SwiftUI
import AppKit

struct ReleasesView: View {
    @State private var selectedID: String? = ReleaseNotes.all.first?.id
    private let groups = ReleaseNotes.groups
    private var feedbackURL: URL? { FeedbackLink.newIssueURL }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Release notes")
                .font(.system(size: 26, weight: .bold))

            HStack(alignment: .top, spacing: 24) {
                versionList
                    .frame(width: 210)

                Divider()

                detailColumn
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.08))
        )
        .padding(24)
    }

    private var versionList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 4)

                        ForEach(group.releases) { release in
                            ReleaseListRow(
                                release: release,
                                isSelected: selectedID == release.id
                            ) {
                                selectedID = release.id
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var detailColumn: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let feedbackURL {
                        Link("Report a bug, request a feature, or share a thought", destination: feedbackURL)
                            .font(.system(size: 13, weight: .medium))
                            .padding(.bottom, 18)
                    }

                    ForEach(Array(ReleaseNotes.all.enumerated()), id: \.element.id) { index, release in
                        ReleaseDetail(release: release)
                            .id(release.id)

                        if index < ReleaseNotes.all.count - 1 {
                            Divider()
                                .padding(.vertical, 20)
                        }
                    }
                }
                .padding(.trailing, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: selectedID) { _, newValue in
                guard let newValue else { return }
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(newValue, anchor: .top)
                }
            }
        }
    }
}

private struct ReleaseListRow: View {
    let release: ReleaseNote
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(release.version)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                Text(release.product)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.22) : (isHovered ? Color.primary.opacity(0.07) : .clear))
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct ReleaseDetail: View {
    let release: ReleaseNote

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Version \(release.version)")
                    .font(.system(size: 17, weight: .bold))
                Text(release.product)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.secondary)
                if release.isUnreleased {
                    ReleaseTagPill(title: "Unreleased", color: .secondary)
                } else if let date = release.displayDate {
                    Text(date)
                        .font(.system(size: 14))
                        .foregroundColor(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(release.entries.enumerated()), id: \.offset) { index, entry in
                    let showsTag = index == 0 || release.entries[index - 1].tag != entry.tag
                    let isLast = index == release.entries.count - 1
                    HStack(alignment: .top, spacing: 14) {
                        ZStack(alignment: .leading) {
                            if showsTag {
                                ReleaseTagPill(title: entry.tag.rawValue, color: entry.tag.color)
                            }
                        }
                        .frame(width: 76, alignment: .leading)

                        VStack(spacing: 0) {
                            Circle()
                                .fill(entry.tag.color)
                                .frame(width: 6, height: 6)
                                .padding(.top, 6)
                            if !isLast {
                                Rectangle()
                                    .fill(Color.primary.opacity(0.12))
                                    .frame(width: 1)
                                    .frame(maxHeight: .infinity)
                                    .padding(.top, 4)
                            }
                        }
                        .frame(width: 10)

                        Text(entry.text)
                            .font(.system(size: 13))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, isLast ? 0 : 14)
                    }
                }
            }
        }
    }
}

private struct ReleaseTagPill: View {
    let title: String
    let color: Color

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }
}

private extension ReleaseNote.Tag {
    var color: Color {
        switch self {
        case .new:
            return .green
        case .update:
            return .purple
        case .bugFix:
            return .orange
        }
    }
}

struct FloatingWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { view.window?.level = .floating }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { nsView.window?.level = .floating }
    }
}
