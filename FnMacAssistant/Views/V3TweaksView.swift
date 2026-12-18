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
