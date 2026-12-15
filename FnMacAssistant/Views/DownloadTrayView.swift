import SwiftUI

struct DownloadTrayView: View {
    @ObservedObject private var downloadManager = DownloadManager.shared
    @ObservedObject private var installer = InstallerService.shared
    @ObservedObject private var sparkleUpdater = SparkleUpdaterService.shared
    @ObservedObject private var setup = V3SetupModel.shared
    @ObservedObject private var fallGuys = FallGuysInstaller.shared
    @Environment(\.openWindow) private var openWindow
    @State private var isExpanded = true

    private var feedbackURL: URL? { FeedbackLink.newIssueURL }

    var body: some View {
        VStack(spacing: 0) {
            if hasContent && isExpanded {
                Divider()
                HStack(spacing: 16) {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.accentColor)

                    VStack(spacing: 8) {
                        if let job = installer.job {
                            installerRow(job)
                        }
                        if setup.installationTask != nil {
                            taskRow(
                                title: "Fortnite",
                                message: setup.installationStatus ?? "Preparing…",
                                progress: setup.installationProgress
                            ) {
                                setup.installationTask?.cancel()
                            }
                        }
                        if fallGuys.isBusy {
                            taskRow(
                                title: "Fall Guys",
                                message: fallGuys.status ?? "Preparing…",
                                progress: fallGuys.progress
                            ) {
                                fallGuys.cancel()
                            }
                        }
                        ForEach(downloadManager.downloads) { item in
                            ipaRow(item)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(.thinMaterial)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            Divider()
            statusBar
        }
        .animation(.easeInOut(duration: 0.2), value: hasContent && isExpanded)
        .onChange(of: hasContent) { _, newValue in
            if newValue {
                isExpanded = true
            }
        }
    }

    private var statusBar: some View {
        ZStack {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isActive ? "arrow.down.circle.fill" : "arrow.down.circle")
                        .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                    Text(downloadsLabel)
                    if hasContent {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
                            .font(.system(size: 9, weight: .bold))
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(hasContent ? .primary : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!hasContent)
            .help(hasContent ? (isExpanded ? "Hide downloads" : "Show downloads") : "No active downloads")

            HStack(spacing: 10) {
                Spacer()

                Button {
                    openWindow(id: "release-notes")
                } label: {
                    Text("FnMacAssistant \(sparkleUpdater.currentVersion)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Show release notes")

                if let feedbackURL {
                    Link(destination: feedbackURL) {
                        Label("Give feedback", systemImage: "paperplane")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.16), in: Capsule())
                            .foregroundColor(.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(.bar)
    }

    private var backgroundTaskCount: Int {
        (installer.job == nil ? 0 : 1) + (setup.installationTask == nil ? 0 : 1) + (fallGuys.isBusy ? 1 : 0)
    }

    private var hasContent: Bool {
        backgroundTaskCount > 0 || !downloadManager.downloads.isEmpty
    }

    private var isActive: Bool {
        backgroundTaskCount > 0 || downloadManager.isDownloading
    }

    private var downloadsLabel: String {
        let count = downloadManager.downloads.count + backgroundTaskCount
        return count == 0 ? "No active downloads" : "Downloads (\(count))"
    }

    private func taskRow(title: String, message: String, progress: Double?, cancel: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    if let progress {
                        Text(String(format: "%.0f%%", progress * 100))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }
                if let progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
                Text(message)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Button("Cancel", action: cancel)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    private func installerRow(_ job: InstallerService.Job) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(job.title)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    Text(job.bytesText ?? jobKindLabel(job.kind))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                if let progress = job.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
                Text(job.message)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            if job.kind == .download {
                Button("Cancel") { installer.cancelDownload() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }

    private func ipaRow(_ item: DownloadItem) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(item.fileName)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    Text(stateLabel(item))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                ProgressView(value: item.progress)
                    .progressViewStyle(.linear)
                if let error = item.errorMessage {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundColor(.red)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())

            switch item.state {
            case .finished:
                if let file = item.localFileURL, file.pathExtension.lowercased() == "ipa" {
                    Button("Install") { DownloadedIPA.install(file) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!DownloadedIPA.canInstall(file))
                }
                Button("Clear") { downloadManager.clearDownloads() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            case .downloading, .paused:
                Button(item.state == .paused ? "Resume" : "Pause") { downloadManager.pauseOrResume(item) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("Cancel") { downloadManager.cancelAndClear(item) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            case .failed:
                Button("Retry") { downloadManager.retry(item) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("Clear") { downloadManager.clearDownloads() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            default:
                Button("Clear") { downloadManager.clearDownloads() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }

    private func jobKindLabel(_ kind: InstallerService.Job.Kind) -> String {
        switch kind {
        case .download: return "Downloading"
        case .install: return "Installing"
        case .profile: return "Applying profile"
        case .repair: return "Repairing"
        case .runtime: return "Runtime"
        }
    }

    private func stateLabel(_ item: DownloadItem) -> String {
        switch item.state {
        case .paused:
            return "Paused"
        case .finished:
            return "Done"
        case .failed:
            return "Failed"
        case .cancelled:
            return "Cancelled"
        default:
            let formatter = ByteCountFormatter()
            formatter.allowedUnits = [.useMB, .useGB]
            formatter.countStyle = .decimal
            let done = formatter.string(fromByteCount: item.totalBytesWritten)
            guard item.totalBytesExpected > 0 else { return done }
            return "\(done) / \(formatter.string(fromByteCount: item.totalBytesExpected)) · \(String(format: "%.0f%%", item.progress * 100))"
        }
    }
}
