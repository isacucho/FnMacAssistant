import SwiftUI
import AppKit

struct AppCommands: Commands {
    @ObservedObject var sparkleUpdater: SparkleUpdaterService
    let openWindow: OpenWindowAction

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                sparkleUpdater.checkForUpdates()
            }
            .disabled(!sparkleUpdater.canCheckForUpdates)
        }

        CommandGroup(replacing: .newItem) {
            InstallFromFileCommand()
        }

        CommandGroup(after: .toolbar) {
            Button("Show Console") { openWindow(id: "tool-console") }
                .keyboardShortcut("l", modifiers: [.command, .option])
            Button("Release Notes") { ReleaseNotesPresenter.shared.present() }
            Divider()
        }

        CommandMenu("Go") {
            ForEach(Array(SidebarSection.tabs.enumerated()), id: \.element) { index, section in
                Button(section.tabTitle) { AppRouter.shared.show(section) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
            Divider()
            Button("FAQ") { AppRouter.shared.show(.faq) }
                .keyboardShortcut("/", modifiers: [.command, .shift])
        }

        CommandMenu("Fortnite") {
            FortniteCommands()
        }

        CommandGroup(replacing: .help) {
            Button("FnMacAssistant FAQ") { AppRouter.shared.show(.faq) }
                .keyboardShortcut("?", modifiers: .command)
            Button("Report an Issue…") { IssueReportPresenter.shared.present() }
            Divider()
            Link("Discord Community", destination: URL(string: "https://discord.gg/nfEBGJBfHD")!)
            Link("FnMacAssistant on GitHub", destination: URL(string: "https://github.com/isacucho/FnMacAssistant")!)
        }
    }
}

private struct InstallFromFileCommand: View {
    @ObservedObject private var setup = V3SetupModel.shared

    var body: some View {
        Button("Install IPA from File…") {
            AppRouter.shared.chooseIPA()
        }
        .keyboardShortcut("o", modifiers: .command)
        .disabled(setup.installationTask != nil)
    }
}

private struct FortniteCommands: View {
    @ObservedObject private var controller = V3InstallController.shared

    var body: some View {
        let installed = controller.installation != nil || SystemIntegration.shared.installedAppURL != nil
        Button("Play Fortnite") { SystemIntegration.shared.playFortnite() }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(!installed)
        Button("Show Fortnite in Finder") { SystemIntegration.shared.revealFortnite() }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!installed)
        Divider()
        Button("Home") { AppRouter.shared.show(.home) }
        Button("Dashboard") { AppRouter.shared.show(.dashboard) }
    }
}

struct IPADropHighlight: View {
    let title: String

    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.accentColor.opacity(0.08))
            )
            .overlay {
                Label(title, systemImage: "square.and.arrow.down.on.square")
                    .font(.title3.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
            }
            .padding(8)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .transition(.opacity)
    }
}
