import SwiftUI
import AppKit

struct ToolConsoleButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Console", systemImage: "terminal") {
            openWindow(id: "tool-console")
        }
        .help("Show Console")
    }
}

struct ToolConsoleView: View {
    @ObservedObject private var console = ToolConsole.shared
    @State private var follow = true

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(console.entries) { entry in
                            Text(verbatim: entry.text)
                                .foregroundStyle(entry.failed ? Color.red : Color.primary)
                                .id(entry.id)
                        }
                    }
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(14)
                }
                .defaultScrollAnchor(.bottomLeading, for: .initialOffset)
                .onChange(of: console.entries.last?.id) { _, id in
                    if follow, let id { proxy.scrollTo(id, anchor: .bottomLeading) }
                }
                .onChange(of: follow) { _, enabled in
                    if enabled, let id = console.entries.last?.id { proxy.scrollTo(id, anchor: .bottomLeading) }
                }
                .overlay {
                    if console.entries.isEmpty {
                        ContentUnavailableView("Waiting for tools", systemImage: "terminal",
                            description: Text("Tool activity will appear here as it runs."))
                    }
                }
            }
            Divider()
            HStack {
                Text("Last 500 events · In memory only").foregroundStyle(.secondary)
                Spacer()
                Toggle("Follow output", isOn: $follow).toggleStyle(.checkbox)
            }
            .font(.callout)
            .padding(10)
        }
        .frame(minWidth: 480, minHeight: 250)
        .toolbar {
            Button("Copy All", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(console.entries.map(\.text).joined(separator: "\n"), forType: .string)
            }
            .disabled(console.entries.isEmpty)
            Button("Clear", systemImage: "trash") { console.clear() }
                .disabled(console.entries.isEmpty)
        }
    }
}
