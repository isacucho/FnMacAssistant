import SwiftUI
import AppKit

struct ReleasesView: View {
    var onClose: (() -> Void)? = nil

    @ObservedObject private var releaseChecker = AppReleaseChecker.shared
    private let groups = ReleaseNotes.groups

    var body: some View {
        if onClose != nil {
            content
        } else {
            content
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.white.opacity(0.08))
                )
                .padding(24)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 28)
                .padding(.top, 24)
                .padding(.bottom, 16)

            Divider()

            ScrollView {
                releaseList
                    .padding(.horizontal, 28)
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if onClose != nil {
                Divider()
                footer
                    .padding(.horizontal, 28)
                    .padding(.vertical, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                Text("Release notes")
                    .font(.system(size: 26, weight: .bold))
                Spacer(minLength: 12)
                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.secondary)
                            .frame(width: 28, height: 28)
                            .background(Color.primary.opacity(0.08), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Close")
                }
            }

            Button(action: reportIssue) {
                Text("Report a bug, request a feature, or share a thought")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.accentColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
            .onHover { inside in
                if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
        }
    }

    private var releaseList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(groups.enumerated()), id: \.element.id) { groupIndex, group in
                if group.title != "Unreleased" {
                    Text(group.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.secondary)
                        .padding(.top, groupIndex == 0 ? 0 : 28)
                        .padding(.bottom, 14)
                }

                ForEach(Array(group.releases.enumerated()), id: \.element.id) { index, release in
                    ReleaseDetail(release: release)
                    if index < group.releases.count - 1 || groupIndex < groups.count - 1 {
                        Divider()
                            .padding(.vertical, 20)
                    }
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Toggle("Don't show again", isOn: $releaseChecker.isPromptVersionSuppressed)
                .toggleStyle(.checkbox)
            Spacer(minLength: 12)
            Button {
                onClose?()
            } label: {
                Text("Close")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 8)
                    .background(Color.accentColor, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
        }
    }

    private func reportIssue() {
        if let onClose {
            onClose()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                IssueReportPresenter.shared.present()
            }
        } else {
            IssueReportPresenter.shared.present()
        }
    }
}

private struct ReleaseDetail: View {
    let release: ReleaseNote

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Version \(release.version)")
                    .font(.system(size: 17, weight: .bold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Text(release.product)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if release.isUnreleased {
                    Text("Unreleased")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                } else if let date = release.displayDate {
                    Text(date)
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(release.entries.enumerated()), id: \.offset) { _, entry in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        ReleaseTagPill(title: entry.tag.rawValue, color: entry.tag.color)
                            .fixedSize()
                            .frame(width: 72, alignment: .leading)

                        Circle()
                            .fill(entry.tag.color)
                            .frame(width: 6, height: 6)
                            .alignmentGuide(.firstTextBaseline) { d in d[.bottom] - 1 }

                        Text(entry.text)
                            .font(.system(size: 13))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}


struct ReleaseTagPill: View {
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

extension ReleaseNote.Tag {
    var color: Color {
        switch self {
        case .new:
            return .green
        case .update:
            return .purple
        case .bugFix:
            return Color(red: 0.98, green: 0.76, blue: 0.18)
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
