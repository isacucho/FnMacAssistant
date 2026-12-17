import SwiftUI

struct ReleasesView: View {
    var onClose: (() -> Void)? = nil

    @ObservedObject private var releaseChecker = AppReleaseChecker.shared
    @ObservedObject private var updater = SparkleUpdaterService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Release Notes")
                    .font(.title.bold())
                Spacer()
                if let onClose {
                    Button("Close", systemImage: "xmark", action: onClose)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                }
            }
            .padding(24)

            Divider()

            if releaseChecker.isLoading {
                ProgressView("Loading release notes…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = releaseChecker.feedError {
                ContentUnavailableView {
                    Label("Release Notes Unavailable", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await releaseChecker.refreshLatestRelease() } }
                }
            } else if let release = releaseChecker.latestRelease {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("FnMacAssistant \(release.version)")
                            .font(.title2.bold())
                        Text(release.notes.isEmpty ? "This release has no published notes." : release.notes)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(24)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: updater.selectedChannel) {
            await releaseChecker.refreshLatestRelease()
        }
    }
}
