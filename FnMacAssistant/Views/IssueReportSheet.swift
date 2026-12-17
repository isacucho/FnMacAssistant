import SwiftUI

struct IssueReportSheet: View {
    @ObservedObject private var presenter = IssueReportPresenter.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Report an Issue")
                    .font(.title2.weight(.semibold))
                Text("Choose what the problem is about.")
                    .foregroundStyle(.secondary)
            }

            if let result = presenter.result {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Report ready", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.green)
                    Text("The zip is selected in Finder. Drag it into the GitHub issue after the page opens.")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(result.fileURL.lastPathComponent)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
            VStack(spacing: 10) {
                ForEach(IssueReportCategory.allCases) { category in
                    Button {
                        presenter.report(category)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: category.systemImage)
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundColor(.accentColor)
                                .frame(width: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(category.title)
                                    .font(.headline)
                                Text(category.subtitle)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right.square")
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(presenter.isCollecting)
                }
            }
            }

            if presenter.isCollecting {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Collecting logs and crash reports…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Label("What is included", systemImage: "doc.text.magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                Text("A report with the app and macOS version, CPU architecture, install method, Fortnite version and state, setup status, enabled tweaks and the FnMacAssistant console, plus the FnMacAssistant logs, the latest Fortnite logs and the macOS crash reports for Fortnite and FnMacAssistant. Your home folder path, e-mail addresses and sign-in arguments are removed.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Everything is collected into one zip file (under \(IssueReport.zipMegabyteLimit) MB) in the FnMacAssistant container (Documents/IssueReports) and shown in Finder. Press Open issue on GitHub to open a prefilled issue in your browser; GitHub cannot attach files from a link, so drag the zip into the issue. Nothing is sent until you submit the issue on GitHub.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let error = presenter.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                if presenter.result != nil {
                    Button("Close") { presenter.dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Open issue on GitHub") { presenter.openIssue() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") { presenter.dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(presenter.isCollecting)
                }
            }
        }
        .padding(24)
        .frame(width: 480)
    }
}
