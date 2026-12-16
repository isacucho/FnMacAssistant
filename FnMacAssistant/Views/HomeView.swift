import SwiftUI
import AppKit
import Combine

struct HomeView: View {
    @Binding var selection: SidebarSection
    @ObservedObject private var setup = V3SetupModel.shared
    @ObservedObject private var installer = InstallerService.shared
    @ObservedObject private var banner = RemoteBanner.shared
    @ObservedObject private var controller = V3InstallController.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var copiedCreatorCode = false

    private let creditColumns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    private var installation: V3Sideloading.Installation? { controller.installation }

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
            banner.start()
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
        controller.refreshInstalledVersion()
        installer.refreshInstallState()
    }

    private var availableUpdate: String? {
        if case .updateAvailable(_, let latest) = controller.state { return latest }
        return nil
    }

    private var heroSubtitle: String {
        switch controller.state {
        case .busy(let status, _):
            return status
        case .notInstalled:
            if setup.method == nil {
                return "Play Fortnite on your Apple silicon Mac. Choose an installation method in Setup to install it."
            }
            if let reason = controller.installUnavailableReason { return reason }
            return "Fortnite isn’t installed yet. Install it with \(setup.method?.title ?? "your selected method")."
        case .updateAvailable(let installed, let latest):
            return "Version \(installed) installed · \(latest) is available on the App Store"
        case .ready(let version):
            return "Version \(version) · Ready to play"
        }
    }

    private func performInstall() {
        guard setup.method != nil, controller.canInstall else {
            selection = .dashboard
            return
        }
        controller.runPrimaryAction()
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
                    if case .updateAvailable = controller.state {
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
        switch controller.state {
        case .busy(let status, let progress):
            HStack(spacing: 10) {
                primaryButton(progress.map { "\(status) \(Int(($0 * 100).rounded()))%" } ?? status,
                              systemImage: "hourglass", enabled: false) {}
                secondaryButton("View Progress", systemImage: "square.stack.3d.up.fill") { selection = .dashboard }
            }
        case .notInstalled:
            primaryButton(setup.method == nil ? "Set Up and Install" : controller.installActionTitle,
                          systemImage: setup.method == .exportIPA ? "square.and.arrow.up" : "square.and.arrow.down.on.square.fill",
                          action: performInstall)
        case .updateAvailable(_, let latest):
            primaryButton("Update to \(latest)", systemImage: "arrow.down.circle.fill", action: performInstall)
        case .ready:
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
                       detail: installation == nil ? "Use Install above or the Dashboard" : setup.installedMethodLabel)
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
    private static let periodicInterval: TimeInterval = 3 * 3600
    private static let activationInterval: TimeInterval = 15 * 60

    private enum Key {
        static let manifestETag = "bannerManifestETag"
        static let manifestModified = "bannerManifestLastModified"
        static let imageURL = "bannerImageURL"
        static let imageETag = "bannerImageETag"
        static let imageModified = "bannerImageLastModified"
        static let lastCheck = "bannerLastCheck"
    }

    @Published private(set) var image: NSImage?

    private let defaults = UserDefaults.standard
    private var started = false
    private var refreshing = false
    private var periodicTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration)
    }()

    private let cacheURL: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("FnMacAssistant/banner.jpg")
    }()

    private init() {
        if let data = try? Data(contentsOf: cacheURL) {
            image = NSImage(data: data)
        }
    }

    func start() {
        guard !started else { return }
        started = true
        Task { await refresh(force: true) }
        periodicTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.periodicInterval))
                guard !Task.isCancelled else { return }
                await self?.refresh(force: true)
            }
        }
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in Task { await self?.refresh(force: false) } }
            .store(in: &cancellables)
        V3SetupModel.shared.$publicVersion
            .compactMap { $0 }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in Task { await self?.refresh(force: true) } }
            .store(in: &cancellables)
    }

    func refresh(force: Bool) async {
        guard !refreshing else { return }
        if !force, let last = defaults.object(forKey: Key.lastCheck) as? Date,
           Date().timeIntervalSince(last) < Self.activationInterval {
            return
        }
        refreshing = true
        defer { refreshing = false }

        var manifestRequest = URLRequest(url: Self.manifestURL)
        if image != nil, defaults.string(forKey: Key.imageURL) != nil {
            conditionalHeaders(&manifestRequest, etag: Key.manifestETag, modified: Key.manifestModified)
        }
        guard let (manifestData, manifestResponse) = try? await session.data(for: manifestRequest),
              let manifestHTTP = manifestResponse as? HTTPURLResponse else { return }
        defaults.set(Date(), forKey: Key.lastCheck)

        let imageURL: URL
        if manifestHTTP.statusCode == 304, let stored = defaults.string(forKey: Key.imageURL).flatMap(URL.init(string:)) {
            imageURL = stored
        } else {
            guard manifestHTTP.statusCode == 200,
                  let manifest = try? JSONDecoder().decode(BannerManifest.self, from: manifestData),
                  let url = URL(string: manifest.url), url.scheme == "https" else { return }
            store(manifestHTTP, etag: Key.manifestETag, modified: Key.manifestModified)
            imageURL = url
        }

        let sameImage = defaults.string(forKey: Key.imageURL) == imageURL.absoluteString && image != nil
        var imageRequest = URLRequest(url: imageURL)
        if sameImage {
            conditionalHeaders(&imageRequest, etag: Key.imageETag, modified: Key.imageModified)
        }
        guard let (imageData, imageResponse) = try? await session.data(for: imageRequest),
              let imageHTTP = imageResponse as? HTTPURLResponse else { return }
        if imageHTTP.statusCode == 304, sameImage { return }
        guard imageHTTP.statusCode == 200, let loaded = NSImage(data: imageData) else { return }

        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? imageData.write(to: cacheURL, options: .atomic)
        defaults.set(imageURL.absoluteString, forKey: Key.imageURL)
        store(imageHTTP, etag: Key.imageETag, modified: Key.imageModified)
        image = loaded
    }

    private func conditionalHeaders(_ request: inout URLRequest, etag: String, modified: String) {
        if let value = defaults.string(forKey: etag) {
            request.setValue(value, forHTTPHeaderField: "If-None-Match")
        }
        if let value = defaults.string(forKey: modified) {
            request.setValue(value, forHTTPHeaderField: "If-Modified-Since")
        }
    }

    private func store(_ response: HTTPURLResponse, etag: String, modified: String) {
        defaults.set(response.value(forHTTPHeaderField: "ETag"), forKey: etag)
        defaults.set(response.value(forHTTPHeaderField: "Last-Modified"), forKey: modified)
    }
}
