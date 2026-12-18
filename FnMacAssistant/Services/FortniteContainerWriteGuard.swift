//
//  FortniteContainerWriteGuard.swift
//  FnMacAssistant
//
//  Created by Isacucho on 20/02/26.
//

import Foundation
import AppKit

enum FortniteContainerWriteGuard {
    static func confirmCanModifyContainer(message: String? = nil) -> Bool {
        if Thread.isMainThread {
            return confirmCanModifyContainerOnMainThread(message: message)
        }

        var allowed = false
        DispatchQueue.main.sync {
            allowed = confirmCanModifyContainerOnMainThread(message: message)
        }
        return allowed
    }

    private static func confirmCanModifyContainerOnMainThread(message: String?) -> Bool {
        guard isFortniteRunning() else { return true }

        let alert = NSAlert()
        alert.messageText = "Fortnite Is Running"
        alert.informativeText = message ?? """
        FnMacAssistant needs to modify files inside Fortnite's container.
        Close Fortnite before continuing.
        """
        alert.addButton(withTitle: "Close Fortnite")
        alert.addButton(withTitle: "Cancel")

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return false }

        terminateFortnite()
        waitForFortniteToClose(timeout: 5)
        return !isFortniteRunning()
    }

    static func isFortniteRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains {
            ($0.bundleIdentifier?.contains("Fortnite") ?? false)
            || ($0.localizedName?.lowercased().contains("fortnite") ?? false)
        }
    }


    static func isMainFortniteAppRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains(where: isMainFortniteApplication(_:))
    }

    static func terminateFortnite() {
        let running = NSWorkspace.shared.runningApplications.filter {
            ($0.bundleIdentifier?.contains("Fortnite") ?? false)
            || ($0.localizedName?.lowercased().contains("fortnite") ?? false)
        }
        for app in running {
            _ = app.forceTerminate()
        }
    }

    static func terminateFortniteForUpdate() async -> Bool {
        let running = NSWorkspace.shared.runningApplications.filter(isUpdateHandoffTarget(_:))
        guard !running.isEmpty else { return true }
        running.forEach { _ = $0.terminate() }
        if await waitForTermination(of: running, timeout: .seconds(3)) { return true }
        running.filter { !$0.isTerminated }.forEach { _ = $0.forceTerminate() }
        return await waitForTermination(of: running, timeout: .seconds(5))
    }

    private static func isUpdateHandoffTarget(_ app: NSRunningApplication) -> Bool {
        if isMainFortniteApplication(app) { return true }
        let name = app.localizedName?.lowercased() ?? ""
        return name == "fortnite" || name.hasPrefix("fortniteclient")
    }

    private static func waitForTermination(of apps: [NSRunningApplication], timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while apps.contains(where: { !$0.isTerminated }) {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    private static func waitForFortniteToClose(timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while isFortniteRunning() && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }

    nonisolated private static func isMainFortniteApplication(_ app: NSRunningApplication) -> Bool {
        if let bundleIdentifier = app.bundleIdentifier?.lowercased() {
            if bundleIdentifier == "com.epicgames.fortnitegame" || bundleIdentifier == "com.epicgames.fortnite" {
                return true
            }
        }

        if let bundlePath = app.bundleURL?.path.lowercased(), bundlePath.hasSuffix("/fortnite.app") {
            return true
        }

        if let executableURL = app.executableURL {
            let executablePath = executableURL.path.lowercased()
            if executablePath.contains("/fortnite.app/") {
                return true
            }
            if executablePath.contains("/fortniteclient-ios-shipping.app/")
                || executableURL.lastPathComponent.lowercased() == "fortniteclient-ios-shipping" {
                return true
            }
        }

        return false
    }
}
