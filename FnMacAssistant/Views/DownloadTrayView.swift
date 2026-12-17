import SwiftUI

struct DownloadTrayView: View {
    @ObservedObject private var sparkleUpdater = SparkleUpdaterService.shared
    @ObservedObject private var setup = V3SetupModel.shared
    @ObservedObject private var assets = FortDLManager.shared
    @ObservedObject private var updateAssistant = UpdateAssistantManager.shared
    @State private var isExpanded = true
    @State private var showingCredits = false

    var body: some View {
        VStack(spacing: 0) {
            if hasContent && isExpanded {
                Divider()
                HStack(spacing: 16) {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.accentColor)

                    VStack(spacing: 8) {
                        if assets.isDownloading || assets.isInstalling {
                            taskRow(title: "Game Assets",
                                    message: assets.isInstalling ? "Installing assets…" : assets.downloadProgressLabel,
                                    progress: assets.totalBytes > 0 ? assets.downloadProgress : nil) {
                                assets.cancelDownload()
                            }
                        }
                        if updateAssistant.isRunning {
                            taskRow(title: "Update Assistant", message: updateAssistant.statusMessage,
                                    progress: updateAssistant.isDownloading ? updateAssistant.downloadProgress : nil) {
                                updateAssistant.requestCancelDownload()
                            }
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
            .help(hasContent ? (isExpanded ? "Hide activity" : "Show activity") : "No downloads")

            HStack(spacing: 10) {
                Button {
                    showingCredits.toggle()
                } label: {
                    Label("Credits", systemImage: "person.2")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Credits and community links")
                .popover(isPresented: $showingCredits, arrowEdge: .top) {
                    CreditsView()
                }

                Spacer()

                Button {
                    ReleaseNotesPresenter.shared.present()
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

                Button {
                    IssueReportPresenter.shared.present()
                } label: {
                    Label("Give feedback", systemImage: "paperplane")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.16), in: Capsule())
                        .foregroundColor(.accentColor)
                }
                .buttonStyle(.plain)
                .help("Report an issue on GitHub")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(.bar)
    }

    private var backgroundTaskCount: Int {
        (setup.installationTask == nil ? 0 : 1)
            + (assets.isDownloading || assets.isInstalling ? 1 : 0)
            + (updateAssistant.isRunning ? 1 : 0)
    }

    private var hasContent: Bool {
        backgroundTaskCount > 0
    }

    private var isActive: Bool {
        backgroundTaskCount > 0
    }

    private var downloadsLabel: String {
        backgroundTaskCount == 0 ? "No downloads" : "Activity (\(backgroundTaskCount))"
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
}
