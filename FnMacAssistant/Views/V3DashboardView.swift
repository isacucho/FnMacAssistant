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
    @State private var dropTargeted = false
    @ObservedObject private var tweaks = V3InstallController.shared.tweaks

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                dashboardHeader
                HStack(alignment: .top, spacing: 14) {
                    versionCard("Installed", icon: "internaldrive", version: controller.installation?.version, fallback: "Fortnite not installed") {
                        if controller.installation != nil {
                            Text(setup.installedMethodLabel).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    versionCard("App Store", icon: "arrow.down.circle",
                                version: setup.publicVersion, fallback: "Availability unknown",
                                checking: setup.checkingRelease,
                                refresh: { Task { await setup.checkRelease() } }) {
                        if !setup.checkingRelease, let status = setup.releaseStatus {
                            Text(status).font(.callout).foregroundStyle(.secondary)
                        } else if setup.publicVersion != nil {
                            Text("Latest version available").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }

                V3TweakSelectionView(model: tweaks, method: setup.method,
                                     updateInstalledTweaks: tweakUpdateAction)
                    .padding(18)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .disabled(setup.installationTask != nil)

                installCard
            }
            .frame(maxWidth: 860)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $showingSetup) { V3SetupView(model: setup, initialStep: setupStep) }
        .task {
            controller.refreshInstalledVersion()
            await controller.refreshPinnedVersion()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { controller.refreshInstalledVersion() }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !controller.archiveBusy, setup.installationTask == nil,
                  let url = urls.first(where: { $0.isFileURL && $0.pathExtension.lowercased() == "ipa" }) else { return false }
            controller.inspectIPA(url)
            return true
        } isTargeted: { dropTargeted = $0 }
        .onReceive(AppRouter.shared.$pendingIPA.compactMap { $0 }) { url in
            AppRouter.shared.pendingIPA = nil
            guard !controller.archiveBusy, setup.installationTask == nil else { return }
            controller.inspectIPA(url)
        }
        .onReceive(AppRouter.shared.$importIPARequested.filter { $0 }) { _ in
            AppRouter.shared.importIPARequested = false
            guard !controller.archiveBusy, setup.installationTask == nil else { return }
            DispatchQueue.main.async { controller.importIPA() }
        }
        .overlay {
            if dropTargeted {
                IPADropHighlight(title: "Drop to use this IPA")
            }
        }
    }

    private var systemAccent: Color { Color(nsColor: .controlAccentColor) }

    private var dashboardHeader: some View {
        HStack(spacing: 14) {
            Image(systemName: "gamecontroller.fill")
                .font(.system(size: 23, weight: .medium))
                .foregroundStyle(systemAccent)
                .frame(width: 54, height: 54)
                .background(systemAccent.opacity(0.14), in: RoundedRectangle(cornerRadius: 15))
            VStack(alignment: .leading, spacing: 4) {
                Text("Fortnite").font(.largeTitle.bold())
                Label(stateBadge.0, systemImage: stateBadge.1)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(stateBadge.2)
            }
            Spacer()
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
                .frame(minHeight: 26)
            detail()
        }
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var installCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Installation method").font(.headline)
                    Text(setup.method?.title ?? "Choose an installation method in Setup.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    if needsMethod {
                        setupStep = .method
                        showingSetup = true
                    } else {
                        controller.runPrimaryAction()
                    }
                } label: {
                    Group {
                        if needsMethod {
                            Label("Choose Method…", systemImage: "slider.horizontal.3")
                        } else {
                            Label(installButtonTitle,
                                  systemImage: setup.method == .exportIPA ? "square.and.arrow.up" : "arrow.down")
                        }
                    }
                        .font(.headline)
                        .frame(minWidth: 116)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(systemAccent)
                .disabled((!needsMethod && !controller.canInstall) || controller.archiveBusy || setup.installationTask != nil)
            }

            Divider()
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("IPA").font(.headline)
                    Text(sourceDetail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Menu {
                    Button {
                        controller.source = nil
                    } label: {
                        Label("Latest from the App Store\(setup.publicVersion.map { " (\($0))" } ?? "")",
                              systemImage: controller.source == nil ? "checkmark" : "bag")
                    }
                    if let pinnedVersion = controller.pinnedVersion {
                        Button(action: controller.useCachedIPA) {
                            Label("Saved IPA (\(pinnedVersion))", systemImage: "archivebox")
                        }
                    }
                    Button(action: controller.importIPA) {
                        Label("Choose IPA File…", systemImage: "doc.badge.plus")
                    }
                    if setup.method == .sideloading, controller.source != nil || setup.lastSideloadSource != nil {
                        Divider()
                        Button(action: controller.cacheIPA) {
                            Label("Save This IPA for Reinstalling", systemImage: "square.and.arrow.down")
                        }
                    }
                } label: {
                    Text(sourceTitle)
                        .lineLimit(1)
                        .frame(minWidth: 180, alignment: .leading)
                }
                .menuStyle(.button)
                .fixedSize()
                .accessibilityLabel("IPA source: \(sourceTitle)")
            }
            .disabled(controller.archiveBusy || setup.installationTask != nil)

            if setup.installationTask != nil {
                if let progress = setup.installationProgress {
                    ProgressView(value: progress)
                } else {
                    ProgressView()
                }
                HStack {
                    Text(setup.installationStatus ?? "Preparing…").font(.callout)
                    Spacer()
                    Button("Cancel") { setup.installationTask?.cancel() }
                }
            } else {
                if let message = controller.message ?? setup.installationStatus {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if controller.needsUnfairPlaySetup, setup.enrollmentPresence != .found {
                    Button("Finish UnfairPlay Setup…", systemImage: "lock.shield") {
                        setupStep = .compatibility
                        showingSetup = true
                    }
                }
                if setup.method != nil, let reason = controller.installUnavailableReason, reason != (controller.message ?? setup.installationStatus) {
                    if setup.checkingRelease && reason == controller.releaseLoadingMessage {
                        ProgressView(reason).controlSize(.small)
                    } else {
                        Label(reason, systemImage: "info.circle").font(.callout)
                    }
                }
            }
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var needsMethod: Bool { setup.method == nil }

    private var sourceTitle: String {
        if let source = controller.source { return "\(source.url.lastPathComponent) · \(source.metadata.version)" }
        return "App Store · \(setup.publicVersion ?? "Latest")"
    }

    private var sourceDetail: String {
        if controller.source != nil { return "Installs the IPA you chose." }
        if setup.method == .sideloading {
            return "Downloads the latest version with IPATool. Save an IPA to reinstall the same version when signing expires."
        }
        return "Downloads the latest version with IPATool."
    }

    private var installButtonTitle: String {
        if setup.method == .exportIPA { return "Export IPA…" }
        if case .updateAvailable(_, let latest) = controller.state { return "Update to \(latest)" }
        return "Install"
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
