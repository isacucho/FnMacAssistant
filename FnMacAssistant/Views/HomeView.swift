import SwiftUI
import AppKit
import Combine

struct HomeView: View {
    @Binding var selection: SidebarSection
    @ObservedObject private var setup = V3SetupModel.shared
    @ObservedObject private var installer = InstallerService.shared
    @ObservedObject private var banner = RemoteBanner.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var installation: V3Sideloading.Installation?
    @State private var copiedCreatorCode = false

    private let creditColumns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    private enum HeroAction {
        case working(String, Double?)
        case install
        case update(String)
        case play
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    heroSection(height: min(max(280, proxy.size.height * 0.42), 440))
                    statusRow
                    helpRow
                    communitySection
                }
                .frame(maxWidth: 960)
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .top)
            }
        }
        .task {
            refreshInstallation()
            await banner.refresh()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshInstallation() }
        }
        .onChange(of: setup.installationTask == nil) { _, finished in
            if finished { refreshInstallation() }
        }
        .alert("Fortnite Couldn’t Be Opened", isPresented: Binding(
            get: { installer.lastError != nil },
            set: { if !$0 { installer.lastError = nil } }
        )) {
            Button("OK", role: .cancel) { installer.lastError = nil }
        } message: {
            Text(installer.lastError ?? "")
        }
    }

    private func refreshInstallation() {
        installation = V3Sideloading.installed()
        installer.refreshInstallState()
        setup.reconcileInstalledMethod()
    }

    private var availableUpdate: String? {
        guard let installed = installation?.version, let latest = setup.publicVersion,
              AppReleaseChecker.compareVersions(installed, latest) == .orderedAscending else { return nil }
        return latest
    }

    private var heroAction: HeroAction {
        if setup.installationTask != nil {
            return .working(setup.installationStatus ?? "Working…", setup.installationProgress)
        }
        guard installation != nil else { return .install }
        if let latest = availableUpdate { return .update(latest) }
        return .play
    }

    private var heroSubtitle: String {
        guard let installation else {
            return setup.completed
                ? "Fortnite isn’t installed yet. Install it from the Dashboard."
                : "Play Fortnite on your Apple silicon Mac. Finish setup in the Dashboard to install it."
        }
        if let latest = availableUpdate {
            return "Version \(installation.version) installed · \(latest) is available on the App Store"
        }
        return "Version \(installation.version) · Ready to play"
    }

    private func heroSection(height: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let image = banner.image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    LinearGradient(colors: [Color.accentColor.opacity(0.85), .purple.opacity(0.75), .black.opacity(0.9)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .clipped()

            LinearGradient(colors: [.black.opacity(0.85), .black.opacity(0.35), .clear],
                           startPoint: .bottom, endPoint: .top)
            LinearGradient(colors: [.black.opacity(0.75), .black.opacity(0.2), .clear],
                           startPoint: .leading, endPoint: .trailing)

            VStack(alignment: .leading, spacing: 12) {
                Text("FORTNITE")
                    .font(.system(size: 44, weight: .heavy))
                    .tracking(1.5)
                    .foregroundStyle(.white)

                Text(heroSubtitle)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))

                HStack(spacing: 10) {
                    heroButton
                    if case .update = heroAction {
                        secondaryButton("Play", systemImage: "play.fill", action: play)
                    }
                    if installation != nil {
                        secondaryButton("Show in Finder", systemImage: "folder", action: reveal)
                    }
                }
                .padding(.top, 4)

                Button {
                    selection = .dashboard
                } label: {
                    Text("Open Dashboard")
                        .font(.system(size: 12, weight: .semibold))
                        .underline()
                        .foregroundStyle(.white.opacity(0.85))
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the Dashboard with versions, tweaks and the installation method")
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.1))
        )
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var heroButton: some View {
        switch heroAction {
        case .working(let status, let progress):
            HStack(spacing: 10) {
                primaryButton(progress.map { "\(status) \(Int(($0 * 100).rounded()))%" } ?? status,
                              systemImage: "hourglass", enabled: false) {}
                secondaryButton("View Progress", systemImage: "square.stack.3d.up.fill") { selection = .dashboard }
            }
        case .install:
            primaryButton(setup.completed ? "Install Fortnite" : "Set Up and Install",
                          systemImage: "square.and.arrow.down.on.square.fill") {
                selection = .dashboard
            }
        case .update(let latest):
            primaryButton("Update to \(latest)", systemImage: "arrow.down.circle.fill") {
                selection = .dashboard
            }
        case .play:
            primaryButton("Play", systemImage: "play.fill", action: play)
        }
    }

    private func play() {
        if installer.installKind.appURL != nil {
            SystemIntegration.shared.playFortnite()
        } else if let url = installation?.url {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func reveal() {
        guard let url = installation?.url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func primaryButton(_ title: String, systemImage: String, enabled: Bool = true,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .lineLimit(1)
                .frame(minWidth: 150)
        }
        .prominentActionButton(large: true)
        .disabled(!enabled)
    }

    private func secondaryButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 13, weight: .semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    private var statusRow: some View {
        HStack(alignment: .top, spacing: 14) {
            statusCard("Installed", icon: "internaldrive",
                       value: installation?.version ?? "Not installed",
                       detail: installation == nil ? "Install Fortnite from the Dashboard" : setup.installedMethodLabel)
            statusCard("App Store", icon: "arrow.down.circle",
                       value: setup.publicVersion ?? (setup.checkingRelease ? "Checking…" : "Unknown"),
                       detail: setup.releaseStatus ?? (availableUpdate != nil ? "Update available" : "Latest version available"))
            statusCard("Setup", icon: setup.completed ? "checkmark.seal" : "exclamationmark.triangle",
                       value: setup.completed ? "Ready" : "Incomplete",
                       detail: setup.setupStatusSummary)
        }
    }

    private func statusCard(_ title: String, icon: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var helpRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "lifepreserver")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text("Stuck? Most problems are covered in the FAQ.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Spacer()
            Button("Open FAQ") { selection = .faq }
                .buttonStyle(.bordered)
            Button("Open Dashboard") { selection = .dashboard }
                .buttonStyle(.bordered)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var communitySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Community and Credits")
                    .font(.title3.weight(.semibold))
                Spacer()
                ForEach(CreditsView.links, id: \.title) { link in
                    if let url = URL(string: link.url) {
                        Link(destination: url) {
                            Label(link.title, systemImage: link.systemImage)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }

            LazyVGrid(columns: creditColumns, alignment: .leading, spacing: 10) {
                ForEach(Array(CreditsView.credits.enumerated()), id: \.offset) { _, credit in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(credit.name)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        Text(credit.role)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityElement(children: .combine)
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "heart.fill")
                    .foregroundStyle(.green)
                Text("Support development with the creator code")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(CreditsView.creatorCode)
                    .font(.system(.callout, design: .monospaced).weight(.bold))
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(Color.green.opacity(0.14), in: Capsule())
                Button(copiedCreatorCode ? "Copied" : "Copy", systemImage: copiedCreatorCode ? "checkmark" : "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(CreditsView.creatorCode, forType: .string)
                    copiedCreatorCode = true
                }
                .controlSize(.small)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct BannerManifest: Decodable {
    let url: String
}

@MainActor
final class RemoteBanner: ObservableObject {
    static let shared = RemoteBanner()

    static let manifestURL = URL(string: "https://isacucho.github.io/FnMacAssistant/banner.json")!

    @Published private(set) var image: NSImage?

    private let cacheURL: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("FnMacAssistant/banner.jpg")
    }()

    private init() {
        if let data = try? Data(contentsOf: cacheURL) {
            image = NSImage(data: data)
        }
    }

    func refresh() async {
        guard let (manifestData, _) = try? await URLSession.shared.data(from: Self.manifestURL),
              let manifest = try? JSONDecoder().decode(BannerManifest.self, from: manifestData),
              let imageURL = URL(string: manifest.url), imageURL.scheme == "https",
              let (imageData, _) = try? await URLSession.shared.data(from: imageURL),
              let loaded = NSImage(data: imageData) else { return }

        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? imageData.write(to: cacheURL, options: .atomic)
        image = loaded
    }
}
