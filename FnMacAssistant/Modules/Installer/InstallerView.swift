import SwiftUI
import AppKit

struct InstallerView: View {
    @Binding var selection: SidebarSection
    @ObservedObject private var installer = InstallerService.shared
    @State private var showRepairConfirm = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                banner
                toolShortcuts
                messages
                sourcesSection
                HStack(alignment: .top, spacing: 18) {
                    profileSection
                    dylibsSection
                }
                maintenanceSection
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            installer.refreshInstallState()
            installer.loadCatalog()
        }
        .alert("Replace Fortnite?", isPresented: Binding(
            get: { installer.pendingReplacement != nil },
            set: { if !$0 && installer.pendingReplacement != nil { installer.cancelReplacement() } }
        )) {
            Button("Replace") { installer.confirmReplacement() }
            Button("Cancel", role: .cancel) { installer.cancelReplacement() }
        } message: {
            Text("Fortnite is already installed at \(installer.pendingReplacement?.target.path ?? installer.targetApp.path). Replace this copy? Game downloads and preferences are kept. You may need to sign in again.")
        }
        .alert("Repair installed Fortnite?", isPresented: $showRepairConfirm) {
            Button("Repair") { installer.repairInstalled() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The base compatibility library is downloaded again, verified and re-signed. The previous application is kept as a backup. macOS may request keychain authorization after re-signing.")
        }
        .alert("Runtime update available", isPresented: Binding(
            get: { installer.pendingRuntimeCheck != nil },
            set: { if !$0 { installer.pendingRuntimeCheck = nil } }
        )) {
            Button("Update Runtime") { installer.applyRuntimeUpdate() }
            Button("Later", role: .cancel) { installer.pendingRuntimeCheck = nil }
        } message: {
            if let check = installer.pendingRuntimeCheck {
                Text("Update \(check.app.path) from \(check.version) to \(check.update?.manifest.version ?? "")? Quit Fortnite before installing. Game data and your current settings are kept, and the previous app is retained as a backup.")
            }
        }
    }

    private var banner: some View {
        ZStack(alignment: .bottomLeading) {
            BundledImage(name: "Hammer", ext: "jpg")
                .frame(height: 150)
                .clipped()
            LinearGradient(colors: [.black.opacity(0.75), .black.opacity(0.1)], startPoint: .bottom, endPoint: .top)
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Install")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundColor(.white)
                    Text(statusLine)
                        .font(.system(size: 13))
                        .foregroundColor(.white.opacity(0.85))
                        .lineLimit(2)
                }
                Spacer()
                HStack(spacing: 8) {
                    Button {
                        installer.chooseAndInstallIPA()
                    } label: {
                        Label("Install IPA…", systemImage: "square.and.arrow.down.on.square")
                    }
                    .prominentActionButton()
                    .disabled(!installer.canInstall)

                    if installer.installKind.appURL != nil {
                        Button("Show in Finder") { installer.revealInstalledApp() }
                            .buttonStyle(.bordered)
                    }
                }
            }
            .padding(18)
        }
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var statusLine: String {
        switch installer.installKind {
        case .none:
            return "Fortnite is not installed. Choose an IPA below to install Fortnite.app into Applications."
        case .installer(let url):
            return "\(installer.installKind.title) · Fortnite \(installer.installedVersion ?? "unknown") · runtime \(installer.installedRuntimeVersion ?? "unknown") · \(url.path)"
        case .sideload(let url):
            return "Sideloaded Fortnite found at \(url.path). Manage it in the Patch section."
        }
    }

    private var toolShortcuts: some View {
        HStack(spacing: 10) {
            Button {
                selection = .downloads
            } label: {
                Label("IPA Downloads", systemImage: "arrow.down.circle")
            }
            Button {
                selection = .patch
            } label: {
                Label("Patch", systemImage: "wrench.and.screwdriver")
            }
            Spacer()
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    @ViewBuilder
    private var messages: some View {
        if !installer.isTemplateAvailable {
            notice("The bundled Fortnite.app template is missing from this build. Rebuild FnMacAssistant with the FnMacInstaller sources next to it; see the README.", color: .red, icon: "exclamationmark.octagon.fill")
        }
        if installer.installKind.isSideloadAtTarget(installer.targetApp) {
            notice("A sideloaded Fortnite.app is in Applications. The installer will not replace it. Remove it first, or keep using the Patch section.", color: .orange, icon: "exclamationmark.triangle.fill")
        }
        if let error = installer.lastError {
            notice(error, color: .red, icon: "xmark.octagon.fill", dismiss: { installer.clearMessages() })
        }
        if let result = installer.lastResult {
            notice(result, color: .green, icon: "checkmark.circle.fill", dismiss: { installer.clearMessages() })
        }
    }

    private func notice(_ text: String, color: Color, icon: String, dismiss: (() -> Void)? = nil) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundColor(color)
            Text(text)
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer()
            if let dismiss {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
            }
        }
        .padding(12)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var sourcesSection: some View {
        V3Card(title: "IPA Sources", systemImage: "list.bullet.rectangle") {
            HStack {
                Text(installer.testedVersions.isEmpty ? "Tested versions: none loaded" : "Tested versions: \(installer.testedVersions.joined(separator: ", "))")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                Spacer()
                Button {
                    installer.loadCatalog(force: true)
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .disabled(installer.isLoadingCatalog)
            }

            if installer.isLoadingCatalog {
                ProgressView("Loading IPA list…")
                    .controlSize(.small)
            } else if let error = installer.catalogError {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundColor(.red)
            }

            ForEach(installer.catalog, id: \.name) { entry in
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 18))
                        .foregroundColor(.accentColor)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(entry.displayName)
                                .font(.system(size: 13, weight: .semibold))
                            if installer.isTested(entry) {
                                Badge(text: "Tested", color: .green)
                            } else {
                                Badge(text: "Untested", color: .orange)
                            }
                        }
                        if !entry.summary.isEmpty {
                            Text(entry.summary)
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer()
                    Button("Download & Install") {
                        installer.downloadAndInstall(entry)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!installer.canInstall || (!installer.isTested(entry) && !installer.allowUntested))
                }
                .padding(.vertical, 4)
                Divider()
            }

            Toggle("Allow untested Fortnite IPAs (experimental)", isOn: $installer.allowUntested)
                .toggleStyle(.switch)
            Text("Try newer or unrecognized Fortnite builds. Compatibility is not guaranteed. ARM64, encryption, platform and unique patch-location checks still apply.")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var profileSection: some View {
        V3Card(title: "Compatibility Profile", systemImage: "slider.horizontal.3") {
            StyledMenu(
                title: installer.selectedProfile.title,
                systemImage: "slider.horizontal.3",
                minWidth: 240,
                items: FnMacCompatibilityProfile.allCases.map { profile in
                    StyledMenuItem(
                        id: profile.title,
                        title: profile.title,
                        isSelected: installer.selectedProfile == profile
                    ) {
                        installer.selectedProfile = profile
                    }
                }
            )
            .fixedSize()
            Text(installer.selectedProfile.detail)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(installer.profileStatus)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Apply Profile") {
                installer.applyProfile()
            }
            .buttonStyle(.bordered)
            .disabled(installer.isBusy || installer.installKind.isSideload)
        }
    }

    private var dylibsSection: some View {
        V3Card(title: "Optional Dylibs", systemImage: "puzzlepiece.extension.fill") {
            Text("Optional dylibs are linked into the next IPA installation. Up to \(OptionalDylibs.maximumCount) ARM64 libraries.")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(installer.optionalDylibs) { dylib in
                HStack {
                    Text(dylib.name)
                        .font(.system(size: 12, design: .monospaced))
                        .lineLimit(1)
                    Spacer()
                    Text(dylib.sizeText)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    Button {
                        installer.removeOptionalDylib(dylib)
                    } label: {
                        Image(systemName: "minus.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.red)
                }
            }
            Button {
                installer.addOptionalDylibs()
            } label: {
                Label("Add Dylibs…", systemImage: "plus")
            }
            .buttonStyle(.bordered)
            .disabled(installer.isBusy || installer.optionalDylibs.count >= OptionalDylibs.maximumCount)
        }
    }

    private var maintenanceSection: some View {
        V3Card(title: "Maintenance", systemImage: "wrench.adjustable.fill") {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Repair installed Fortnite")
                        .font(.system(size: 13, weight: .semibold))
                    Text(installer.repairStatus.isEmpty ? "Downloads, verifies and re-signs the base compatibility library of an installer-made Fortnite.app." : installer.repairStatus)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Repair…") { showRepairConfirm = true }
                            .buttonStyle(.bordered)
                            .disabled(installer.isBusy || !installer.installKind.isInstaller || !installer.isTemplateAvailable)
                        if installer.backupURL != nil {
                            Button("Show Backup") { installer.revealBackup() }
                                .buttonStyle(.bordered)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Runtime updates")
                        .font(.system(size: 13, weight: .semibold))
                    Text(installer.runtimeStatus.isEmpty ? "Checks the signed compatibility runtime release for the installed Fortnite.app." : installer.runtimeStatus)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Check Runtime Updates") { installer.checkRuntimeUpdate() }
                        .buttonStyle(.bordered)
                        .disabled(installer.isBusy || !installer.installKind.isInstaller)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct V3Card<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage)
                .font(.headline)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.08))
        )
    }
}

struct Badge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundColor(color)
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
