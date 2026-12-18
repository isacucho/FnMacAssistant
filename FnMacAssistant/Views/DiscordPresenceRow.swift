import SwiftUI

struct DiscordPresenceRow: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var locator = FortniteContainerLocator.shared
    @State private var enabled = false
    @State private var busy = false
    @State private var needsRepair = false
    @State private var confirming = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                BuiltInTweakLabel(
                    title: "Discord Rich Presence",
                    icon: "bubble.left.and.bubble.right",
                    detail: "Show your Fortnite activity on Discord. Changes apply immediately."
                )
                Spacer(minLength: 12)
                Toggle("Discord Rich Presence", isOn: Binding(get: { enabled }, set: { value in
                    if value { confirming = true } else { apply(false) }
                }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            if needsRepair {
                Text("The service needs to be reconnected to this app or container.")
                    .font(.callout)
                Button("Reconnect…") { confirming = true }
            }
            if let failure {
                Text(failure).font(.callout).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.primary.opacity(0.08))
                .allowsHitTesting(false)
        }
        .disabled(busy)
        .task(id: locator.cachedPath) { await refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
        .alert("Enable Discord Rich Presence?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Enable") { apply(true) }
        } message: {
            Text("FnMacAssistant will add a background service to your Mac. It wakes briefly when Fortnite’s logs change. While you play, it reads the log to share your activity with Discord. It exits when Fortnite closes.\n\nIt runs separately from the game. You don’t need to click Update Tweaks. Turn this switch off to remove the service.")
        }
    }

    private func refresh() async {
        do {
            let state = try await DiscordPresenceService.shared.state(container: locator.cachedPath)
            enabled = state.installed
            needsRepair = state.needsRepair
        } catch {
            failure = error.localizedDescription
        }
    }

    private func apply(_ value: Bool) {
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                if value {
                    try await DiscordPresenceService.shared.enable(container: locator.getContainerPath())
                } else {
                    try await DiscordPresenceService.shared.disable()
                }
            } catch {
                failure = error.localizedDescription
            }
            await refresh()
        }
    }
}
