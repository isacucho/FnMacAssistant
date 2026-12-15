import SwiftUI

struct DownloadsView: View {
    @ObservedObject private var downloadManager = DownloadManager.shared
    let openDashboard: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("IPA Downloads")
                    .font(.largeTitle.bold())

                Text("Use the Dashboard to download Fortnite from the App Store or import an IPA.")
                    .foregroundStyle(.secondary)
                Button("Open Dashboard", action: openDashboard)

                ForEach(downloadManager.downloads) { item in
                    DownloadRowView(item: item, manager: downloadManager)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
    }
}
