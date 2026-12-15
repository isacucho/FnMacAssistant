//
//  FnMacAssistantApp.swift
//  FnMacAssistant
//
//  Created by Isacucho on 06/11/25.
//

import SwiftUI
import AppKit

@main
struct FnMacAssistantApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var sparkleUpdater = SparkleUpdaterService.shared
    @Environment(\.openWindow) private var openWindow
    private let windowSize = CGSize(width: 900, height: 510)

    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: windowSize.width, minHeight: windowSize.height)
        }
        .defaultSize(width: windowSize.width, height: windowSize.height)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)

        Window("Release Notes", id: "release-notes") {
            ReleasesView()
                .frame(minWidth: 720, minHeight: 480)
                .background(FloatingWindowConfigurator())
        }
        .defaultSize(width: 780, height: 540)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        .commands {
            CommandGroup(after: .toolbar) {
                Button("Show Console") { openWindow(id: "tool-console") }
                    .keyboardShortcut("l", modifiers: [.command, .option])
            }
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    sparkleUpdater.checkForUpdates()
                }
                .disabled(!sparkleUpdater.canCheckForUpdates)
            }
        }

        Window("Console", id: "tool-console") {
            ToolConsoleView()
        }
        .defaultSize(width: 760, height: 390)
        .defaultLaunchBehavior(.suppressed)
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

private struct LegacyProminentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let large: Bool
    var tint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundColor(.white.opacity(isEnabled ? 1 : 0.7))
            .padding(.horizontal, large ? 16 : 12)
            .padding(.vertical, large ? 10 : 8)
            .background(
                RoundedRectangle(cornerRadius: large ? 12 : 10, style: .continuous)
                    .fill(
                        (tint ?? Color.accentColor).opacity(
                            isEnabled
                            ? (configuration.isPressed ? 0.72 : 0.9)
                            : 0.35
                        )
                    )
            )
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct ProminentActionButtonModifier: ViewModifier {
    let large: Bool
    var tint: Color? = nil

    @ViewBuilder
    func body(content: Content) -> some View {
        content
            .buttonStyle(LegacyProminentButtonStyle(large: large, tint: tint))
    }
}

extension View {
    func prominentActionButton(large: Bool = false, tint: Color? = nil) -> some View {
        modifier(ProminentActionButtonModifier(large: large, tint: tint))
    }
}
