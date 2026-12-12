//
//  DownloadRowView.swift
//  FnMacAssistant
//
//  Created by Isacucho on 06/11/25.
//

import SwiftUI

struct DownloadRowView: View {
    @ObservedObject var item: DownloadItem
    var manager: DownloadManager

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.fileName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)

                ProgressView(value: item.progress)
                    .progressViewStyle(.linear)
                    .frame(maxWidth: 200)

                Text(statusText)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .textSelection(.enabled)
            }

            Spacer()

            HStack(spacing: 8) {
                switch item.state {
                case .downloading:
                    Button {
                        manager.pauseOrResume(item)
                    } label: {
                        Label("Pause", systemImage: "pause.fill")
                    }
                    .buttonStyle(.bordered)

                case .paused:
                    Button {
                        manager.pauseOrResume(item)
                    } label: {
                        Label("Resume", systemImage: "play.fill")
                    }
                    .buttonStyle(.bordered)

                case .failed:
                    Button {
                        manager.startDownload(from: item.url)
                    } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)

                case .finished:
                    if let path = item.localFileURL {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([path])
                        } label: {
                            Label("Show in Finder", systemImage: "magnifyingglass")
                        }
                        .buttonStyle(.bordered)
                    }

                default:
                    EmptyView()
                }

                if item.state == .downloading || item.state == .paused {
                    Button(role: .destructive) {
                        manager.cancelCurrentDownload()
                    } label: {
                        Image(systemName: "xmark.circle")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.08))
        )
    }
}

private extension DownloadRowView {
    var statusText: String {
        switch item.state {
        case .downloading:
            let receivedMB = Double(item.totalBytesWritten) / 1_000_000
            let totalMB = Double(item.totalBytesExpected) / 1_000_000
            return String(format: "Downloading: %.1f / %.1f MB", receivedMB, totalMB)

        case .paused:
            return "Paused"

        case .finished:
            if let path = item.localFileURL {
                return "Saved to: \(path.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))"
            } else {
                return "Completed"
            }

        case .failed:
            return "Failed – \(item.errorMessage ?? "")"

        case .cancelled:
            return "Cancelled"

        default:
            return "Waiting"
        }
    }
}
