//
//  DownloadsView.swift
//  FnMacAssistant
//
//  Created by Isacucho on 06/11/25.
//

import SwiftUI
import AppKit
import Foundation

struct DownloadsView: View {
    @ObservedObject var downloadManager = DownloadManager.shared
    @ObservedObject private var installerService = InstallerService.shared
    @ObservedObject private var fallGuysInstaller = FallGuysInstaller.shared
    @StateObject private var ipaFetcher = IPAFetcher.shared

    @State private var shownVersion: String? = nil
    @State private var showCancelPrompt = false
    private let ipaPickerWidth: CGFloat = 340
    @State private var showStorageAlert = false
    @State private var storageAlertMessage = ""
    @State private var showDownloadFolderAccessAlert = false
    @State private var didAutoScrollToDownload = false
    private let downloadSpacerID = "DOWNLOAD_SPACER"

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                ScrollViewReader { proxy in
                    VStack(alignment: .leading, spacing: 18) {
                        headerSection
                        catalogCard
                        notesCard

                        if hasActiveDownload {
                            Spacer()
                                .frame(height: downloadBubbleHeight + 24)
                                .id(downloadSpacerID)
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onAppear {
                        Task { await refreshIPAs() }
                    }
                    .onChange(of: hasActiveDownload) { _, active in
                        guard active else {
                            didAutoScrollToDownload = false
                            return
                        }
                        if !didAutoScrollToDownload {
                            DispatchQueue.main.async {
                                withAnimation(.easeOut(duration: 0.35)) {
                                    proxy.scrollTo(downloadSpacerID, anchor: .bottom)
                                }
                            }
                            didAutoScrollToDownload = true
                        }
                    }
                }
            }

        }
        .alert("Replace Current Download?", isPresented: $showCancelPrompt) {
            Button("Cancel Current & Download", role: .destructive) {
                downloadManager.cancelCurrentDownload()
                if let ipa = ipaFetcher.selectedIPA,
                   let url = URL(string: ipa.download_url) {
                    downloadManager.startDownload(from: url)
                }
            }
            Button("Keep Current", role: .cancel) {}
        } message: {
            Text("Starting a new download will cancel the current one.")
        }
        .alert("Not Enough Storage", isPresented: $showStorageAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(storageAlertMessage)
        }
        .alert("Re-select Download Folder", isPresented: $showDownloadFolderAccessAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This download folder needs to be selected again so FnMacAssistant can access it. Open Settings, choose the folder again, then retry the download.")
        }
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor, Color.purple],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 40, height: 40)
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("IPA Downloads")
                    .font(.title2.weight(.bold))
                Text(ipaFetcher.isLoading ? "Loading releases…" : "Pick a Fortnite IPA and download it to your Mac.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }

            Spacer()

            Button {
                Task { await refreshIPAs() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .disabled(ipaFetcher.isLoading)
        }
    }

    private var catalogCard: some View {
        card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    cardIcon("shippingbox.fill", color: .accentColor)
                    Text("Catalog")
                        .font(.system(size: 16, weight: .semibold))
                    Spacer()
                    HStack(spacing: 6) {
                        Text("Latest")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                        if ipaFetcher.isLoading {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(shownVersion ?? "N/A")
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Capsule(style: .continuous).fill(Color.accentColor.opacity(0.14)))
                                .overlay(Capsule(style: .continuous).stroke(Color.accentColor.opacity(0.35), lineWidth: 1))
                        }
                    }
                }

                HStack(spacing: 10) {
                    Text("Select IPA")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.secondary)

                    if ipaFetcher.isLoading {
                        Text("Loading…")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.secondary)
                            .frame(width: ipaPickerWidth, alignment: .leading)
                    } else {
                        StyledMenu(
                            title: ipaFetcher.selectedIPA?.name ?? "No IPA available",
                            systemImage: "doc.zipper",
                            minWidth: ipaPickerWidth,
                            items: ipaMenuItems
                        )
                        .frame(width: ipaPickerWidth, alignment: .leading)
                        .disabled(ipaFetcher.availableIPAs.isEmpty)
                    }

                    Spacer()
                }

                if let pathLabel = downloadPathLabel {
                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                            .font(.system(size: 11))
                        Text("Current download path: \(pathLabel)")
                            .font(.system(size: 12))
                            .textSelection(.enabled)
                    }
                    .foregroundColor(.secondary)
                }
            }
        }
    }

    private var ipaMenuItems: [StyledMenuItem] {
        ipaFetcher.availableIPAs.map { ipa in
            StyledMenuItem(
                id: ipa.id,
                title: ipa.name,
                isSelected: ipaFetcher.selectedIPA == ipa
            ) {
                ipaFetcher.selectedIPA = ipa
            }
        }
    }

    @ViewBuilder
    private var notesCard: some View {
        if let ipa = ipaFetcher.selectedIPA {
            card {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        cardIcon("doc.text.fill", color: .purple)
                        Text(ipa.name)
                            .font(.system(size: 16, weight: .semibold))
                            .lineLimit(1)
                        Spacer()
                    }

                    ScrollView {
                        Text(ipaDescription(for: ipa))
                            .font(.system(size: 13))
                            .foregroundColor(.primary)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.trailing, 6)
                    }
                    .scrollIndicators(.visible)
                    .frame(maxHeight: 220)

                    HStack(spacing: 10) {
                        Button {
                            Task { await handleDownloadRequest(for: ipa) }
                        } label: {
                            Label("Download", systemImage: "arrow.down.circle.fill")
                                .font(.system(size: 15, weight: .bold))
                                .lineLimit(1)
                                .frame(minWidth: 150)
                        }
                        .prominentActionButton(large: true)

                        Spacer()
                    }
                }
            }
        } else {
            card {
                HStack(spacing: 10) {
                    cardIcon("questionmark.folder.fill", color: .secondary)
                    Text("No IPA selected")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                    Spacer()
                }
            }
        }
    }

    private func cardIcon(_ systemImage: String, color: Color) -> some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.16))
                .frame(width: 24, height: 24)
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
        }
    }

    // MARK: - Helpers

    private func refreshIPAs() async {
        await ipaFetcher.fetchAvailableIPAs()
        shownVersion = ipaFetcher.latestReleaseTag ?? "N/A"
    }

    private func handleDownloadRequest(for ipa: IPAFetcher.IPAInfo) async {
        guard let url = URL(string: ipa.download_url) else { return }

        if downloadManager.requiresDownloadFolderReauthorization {
            showDownloadFolderAccessAlert = true
            return
        }

        if let requiredBytes = await remoteFileSizeBytes(for: url),
           requiredBytes > 0,
           let availableBytes = downloadManager.availableDiskSpaceBytes() {
            let requiredWithBuffer = applyStorageBuffer(to: Int64(requiredBytes))
            if requiredWithBuffer > availableBytes {
                storageAlertMessage = storageMessage(
                    required: requiredWithBuffer,
                    available: availableBytes
                )
                showStorageAlert = true
                return
            }
        }

        if let active = downloadManager.downloads.first,
           active.state != .finished {
            showCancelPrompt = true
        } else {
            downloadManager.startDownload(from: url)
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .decimal
        return formatter.string(fromByteCount: bytes)
    }

    private var downloadFolderURL: URL? {
        downloadManager.defaultDownloadFolder ??
            FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    }

    private func remoteFileSizeBytes(for url: URL) async -> Int64? {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.setValue("FnMacAssistant/2.0 (macOS)", forHTTPHeaderField: "User-Agent")

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse,
               let length = http.value(forHTTPHeaderField: "Content-Length"),
               let bytes = Int64(length) {
                return bytes
            }
        } catch {
            return nil
        }
        return nil
    }

    private func storageMessage(required: Int64, available: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .decimal
        let requiredLabel = formatter.string(fromByteCount: required)
        let availableLabel = formatter.string(fromByteCount: available)
        return "Required: \(requiredLabel). Available: \(availableLabel). Please free up space and try again."
    }

    private func applyStorageBuffer(to bytes: Int64) -> Int64 {
        Int64(ceil(Double(bytes) * 1.05))
    }

    private var downloadPathLabel: String? {
        guard let url = downloadFolderURL else { return nil }
        return url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private var hasActiveDownload: Bool {
        downloadManager.downloads.first != nil
    }

    private var downloadBubbleHeight: CGFloat {
        110
    }

    @ViewBuilder
    private func downloadBubble(for active: DownloadItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(active.fileName)
                    .font(.headline)
                    .lineLimit(1)

                Spacer()

                if active.state == .finished {
                    Text("Completed")
                        .font(.caption2)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 8)
                        .background(Color.green.opacity(0.15))
                        .foregroundColor(.green)
                        .clipShape(Capsule())
                } else if active.state == .paused {
                    Text("Paused")
                        .font(.caption2)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 8)
                        .background(Color.orange.opacity(0.15))
                        .foregroundColor(.orange)
                        .clipShape(Capsule())
                } else {
                    Text("Downloading")
                        .font(.caption2)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 8)
                        .background(Color.accentColor.opacity(0.15))
                        .foregroundColor(.accentColor)
                        .clipShape(Capsule())
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: active.progress)
                    .progressViewStyle(.linear)

                let downloaded = formatBytes(active.totalBytesWritten)
                let total = formatBytes(active.totalBytesExpected)

                if active.state == .finished {
                    Text("Download complete")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundColor(.green)
                } else {
                    HStack(spacing: 10) {
                        Text("\(downloaded) / \(total) downloaded")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        Spacer()

                        Text(String(format: "%.1f%%", active.progress * 100))
                            .font(.caption)
                            .foregroundColor(.secondary)

                        Button {
                            downloadManager.pauseOrResume(active)
                        } label: {
                            Label(
                                active.state == .paused ? "Resume" : "Pause",
                                systemImage: active.state == .paused ? "play.fill" : "pause.fill"
                            )
                        }
                        .buttonStyle(.bordered)

                        Button(role: .destructive) {
                            withAnimation {
                                downloadManager.cancelAndClear(active)
                            }
                        } label: {
                            Label("Cancel", systemImage: "xmark.circle.fill")
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }

            if active.state == .finished {
                HStack {
                    Button {
                        if let fileURL = active.localFileURL {
                            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                        }
                    } label: {
                        Label("Show in Finder", systemImage: "folder")
                    }
                    .buttonStyle(.bordered)
                    .disabled(active.localFileURL == nil)

                    if let fileURL = active.localFileURL, fileURL.pathExtension.lowercased() == "ipa" {
                        Button {
                            DownloadedIPA.install(fileURL)
                        } label: {
                            Label("Install", systemImage: "square.and.arrow.down.on.square")
                        }
                        .buttonStyle(.bordered)
                        .disabled(!DownloadedIPA.canInstall(fileURL))
                    }

                    Button(role: .destructive) {
                        withAnimation {
                            downloadManager.clearDownloads()
                        }
                    } label: {
                        Label("Clear", systemImage: "trash.fill")
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.08))
        )
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
    }

    // MARK: - IPA Descriptions

    private func ipaDescription(for ipa: IPAFetcher.IPAInfo) -> AttributedString {
        if let description = ipa.description?.trimmingCharacters(in: .whitespacesAndNewlines),
           !description.isEmpty {
            return attributedDescription(from: description)
        }

        return AttributedString("No description provided for this IPA.")
    }

    private func attributedDescription(from text: String) -> AttributedString {
        if let markdown = try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return markdown
        }

        let mutable = NSMutableAttributedString(string: text)
        let range = NSRange(location: 0, length: mutable.string.utf16.count)

        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            detector.enumerateMatches(in: mutable.string, options: [], range: range) { match, _, _ in
                guard let match, let url = match.url else { return }
                mutable.addAttribute(.link, value: url, range: match.range)
            }
        }

        return (try? AttributedString(mutable, including: \.foundation)) ?? AttributedString(text)
    }

    private func card<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .background(
                LinearGradient(
                    colors: [Color.accentColor.opacity(0.10), .clear],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.08))
            )
    }
}
