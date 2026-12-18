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
    private let minimumWindowSize = CGSize(width: 760, height: 520)
    private let defaultWindowSize = CGSize(width: 1000, height: 700)

    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: minimumWindowSize.width, minHeight: minimumWindowSize.height)
        }
        .defaultSize(width: defaultWindowSize.width, height: defaultWindowSize.height)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            AppCommands(sparkleUpdater: sparkleUpdater, openWindow: openWindow)
        }

        Window("Console", id: "tool-console") {
            ToolConsoleView()
        }
        .defaultSize(width: 760, height: 390)
        .defaultLaunchBehavior(.suppressed)

        Settings {
            SettingsView()
                .frame(minWidth: 620, idealWidth: 680, minHeight: 480, idealHeight: 640)
        }
        .windowResizability(.contentMinSize)
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: string) else { return }
        V3InstallController.shared.handleUpdateHandoff(url)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        SystemIntegration.shared.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let play = NSMenuItem(title: "Play Fortnite", action: #selector(playFortnite), keyEquivalent: "")
        play.target = self
        play.isEnabled = SystemIntegration.shared.installedAppURL != nil
        menu.autoenablesItems = false
        menu.addItem(play)
        menu.addItem(.separator())
        for section in SidebarSection.tabs {
            let item = NSMenuItem(title: "Open \(section.tabTitle)", action: #selector(openSection(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = section.rawValue
            menu.addItem(item)
        }
        return menu
    }

    @objc private func playFortnite() {
        SystemIntegration.shared.playFortnite()
    }

    @objc private func openSection(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let section = SidebarSection(rawValue: raw) else { return }
        AppRouter.shared.show(section)
    }
}

private struct ProminentActionButtonModifier: ViewModifier {
    let large: Bool
    var tint: Color? = nil

    func body(content: Content) -> some View {
        content
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle)
            .controlSize(large ? .large : .regular)
            .tint(tint)
    }
}

extension View {
    func prominentActionButton(large: Bool = false, tint: Color? = nil) -> some View {
        modifier(ProminentActionButtonModifier(large: large, tint: tint))
    }
}
