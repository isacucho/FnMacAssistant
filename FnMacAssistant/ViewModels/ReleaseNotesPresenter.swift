import SwiftUI
import AppKit
import Combine

@MainActor
final class ReleaseNotesPresenter: ObservableObject {
    static let shared = ReleaseNotesPresenter()

    @Published var isPresented = false

    private init() {}

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain && $0.sheetParent == nil && $0.identifier?.rawValue != "tool-console" }) {
            window.makeKeyAndOrderFront(nil)
        }
        isPresented = true
    }

    func dismiss() {
        isPresented = false
    }
}
