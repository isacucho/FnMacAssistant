//
//  HomeView.swift
//  FnMacAssistant
//
//  Created by Isacucho on 03/02/26.
//

import SwiftUI
import AppKit
import Combine

struct HomeView: View {
    @Binding var selection: SidebarSection
    @ObservedObject private var installer = InstallerService.shared
    @ObservedObject private var downloadManager = DownloadManager.shared
    @ObservedObject private var patchManager = PatchManager.shared
    @ObservedObject private var banner = RemoteBanner.shared
    @AppStorage(InstallerService.selectedVersionKey) private var selectedName = ""
    @State private var pendingReplace: IPAEntry?
    @State private var downloadError: String?
    private let readmeURL = URL(string: "https://github.com/isacucho/FnMacAssistant#readme")
    private let creditColumns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)
    private let credits: [(name: String, role: String)] = [
        ("isacucho", "Main Developer"),
        ("rt2746 & Inventor", "FnMacTweak"),
        ("itsalexito", "Bypass"),
        ("JustPatrox", "FnMacInstaller"),
        ("VictorWads", "External drive support"),
        ("Jasonsika", "App icon")
    ]

    private enum HeroAction {
        case download(IPAEntry)
        case downloading(DownloadItem)
        case install(URL, IPAEntry?)
        case update(IPAEntry)
        case working(String)
        case patch
        case patching
        case play
        case loading
        case unavailable(String)
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    heroSection(height: min(max(300, proxy.size.height * 0.42), 460))
                    helpRow
                    supportSection
                    creditsSection
                }
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .topLeading)
            }
        }
        .onAppear {
            installer.refreshInstallState()
            installer.loadCatalog()
        }
        .onChange(of: patchManager.patchCompleted) { _, _ in
            installer.refreshInstallState()
        }
        .task {
            await banner.refresh()
        }
        .alert("Replace the Current Download?", isPresented: Binding(
            get: { pendingReplace != nil },
            set: { if !$0 { pendingReplace = nil } }
        )) {
            Button("Replace Download", role: .destructive) {
                guard let entry = pendingReplace else { return }
                pendingReplace = nil
                Task { await requestDownload(entry, replacing: true) }
            }
            Button("Keep Current", role: .cancel) { pendingReplace = nil }
        } message: {
            Text("Only one download runs at a time. Starting this one cancels the download in progress.")
        }
        .alert("Download Not Started", isPresented: Binding(
            get: { downloadError != nil },
            set: { if !$0 { downloadError = nil } }
        )) {
            Button("OK", role: .cancel) { downloadError = nil }
        } message: {
            Text(downloadError ?? "")
        }
    }

    private func requestDownload(_ entry: IPAEntry, replacing: Bool) async {
        switch await IPADownloadRequest.start(entry, manager: downloadManager, replacing: replacing) {
        case .started:
            break
        case .needsReplaceConfirmation:
            pendingReplace = entry
        case .failed(let message):
            downloadError = message
        }
    }

    private var heroAction: HeroAction {
        if let job = installer.job {
            return .working(job.message)
        }
        if let active = downloadManager.downloads.first(where: { $0.state == .downloading || $0.state == .paused }) {
            return .downloading(active)
        }
        switch installer.installKind {
        case .installer:
            if let entry = selectedEntry, installer.isNewer(entry) {
                if let file = downloadManager.downloadedFile(for: entry) {
                    return .install(file, entry)
                }
                return .update(entry)
            }
            return .play
        case .sideload:
            if patchManager.isPatching { return .patching }
            return patchManager.patchCompleted ? .play : .patch
        case .none:
            if let entry = selectedEntry {
                if let file = downloadManager.downloadedFile(for: entry) {
                    return .install(file, entry)
                }
                return .download(entry)
            }
            if let file = latestDownloadedIPA {
                return .install(file, nil)
            }
            if installer.isLoadingCatalog { return .loading }
            return .unavailable(installer.catalogError == nil ? "No versions available" : "Version list unavailable")
        }
    }

    private var selectedEntry: IPAEntry? {
        installer.selectedEntry(named: selectedName)
    }

    private var latestDownloadedIPA: URL? {
        guard let item = downloadManager.downloads.first(where: { $0.state == .finished }),
              let file = item.localFileURL, file.pathExtension.lowercased() == "ipa",
              FileManager.default.fileExists(atPath: file.path) else { return nil }
        return file
    }

    private var heroSubtitle: String {
        switch installer.installKind {
        case .none:
            return "Play Fortnite on your Apple silicon Mac. Pick a version, download it and install it in one click."
        case .installer:
            if let entry = selectedEntry, installer.isNewer(entry) {
                return "Version \(installer.installedVersion ?? "") installed · \(entry.versionTitle) is available"
            }
            return "Version \(installer.installedVersion ?? "") · Ready to play"
        case .sideload:
            return "Version \(installer.installedVersion ?? "") · Sideloaded copy"
        }
    }

    private func heroSection(height: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let image = banner.image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    BundledImage(name: "Launcher", ext: "jpg")
                }
            }
                .frame(height: height)
                .frame(maxWidth: .infinity)
                .clipped()

            LinearGradient(
                colors: [.black.opacity(0.85), .black.opacity(0.35), .clear],
                startPoint: .bottom,
                endPoint: .top
            )

            LinearGradient(
                colors: [.black.opacity(0.8), .black.opacity(0.2), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )

            VStack(alignment: .leading, spacing: 12) {
                Text("FORTNITE")
                    .font(.system(size: 44, weight: .heavy))
                    .tracking(1.5)
                    .foregroundColor(.white)

                Text(heroSubtitle)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white.opacity(0.85))

                HStack(spacing: 10) {
                    heroButton
                    if case .install(_, let entry) = heroAction, entry != nil, installer.installKind.appURL != nil {
                        secondaryButton("Play", systemImage: "play.fill") {
                            installer.launchFortnite()
                        }
                    }
                    if case .update = heroAction {
                        secondaryButton("Play", systemImage: "play.fill") {
                            installer.launchFortnite()
                        }
                    }
                    if let app = installer.installKind.appURL {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([app])
                        } label: {
                            Label("Show in Finder", systemImage: "folder")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                }
                .padding(.top, 4)

                if installer.installKind != .none || selectedEntry != nil {
                    Button {
                        selection = .downloads
                    } label: {
                        Text(versionLinkTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .underline()
                            .foregroundColor(.white.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the list of Fortnite versions")
                }
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.1))
        )
    }

    private var versionLinkTitle: String {
        if let entry = selectedEntry, installer.installKind == .none {
            return "\(entry.versionTitle) · \(entry.variant) · Choose another version"
        }
        return "Choose a different version"
    }

    @ViewBuilder
    private var heroButton: some View {
        switch heroAction {
        case .download(let entry):
            primaryButton("Download \(entry.gameVersion ?? "IPA")", systemImage: "arrow.down.circle.fill") {
                Task { await requestDownload(entry, replacing: false) }
            }
        case .downloading(let item):
            let percent = Int((item.progress * 100).rounded())
            primaryButton(item.state == .paused ? "Resume · \(percent)%" : "Pause · \(percent)%",
                          systemImage: item.state == .paused ? "play.fill" : "pause.fill") {
                downloadManager.pauseOrResume(item)
            }
        case .install(let file, let entry):
            primaryButton(installTitle(for: entry), systemImage: "square.and.arrow.down.on.square.fill", enabled: installer.canInstall) {
                installer.install(file: file)
            }
        case .update(let entry):
            primaryButton("Update to \(entry.gameVersion ?? "latest")", systemImage: "arrow.down.circle.fill") {
                Task { await requestDownload(entry, replacing: false) }
            }
        case .working(let message):
            primaryButton(message, systemImage: "hourglass", enabled: false) {}
        case .patch:
            primaryButton("Apply Patch", systemImage: "bolt.fill") {
                patchManager.startPatch()
            }
        case .patching:
            primaryButton("Patching…", systemImage: "bolt", enabled: false) {}
        case .play:
            primaryButton("Play", systemImage: "play.fill") {
                installer.launchFortnite()
            }
        case .loading:
            primaryButton("Loading versions…", systemImage: "hourglass", enabled: false) {}
        case .unavailable(let message):
            HStack(spacing: 10) {
                primaryButton(message, systemImage: "exclamationmark.circle", enabled: false) {}
                secondaryButton("Try Again", systemImage: "arrow.clockwise") {
                    installer.loadCatalog(force: true)
                }
            }
        }
    }

    private func installTitle(for entry: IPAEntry?) -> String {
        guard let version = entry?.gameVersion else { return "Install" }
        return installer.installKind.appURL == nil ? "Install \(version)" : "Update to \(version)"
    }

    private func primaryButton(_ title: String, systemImage: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 15, weight: .bold))
                .lineLimit(1)
                .frame(minWidth: 150)
        }
        .prominentActionButton(large: true, tint: .blue)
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
            if let readmeURL {
                Link("Full Guide", destination: readmeURL)
                    .font(.system(size: 13, weight: .medium))
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.08))
        )
    }

    private var creditsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Credits")
                .font(.title2.weight(.bold))

            LazyVGrid(columns: creditColumns, alignment: .leading, spacing: 10) {
                ForEach(Array(credits.enumerated()), id: \.offset) { _, credit in
                    discreteCreditCell(name: credit.name, role: credit.role)
                }
            }
        }
        .padding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func discreteCreditCell(name: String, role: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            Text(role)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.08))
        )
    }

    private var supportSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.green.opacity(0.16))
                        .frame(width: 24, height: 24)
                    Image(systemName: "heart.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.green)
                }

                Text("Support Development")
                    .font(.system(size: 18, weight: .semibold))
            }

            Text("If you appreciate FnMacAssistant, consider supporting continued development and support by using my creator code in the Item Shop or the Epic Games Store.")
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Text("Creator code")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.secondary)

                Text("ISACUCHO")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.green.opacity(0.14))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .stroke(Color.green.opacity(0.35), lineWidth: 1)
                    )
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.08))
        )
    }
}

struct BannerManifest: Decodable {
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
              let imageURL = URL(string: manifest.url),
              let (imageData, _) = try? await URLSession.shared.data(from: imageURL),
              let loaded = NSImage(data: imageData) else { return }

        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? imageData.write(to: cacheURL, options: .atomic)
        image = loaded
    }
}

struct BundledImage: View {
    let name: String
    let ext: String

    private static var cache: [String: NSImage] = [:]

    private var image: NSImage? {
        let key = name + "." + ext
        if let cached = Self.cache[key] { return cached }
        guard let url = Bundle.main.url(forResource: name, withExtension: ext),
              let loaded = NSImage(contentsOf: url) else { return nil }
        Self.cache[key] = loaded
        return loaded
    }

    var body: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            LinearGradient(colors: [.blue.opacity(0.7), .purple.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}
