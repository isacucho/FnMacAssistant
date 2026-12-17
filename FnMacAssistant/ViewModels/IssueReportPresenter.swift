import SwiftUI
import AppKit
import Combine

@MainActor
final class IssueReportPresenter: ObservableObject {
    static let shared = IssueReportPresenter()

    @Published var isPresented = false
    @Published private(set) var lastError: String?
    @Published private(set) var isCollecting = false
    @Published private(set) var result: IssueReport.Prepared?

    private init() {}

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain && $0.sheetParent == nil && $0.identifier?.rawValue != "tool-console" }) {
            window.makeKeyAndOrderFront(nil)
        }
        lastError = nil
        result = nil
        isPresented = true
    }

    func dismiss() {
        isPresented = false
        result = nil
    }

    func report(_ category: IssueReportCategory) {
        guard !isCollecting else { return }
        isCollecting = true
        lastError = nil
        result = nil
        Task {
            defer { isCollecting = false }
            do {
                let prepared = try await IssueReport.prepare(category)
                NSWorkspace.shared.activateFileViewerSelecting([prepared.fileURL])
                lastError = nil
                result = prepared
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    func openIssue() {
        guard let result else { return }
        NSWorkspace.shared.open(result.issueURL)
    }
}
