import SwiftUI
import AppKit
import Combine

struct HomeView: View {
    @Binding var selection: SidebarSection
    @ObservedObject private var setup = V3SetupModel.shared
    @ObservedObject private var installer = InstallerService.shared
    @ObservedObject private var banner = RemoteBanner.shared
    @ObservedObject private var controller = V3InstallController.shared
    @ObservedObject private var tweaks = V3InstallController.shared.tweaks
    @Environment(\.scenePhase) private var scenePhase
    @State private var copiedCreatorCode = false
    @State private var showingSetup = false
    @State private var setupStep: V3SetupView.Step?
    @State private var setupMethod: V3InstallMethod?
    @State private var dropTargeted = false

    private let creditColumns = [GridItem(.adaptive(minimum: 180), spacing: 10, alignment: .top)]
    private let statusColumns = [GridItem(.adaptive(minimum: 210), spacing: 14, alignment: .top)]

    private var installation: V3Sideloading.Installation? { controller.installation }

    var body: some View {
        GeometryReader { proxy in
            let padding: CGFloat = proxy.size.width < 820 ? 16 : 24
            let contentWidth = max(0, proxy.size.width - padding * 2)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    heroSection(minHeight: min(max(230, contentWidth * 0.36), 520))
                    LazyVGrid(columns: statusColumns, alignment: .leading, spacing: 14) {
                        statusCards
                    }
                    helpRow
                    communitySection
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(padding)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .top)
            }
        }
        .task {
            refreshInstallation()
            banner.start()
            await controller.refreshPinnedVersion()
            await setup.ensureIPAToolChecked()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshInstallation() }
        }
        .onChange(of: setup.installationTask == nil) { _, finished in
            if finished { refreshInstallation() }
        }
        .sheet(isPresented: $showingSetup, onDismiss: {
            setupStep = nil
            setupMethod = nil
            Task { await setup.refreshSetupStatus() }
        }) {
            V3SetupView(model: setup, initialStep: setupStep, initialMethod: setupMethod)
        }
        .sheet(isPresented: $controller.pendingTweakPrompt) {
            V3PostInstallTweaksSheet(model: tweaks, method: setup.method,
                                     canApplyToInstalledGame: controller.canUpdateInstalledTweaks,
                                     apply: controller.applyPostInstallTweaks)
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
        .alert("Fortnite Couldn’t Be Opened", isPresented: Binding(
            get: { installer.lastError != nil },
            set: { if !$0 { installer.lastError = nil } }
        )) {
            Button("OK", role: .cancel) { installer.lastError = nil }
        } message: {
            Text(installer.lastError ?? "")
        }
    }

    private var systemAccent: Color { Color(nsColor: .controlAccentColor) }

    private func refreshInstallation() {
        controller.refreshInstalledVersion()
        installer.refreshInstallState()
    }

    private func openSetup(_ step: V3SetupView.Step?, method: V3InstallMethod? = nil) {
        setupStep = step
        setupMethod = method
        showingSetup = true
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
                return "Play Fortnite on your Apple silicon Mac. Finish Setup to choose an installation method."
            }
            if let reason = controller.installUnavailableReason { return reason }
            return "Fortnite isn’t installed yet. Install it with \(setup.method?.title ?? "your selected method")."
        case .updateAvailable(let installed, let latest):
            return "Version \(installed) installed · \(latest) is available on the App Store"
        case .ready(let version):
            return "Version \(version) · Ready to play"
        }
    }

    private var installBlocked: Bool {
        setup.method != nil && (!controller.canInstall || controller.archiveBusy)
    }

    private func performInstall() {
        guard setup.method != nil else {
            openSetup(.method)
            return
        }
        guard controller.canInstall, !controller.archiveBusy, setup.installationTask == nil else { return }
        controller.runPrimaryAction()
    }

    private func heroSection(minHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("FORTNITE")
                .font(.system(size: 44, weight: .heavy))
                .tracking(1.5)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(.white)

            Text(heroSubtitle)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    heroButtons
                    heroTools
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) { heroButtons }
                    HStack(spacing: 10) { heroTools }
                }
                VStack(alignment: .leading, spacing: 10) {
                    heroButtons
                    HStack(spacing: 10) { heroTools }
                }
                VStack(alignment: .leading, spacing: 10) {
                    heroButtons
                    heroTools
                }
            }
            .padding(.top, 4)

            heroStatus

            Button {
                selection = .dashboard
            } label: {
                Text("Open Dashboard")
                    .font(.system(size: 12, weight: .semibold))
                    .underline()
                    .foregroundStyle(.white.opacity(0.85))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the Dashboard with versions and tweaks")
        }
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .bottomLeading)
        .background { heroBackground }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.1))
        )
        .environment(\.colorScheme, .dark)
    }

    private var heroBackground: some View {
        ZStack {
            GeometryReader { geometry in
                if let image = banner.image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                } else {
                    LinearGradient(colors: [Color.accentColor.opacity(0.85), .purple.opacity(0.75), .black.opacity(0.9)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            LinearGradient(colors: [.black.opacity(0.85), .black.opacity(0.35), .clear],
                           startPoint: .bottom, endPoint: .top)
            LinearGradient(colors: [.black.opacity(0.7), .black.opacity(0.15), .clear],
                           startPoint: .leading, endPoint: .trailing)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var heroButtons: some View {
        heroButton
        if case .updateAvailable = controller.state {
            secondaryButton("Play", systemImage: "play.fill", action: play)
        }
        if let title = cardActionTitle {
            secondaryButton(title, systemImage: setup.method == .exportIPA ? "square.and.arrow.up" : "arrow.clockwise",
                            action: performInstall)
                .disabled(installBlocked || setup.installationTask != nil)
                .help(setup.method.map { "\($0.title): \($0.detail). Change it in Settings." }
                      ?? "Open Setup to choose an installation method.")
        }
        if installation != nil {
            secondaryButton("Show in Finder", systemImage: "folder", action: reveal)
        }
    }

    @ViewBuilder
    private var heroButton: some View {
        switch controller.state {
        case .busy(let status, let progress):
            primaryButton(progress.map { "\(status) \(Int(($0 * 100).rounded()))%" } ?? status,
                          systemImage: "hourglass", enabled: false) {}
            secondaryButton("Cancel", systemImage: "xmark") { setup.installationTask?.cancel() }
        case .notInstalled:
            installMethodButton(setup.method == nil ? "Set Up and Install" : controller.installActionTitle,
                                systemImage: setup.method == .exportIPA ? "square.and.arrow.up" : "square.and.arrow.down.on.square.fill",
                                enabled: !installBlocked)
        case .updateAvailable(_, let latest):
            installMethodButton("Update to \(latest)", systemImage: "arrow.down.circle.fill",
                                enabled: !installBlocked)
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

    private func installMethodButton(_ title: String, systemImage: String, enabled: Bool,
                                     large: Bool = true) -> some View {
        Button(action: performInstall) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .lineLimit(1)
                .frame(minWidth: large ? 150 : nil)
        }
        .prominentActionButton(large: true, tint: large ? nil : systemAccent)
        .disabled(!enabled)
        .help(setup.method.map { "\($0.title): \($0.detail). Change it in Settings." }
              ?? "Open Setup to choose an installation method.")
        .fixedSize()
    }

    private func secondaryButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    private var ipaSourceMenu: some View {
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
            Label(sourceTitle, systemImage: "shippingbox")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 220, alignment: .leading)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .controlSize(.large)
        .fixedSize()
        .help(sourceDetail)
        .accessibilityLabel("IPA source: \(sourceTitle)")
        .disabled(controller.archiveBusy || setup.installationTask != nil)
    }

    private var setupButton: some View {
        Button { openSetup(nil) } label: {
            Label("Setup…", systemImage: "slider.horizontal.3")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .fixedSize()
        .disabled(setup.installationTask != nil)
    }

    @ViewBuilder
    private var heroTools: some View {
        ipaSourceMenu
        setupButton
    }

    @ViewBuilder
    private var heroStatus: some View {
        if setup.installationTask != nil {
            if let progress = setup.installationProgress {
                ProgressView(value: progress)
                    .tint(.white)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(.white)
            }
        } else {
            let message = controller.message ?? setup.installationStatus
            let reason = setup.method != nil ? controller.installUnavailableReason : nil
            let showsReason = reason != nil && reason != message && reason != heroSubtitle
            let showsUnfairPlay = controller.needsUnfairPlaySetup && setup.enrollmentPresence != .found
            if message != nil || showsReason || showsUnfairPlay {
                VStack(alignment: .leading, spacing: 8) {
                    if let message {
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.85))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if showsUnfairPlay {
                        Button("Finish UnfairPlay Setup…", systemImage: "lock.shield") { openSetup(.compatibility) }
                            .buttonStyle(.bordered)
                    }
                    if showsReason, let reason {
                        if (setup.checkingRelease && reason == controller.releaseLoadingMessage)
                            || reason == controller.ipaToolLoadingMessage {
                            ProgressView(reason).controlSize(.small)
                        } else {
                            AdaptiveRow {
                                Label(reason, systemImage: "info.circle")
                                    .font(.callout)
                                    .foregroundStyle(.white.opacity(0.85))
                                    .fixedSize(horizontal: false, vertical: true)
                            } trailing: {
                                if setup.publicVersion == nil, setup.ipaToolSignedIn, !setup.checkingRelease {
                                    Button("Check Again") { Task { await setup.checkRelease() } }
                                        .buttonStyle(.bordered)
                                }
                            }
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private var cardActionTitle: String? {
        guard case .ready = controller.state else { return nil }
        if setup.method == nil { return "Set Up and Reinstall" }
        return setup.method == .exportIPA ? "Export IPA…" : "Reinstall"
    }

    private var sourceTitle: String {
        if let source = controller.source { return "\(source.url.lastPathComponent) · \(source.metadata.version)" }
        return "App Store · \(setup.publicVersion ?? "Latest")"
    }

    private var sourceDetail: String {
        if controller.source != nil { return "Installs the IPA you chose." }
        if setup.method == .sideloading {
            return "Downloads the latest version with IPATool. Save an IPA to reinstall the same version when signing expires."
        }
        return "Downloads the latest version with IPATool. You can also drop an IPA here."
    }

    @ViewBuilder
    private var statusCards: some View {
        statusCard("Installed", icon: "internaldrive",
                   value: installation?.version ?? "Not installed",
                   detail: installation == nil ? "Use the Install button above" : setup.installedMethodLabel)
        statusCard("App Store", icon: "arrow.down.circle",
                   value: setup.publicVersion ?? (setup.checkingRelease ? "Checking…" : "Unknown"),
                   detail: setup.releaseStatus ?? (availableUpdate != nil ? "Update available" : "Latest version available"))
        statusCard("Setup", icon: setup.completed ? "checkmark.seal" : "exclamationmark.triangle",
                   value: setup.completed ? "Ready" : "Incomplete",
                   detail: setup.setupStatusSummary)
    }

    private func statusCard(_ title: String, icon: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var helpRow: some View {
        AdaptiveRow {
            HStack(spacing: 10) {
                Image(systemName: "lifepreserver")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("Stuck? Most problems are covered in the FAQ.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } trailing: {
            HStack(spacing: 10) {
                Button("Open FAQ") { selection = .faq }
                    .buttonStyle(.bordered)
                Button("Open Dashboard") { selection = .dashboard }
                    .buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private var communityLinks: some View {
        ForEach(CreditsView.links, id: \.title) { link in
            if let url = URL(string: link.url) {
                Link(destination: url) {
                    Label(link.title, systemImage: link.systemImage)
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var communitySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            AdaptiveRow {
                Text("Community and Credits")
                    .font(.title3.weight(.semibold))
            } trailing: {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { communityLinks }
                    VStack(alignment: .leading, spacing: 8) { communityLinks }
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
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityElement(children: .combine)
                }
            }

            AdaptiveRow(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "heart.fill")
                        .foregroundStyle(.green)
                    Text("Support development with the creator code")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } trailing: {
                HStack(spacing: 8) {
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
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct AdaptiveRow<Leading: View, Trailing: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: spacing) {
                leading()
                Spacer(minLength: spacing)
                trailing()
            }
            VStack(alignment: .leading, spacing: spacing) {
                leading()
                trailing()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BannerNews: Decodable {
    struct Payload: Decodable {
        struct Motd: Decodable {
            let image: String?
        }
        let hash: String?
        let motds: [Motd]?
    }
    let data: Payload?
}

@MainActor
final class RemoteBanner: ObservableObject {
    static let shared = RemoteBanner()

    static let manifestURL = URL(string: "https://fortnite-api.com/v2/news/br")!
    private static let periodicInterval: TimeInterval = 3 * 3600
    private static let activationInterval: TimeInterval = 15 * 60

    private enum Key {
        static let manifestETag = "bannerManifestETag"
        static let manifestModified = "bannerManifestLastModified"
        static let newsHash = "bannerNewsHash"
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
        var newsHash: String?
        if manifestHTTP.statusCode == 304, let stored = defaults.string(forKey: Key.imageURL).flatMap(URL.init(string:)) {
            imageURL = stored
        } else {
            guard manifestHTTP.statusCode == 200,
                  let news = try? JSONDecoder().decode(BannerNews.self, from: manifestData),
                  let link = news.data?.motds?.first?.image,
                  let url = URL(string: link), url.scheme?.lowercased() == "https" else { return }
            store(manifestHTTP, etag: Key.manifestETag, modified: Key.manifestModified)
            imageURL = url
            newsHash = news.data?.hash
        }

        let sameImage = defaults.string(forKey: Key.imageURL) == imageURL.absoluteString && image != nil
        if sameImage, let newsHash, newsHash == defaults.string(forKey: Key.newsHash) { return }
        var imageRequest = URLRequest(url: imageURL)
        if sameImage {
            conditionalHeaders(&imageRequest, etag: Key.imageETag, modified: Key.imageModified)
        }
        guard let (imageData, imageResponse) = try? await session.data(for: imageRequest),
              let imageHTTP = imageResponse as? HTTPURLResponse else { return }
        if imageHTTP.statusCode == 304, sameImage {
            if let newsHash { defaults.set(newsHash, forKey: Key.newsHash) }
            return
        }
        guard imageHTTP.statusCode == 200, let loaded = NSImage(data: imageData) else { return }

        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? imageData.write(to: cacheURL, options: .atomic)
        defaults.set(imageURL.absoluteString, forKey: Key.imageURL)
        if let newsHash { defaults.set(newsHash, forKey: Key.newsHash) }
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
