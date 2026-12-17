import SwiftUI
import AppKit

struct CreditsView: View {
    @ObservedObject private var sparkleUpdater = SparkleUpdaterService.shared
    @State private var copiedCreatorCode = false

    static let creatorCode = "ISACUCHO"

    static let credits: [(name: String, role: String)] = [
        ("isacucho", "Main Developer"),
        ("rt2746 & Inventor", "FnMacTweak"),
        ("itsalexito", "Bypass"),
        ("JustPatrox", "FnMacInstaller"),
        ("VictorWads", "External drive support"),
        ("f1shy-dev", "fort-dl"),
        ("Altermine", "Update Assistant"),
        ("Jasonsika", "App icon")
    ]

    static let links: [(title: String, systemImage: String, url: String)] = [
        ("Discord", "bubble.left.and.bubble.right", "https://discord.gg/nfEBGJBfHD"),
        ("GitHub", "chevron.left.forwardslash.chevron.right", "https://github.com/isacucho/FnMacAssistant"),
        ("Guide", "book", "https://github.com/isacucho/FnMacAssistant#readme")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Credits")
                    .font(.headline)
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    ForEach(Array(Self.credits.enumerated()), id: \.offset) { _, credit in
                        GridRow {
                            Text(credit.name)
                                .font(.callout.weight(.semibold))
                            Text(credit.role)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Label("Support Development", systemImage: "heart.fill")
                    .font(.headline)
                    .symbolRenderingMode(.multicolor)
                Text("If you appreciate FnMacAssistant, consider supporting continued development by using the creator code in the Item Shop or the Epic Games Store.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text(Self.creatorCode)
                        .font(.system(.callout, design: .monospaced).weight(.bold))
                        .textSelection(.enabled)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.green.opacity(0.14), in: Capsule())
                    Button(copiedCreatorCode ? "Copied" : "Copy", systemImage: copiedCreatorCode ? "checkmark" : "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Self.creatorCode, forType: .string)
                        copiedCreatorCode = true
                    }
                    .controlSize(.small)
                }
            }

            Divider()

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8, alignment: .leading)],
                      alignment: .leading, spacing: 8) {
                ForEach(Self.links, id: \.title) { link in
                    if let url = URL(string: link.url) {
                        Link(destination: url) {
                            Label(link.title, systemImage: link.systemImage)
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(20)
        .frame(minWidth: 320, idealWidth: 380, maxWidth: 440)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text("FnMacAssistant")
                    .font(.title3.weight(.semibold))
                Text("Version \(sparkleUpdater.currentVersion)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
