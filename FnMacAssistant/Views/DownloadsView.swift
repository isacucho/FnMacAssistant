//
//  DownloadsView.swift
//  FnMacAssistant
//
//  Created by Isacucho on 06/11/25.
//

import SwiftUI
import AppKit
import Foundation

extension IPAEntry {
    var versionTitle: String {
        gameVersion.map { "Fortnite \($0)" } ?? displayName
    }

    var variant: String {
        let lower = name.lowercased()
        if lower.contains("tweak") { return "Tweak" }
        if lower.contains("clean") { return "Clean" }
        var suffix = String(name.dropLast(4))
        if let range = suffix.range(of: "[0-9]+(?:\\.[0-9]+)+", options: .regularExpression) {
            suffix = String(suffix[range.upperBound...])
        } else {
            return "Regular"
        }
        let label = suffix.trimmingCharacters(in: CharacterSet(charactersIn: "_-+. "))
            .replacingOccurrences(of: "_", with: " ")
        return label.isEmpty ? "Regular" : label
    }

    var variantDetail: String? {
        switch variant {
        case "Tweak":
            return "Includes FnMacTweak: pointer lock with Left Option, 120 FPS option, graphics presets and the P options menu."
        case "Clean":
            return "The decrypted IPA with no changes. Useful for debugging; it may show black bars."
        case "Regular":
            return "Includes the macOS fullscreen patch and removes the device restriction."
        default:
            return nil
        }
    }
}

extension InstallerService {
    static let selectedVersionKey = "selectedFortniteIPA"

    var recommendedEntry: IPAEntry? {
        catalog.first(where: { isTested($0) }) ?? catalog.first
    }

    func selectedEntry(named name: String) -> IPAEntry? {
        catalog.first(where: { $0.name == name }) ?? recommendedEntry
    }

    func isInstalled(_ entry: IPAEntry) -> Bool {
        guard installKind.appURL != nil, let version = entry.gameVersion, let installedVersion else { return false }
        return version == installedVersion
    }

    func isNewer(_ entry: IPAEntry) -> Bool {
        guard let version = entry.gameVersion, let installedVersion else { return false }
        return version.compare(installedVersion, options: .numeric) == .orderedDescending
    }
}

extension DownloadManager {
    func downloadedFile(for entry: IPAEntry) -> URL? {
        downloadedFile(named: entry.name) ?? downloadedFile(named: entry.downloadURL.lastPathComponent)
    }
}

@MainActor
enum IPADownloadRequest {
    enum Outcome {
        case started
        case needsReplaceConfirmation
        case failed(String)
    }

    static func start(_ entry: IPAEntry, manager: DownloadManager = .shared, replacing: Bool = false) async -> Outcome {
        if manager.requiresDownloadFolderReauthorization {
            return .failed("Choose your download folder again in Settings so FnMacAssistant can save the IPA there.")
        }
        if let required = await remoteSize(of: entry.downloadURL), required > 0,
           let available = manager.availableDiskSpaceBytes() {
            let needed = Int64(ceil(Double(required) * 1.05))
            if needed > available {
                return .failed("This version needs \(format(needed)) of free space, but only \(format(available)) is available. Free up some space and try again.")
            }
        }
        if manager.isActive && !replacing {
            return .needsReplaceConfirmation
        }
        if replacing {
            manager.cancelCurrentDownload()
        }
        manager.startDownload(from: entry.downloadURL, fileName: entry.name)
        return .started
    }

    private static func remoteSize(of url: URL) async -> Int64? {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.setValue("FnMacAssistant/2.0 (macOS)", forHTTPHeaderField: "User-Agent")
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              let length = http.value(forHTTPHeaderField: "Content-Length") else { return nil }
        return Int64(length)
    }

    private static func format(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .decimal
        return formatter.string(fromByteCount: bytes)
    }
}

struct DownloadsView: View {
    @ObservedObject var downloadManager = DownloadManager.shared
    @ObservedObject private var installer = InstallerService.shared
    @AppStorage(InstallerService.selectedVersionKey) private var selectedName = ""

    @State private var pendingReplace: IPAEntry?
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                content
                fileFooter
            }
            .padding(24)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            installer.refreshInstallState()
            installer.loadCatalog()
        }
        .alert("Replace the Current Download?", isPresented: Binding(
            get: { pendingReplace != nil },
            set: { if !$0 { pendingReplace = nil } }
        )) {
            Button("Replace Download", role: .destructive) {
                guard let entry = pendingReplace else { return }
                pendingReplace = nil
                Task { await request(entry, replacing: true) }
            }
            Button("Keep Current", role: .cancel) { pendingReplace = nil }
        } message: {
            Text("Only one download runs at a time. Starting this one cancels the download in progress.")
        }
        .alert("Download Not Started", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var headerSubtitle: String {
        if installer.installKind.appURL != nil, let version = installer.installedVersion {
            return "Installed: Fortnite \(version). Choose the exact version you want, then download and install it."
        }
        return "Choose the exact version you want, then download and install it."
    }

    private var selected: IPAEntry? {
        installer.selectedEntry(named: selectedName)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "shippingbox.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 40, height: 40)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text("Fortnite Versions")
                    .font(.title2.weight(.bold))
                Text(headerSubtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                installer.loadCatalog(force: true)
                installer.refreshTestedBuilds()
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .disabled(installer.isLoadingCatalog)
            .help("Reload the version list")
        }
    }

    @ViewBuilder
    private var content: some View {
        if installer.catalog.isEmpty {
            card {
                if installer.isLoadingCatalog {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Loading versions…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 80)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 26))
                            .foregroundStyle(.secondary)
                        Text(installer.catalogError == nil ? "No versions are available right now." : "The version list couldn’t be loaded.")
                            .font(.headline)
                        Text(installer.catalogError ?? "Check back later or ask on Discord.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Try Again") { installer.loadCatalog(force: true) }
                            .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity, minHeight: 120)
                }
            }
        } else {
            card {
                VStack(spacing: 0) {
                    ForEach(Array(installer.catalog.enumerated()), id: \.element.name) { index, entry in
                        if index > 0 { Divider().padding(.leading, 34) }
                        versionRow(entry)
                    }
                }
            }
            if let selected {
                detailCard(selected)
            }
        }
    }

    private func versionRow(_ entry: IPAEntry) -> some View {
        let isSelected = selected == entry
        return Button {
            selectedName = entry.name
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(entry.versionTitle)
                            .font(.system(size: 14, weight: .semibold))
                            .monospacedDigit()
                        Badge(text: entry.variant, color: .secondary)
                    }
                    Text(entry.name)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    if entry == installer.recommendedEntry {
                        Badge(text: "Recommended", color: .green)
                    } else if !installer.isTested(entry) {
                        Badge(text: "Untested", color: .orange)
                    }
                    if downloadManager.downloadedFile(for: entry) != nil {
                        Badge(text: "Downloaded", color: .purple)
                    }
                }
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.10) : .clear)
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint("Selects this version")
    }

    private func detailCard(_ entry: IPAEntry) -> some View {
        card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.versionTitle)
                        .font(.system(size: 18, weight: .bold))
                        .monospacedDigit()
                    Badge(text: entry.variant, color: .secondary)
                    Spacer()
                }

                if let detail = entry.variantDetail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                let notes = entry.description.trimmingCharacters(in: .whitespacesAndNewlines)
                if !notes.isEmpty {
                    ScrollView {
                        Text(attributed(notes))
                            .font(.system(size: 13))
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.trailing, 6)
                    }
                    .frame(maxHeight: 160)
                }

                if !installer.isTested(entry) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("This version hasn’t been tested with FnMacAssistant yet. It may not work.", systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.orange)
                        Toggle("Allow untested versions (experimental)", isOn: $installer.allowUntested)
                            .font(.callout)
                    }
                }

                HStack(spacing: 10) {
                    primaryAction(for: entry)
                    if let file = downloadManager.downloadedFile(for: entry) {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([file])
                        } label: {
                            Label("Show in Finder", systemImage: "folder")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                    Spacer()
                }
            }
        }
    }

    @ViewBuilder
    private func primaryAction(for entry: IPAEntry) -> some View {
        if let job = installer.job {
            actionButton(job.message, systemImage: "hourglass", enabled: false) {}
        } else if let active = downloadManager.activeItem(for: entry.downloadURL) {
            let percent = Int((active.progress * 100).rounded())
            actionButton(active.state == .paused ? "Resume · \(percent)%" : "Pause · \(percent)%",
                         systemImage: active.state == .paused ? "play.fill" : "pause.fill") {
                downloadManager.pauseOrResume(active)
            }
        } else if let file = downloadManager.downloadedFile(for: entry) {
            actionButton(installer.isInstalled(entry) ? "Reinstall" : "Install",
                         systemImage: "square.and.arrow.down.on.square.fill",
                         enabled: installer.canInstall && (installer.isTested(entry) || installer.allowUntested)) {
                installer.install(file: file)
            }
        } else {
            actionButton("Download", systemImage: "arrow.down.circle.fill") {
                Task { await request(entry, replacing: false) }
            }
        }
    }

    private func actionButton(_ title: String, systemImage: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 14, weight: .bold))
                .lineLimit(1)
                .frame(minWidth: 140)
        }
        .prominentActionButton(large: true)
        .disabled(!enabled)
    }

    private var fileFooter: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Already have an IPA?")
                    .font(.system(size: 13, weight: .semibold))
                if let path = downloadPathLabel {
                    Text("Downloads are saved to \(path). You can change this in Settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button {
                installer.chooseAndInstallIPA()
            } label: {
                Label("Install from File…", systemImage: "doc.badge.plus")
            }
            .buttonStyle(.bordered)
            .disabled(!installer.canInstall)
        }
        .padding(.horizontal, 4)
    }

    private func request(_ entry: IPAEntry, replacing: Bool) async {
        switch await IPADownloadRequest.start(entry, manager: downloadManager, replacing: replacing) {
        case .started:
            break
        case .needsReplaceConfirmation:
            pendingReplace = entry
        case .failed(let message):
            errorMessage = message
        }
    }

    private var downloadPathLabel: String? {
        guard let url = downloadManager.defaultDownloadFolder
                ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return nil }
        return url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private func attributed(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.white.opacity(0.08))
            )
    }
}

private struct Badge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }
}
