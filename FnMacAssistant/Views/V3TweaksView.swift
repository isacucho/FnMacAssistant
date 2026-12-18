import SwiftUI

struct V3TweaksView: View {
    @ObservedObject private var setup = V3SetupModel.shared
    @ObservedObject private var controller = V3InstallController.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    V3TweakSelectionView(
                        model: controller.tweaks,
                        method: setup.method,
                        updateInstalledTweaks: tweakUpdateAction
                    )
                    DiscordPresenceRow()
                    if let method = setup.method {
                        CompatibilityTweaks(method: method).id(method)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .disabled(setup.installationTask != nil)
                .padding(proxy.size.width < 820 ? 16 : 24)
            }
        }
        .task { controller.refreshInstalledVersion() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { controller.refreshInstalledVersion() }
        }
    }

    private var tweakUpdateAction: (() -> Void)? {
        guard controller.canUpdateInstalledTweaks else { return nil }
        return { controller.updateInstalledTweaks() }
    }
}

private struct CompatibilityTweaks: View {
    let method: V3InstallMethod
    @AppStorage private var frame: Bool
    @AppStorage private var audio: Bool
    @State private var pendingDisable: DisableRequest?

    private struct DisableRequest: Identifiable {
        let id: String
        let value: Binding<Bool>
    }

    init(method: V3InstallMethod) {
        self.method = method
        _frame = AppStorage(wrappedValue: method == .directInstall, method.framePreferenceKey)
        _audio = AppStorage(wrappedValue: method == .directInstall, method.audioPreferenceKey)
    }

    private var instructions: String {
        switch method {
        case .directInstall: "Apply changes with Update Tweaks or on your next Direct Install."
        case .sideloading: "Experimental on macOS. Changes apply the next time you sideload Fortnite."
        case .exportIPA: "For macOS only. Leave both off when exporting for iPhone or iPad."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Built-in Compatibility").font(.headline)
                Spacer()
                Text(method.title).font(.caption).foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                row("FrameCompat", icon: "display", detail: "Adjust frame pacing, window resizing, and fullscreen transitions.", value: $frame)
                Divider().padding(.leading, 58)
                row("AudioCompat", icon: "speaker.wave.2", detail: "Adjust audio playback and in-game video compatibility.", value: $audio)
            }
            .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(.primary.opacity(0.08))
                    .allowsHitTesting(false)
            }
            Text(instructions).font(.caption).foregroundStyle(.secondary)
        }
        .alert(item: $pendingDisable) { request in
            Alert(
                title: Text("Disable \(request.id)?"),
                message: Text("Fortnite may not work properly without \(request.id). We recommend keeping it enabled for Direct Install."),
                primaryButton: .destructive(Text("Disable")) { request.value.wrappedValue = false },
                secondaryButton: .cancel()
            )
        }
    }

    private func row(_ title: String, icon: String, detail: String, value: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            BuiltInTweakLabel(title: title, icon: icon, detail: detail)
            Spacer(minLength: 12)
            Toggle(title, isOn: Binding(get: { value.wrappedValue }, set: { enabled in
                if method == .directInstall && !enabled {
                    pendingDisable = DisableRequest(id: title, value: value)
                } else {
                    value.wrappedValue = enabled
                }
            }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

struct BuiltInTweakLabel: View {
    let title: String
    let icon: String
    let detail: String
    @State private var showingDetail = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 32, height: 32)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Button {
                        showingDetail = true
                    } label: {
                        Image(systemName: "questionmark.circle")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("About \(title)")
                    .help("Show tweak description")
                    .popover(isPresented: $showingDetail, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(title).font(.headline)
                            Text(detail).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(width: 250, alignment: .leading)
                        .padding(14)
                    }
                }
                Text("JustPatrox").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
