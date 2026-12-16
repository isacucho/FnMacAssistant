import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct V3DashboardView: View {
    @ObservedObject private var setup = V3SetupModel.shared
    @ObservedObject private var controller = V3InstallController.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingSetup = false
    @State private var setupStep: V3SetupView.Step?
    @ObservedObject private var tweaks = V3InstallController.shared.tweaks

    private let cardColumns = [GridItem(.adaptive(minimum: 240), spacing: 14, alignment: .top)]

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    dashboardHeader
                    LazyVGrid(columns: cardColumns, alignment: .leading, spacing: 14) {
                        versionCard("Installed", icon: "internaldrive", version: controller.installation?.version, fallback: "Fortnite not installed") {
                            if controller.installation != nil {
                                Text(setup.installedMethodLabel).font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        versionCard("App Store", icon: "arrow.down.circle",
                                    version: setup.publicVersion, fallback: "Availability unknown",
                                    checking: setup.checkingRelease,
                                    refresh: { Task { await setup.checkRelease() } }) {
                            if !setup.checkingRelease, let status = setup.releaseStatus {
                                Text(status).font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else if setup.publicVersion != nil {
                                Text("Latest version available").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }

                    installSummary

                    V3TweakSelectionView(model: tweaks, method: setup.method,
                                         updateInstalledTweaks: tweakUpdateAction)
                        .padding(18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                        .disabled(setup.installationTask != nil)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(proxy.size.width < 820 ? 16 : 24)
                .frame(maxWidth: .infinity)
            }
        }
        .sheet(isPresented: $showingSetup) { V3SetupView(model: setup, initialStep: setupStep) }
        .task {
            controller.refreshInstalledVersion()
            await controller.refreshPinnedVersion()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { controller.refreshInstalledVersion() }
        }
    }

    private var systemAccent: Color { Color(nsColor: .controlAccentColor) }

    private var dashboardHeader: some View {
        AdaptiveRow(spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(systemAccent)
                    .frame(width: 54, height: 54)
                    .background(systemAccent.opacity(0.14), in: RoundedRectangle(cornerRadius: 15))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Fortnite")
                        .font(.largeTitle.bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Label(stateBadge.0, systemImage: stateBadge.1)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(stateBadge.2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } trailing: {
            Button("Setup…", systemImage: "slider.horizontal.3") {
                setupStep = nil
                showingSetup = true
            }
            .disabled(setup.installationTask != nil)
        }
        .padding(18)
        .background {
            RoundedRectangle(cornerRadius: 18)
                .fill(LinearGradient(colors: [systemAccent.opacity(0.19), systemAccent.opacity(0.04)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        }
    }

    private var installSummary: some View {
        AdaptiveRow {
            VStack(alignment: .leading, spacing: 4) {
                Text("Installation method").font(.headline)
                Text(setup.method.map { "\($0.title). Install and update from Home. Change the method in Settings." }
                     ?? "Finish Setup to choose an installation method.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if setup.installationTask != nil {
                    if let progress = setup.installationProgress {
                        ProgressView(value: progress)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Text(setup.installationStatus ?? "Preparing…")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let status = controller.tweakAutoUpdateStatus {
                    Label(status, systemImage: "arrow.triangle.2.circlepath")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if controller.pendingSideloadTweakUpdate != nil, controller.isSideloadInstallation {
                        Button("Reinstall with Sidelight", systemImage: "arrow.down.app") {
                            controller.confirmSideloadTweakUpdate()
                        }
                        .help("Signs Fortnite again with Sidelight using the updated tweaks. Fortnite opens once to finish the patch.")
                    }
                }
            }
        } trailing: {
            Button("Open Home", systemImage: "house") { AppRouter.shared.show(.home) }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private func versionCard<Detail: View>(_ title: String, icon: String, version: String?, fallback: String,
                                           checking: Bool = false, refresh: (() -> Void)? = nil,
                                           @ViewBuilder detail: () -> Detail) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(title, systemImage: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if let refresh {
                    Button(action: refresh) {
                        ZStack {
                            if checking {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.callout.weight(.medium))
                            }
                        }
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .disabled(checking)
                    .accessibilityLabel(checking ? controller.releaseLoadingMessage : "Check Again")
                    .help(checking ? controller.releaseLoadingMessage : "Check Again")
                }
            }
            .frame(minHeight: 22)
            Text(version ?? fallback)
                .font(version == nil ? .headline : .title2.bold())
                .monospacedDigit()
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 26)
            detail()
        }
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var stateBadge: (String, String, Color) {
        switch controller.state {
        case .busy: ("Working", "hourglass", .orange)
        case .notInstalled: ("Not installed", "arrow.down.circle", .secondary)
        case .updateAvailable(_, let latest): ("Update \(latest) available", "arrow.triangle.2.circlepath", .orange)
        case .ready: ("Up to date", "checkmark.circle.fill", .green)
        }
    }

    private var tweakUpdateAction: (() -> Void)? {
        guard controller.canUpdateInstalledTweaks else { return nil }
        return { controller.updateInstalledTweaks() }
    }
}
