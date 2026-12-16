//
//  UpdateChecker.swift
//  FnMacAssistant
//
//  Created by Isacucho on 02/10/26.
//

import Foundation
import Combine
import Sparkle

final class SparkleUpdaterService: NSObject, ObservableObject {
    static let shared = SparkleUpdaterService()

    enum UpdateChannel: String, CaseIterable, Identifiable {
        case stable
        case beta

        var id: String { rawValue }

        var title: String {
            switch self {
            case .stable: return "Stable"
            case .beta: return "Beta"
            }
        }
    }

    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var automaticallyChecksForUpdates = false
    @Published private(set) var automaticallyDownloadsUpdates = false
    @Published private(set) var selectedChannel: UpdateChannel

    let updaterController: SPUStandardUpdaterController
    private let updaterDelegateProxy: SparkleChannelDelegate
    private let selectedChannelKey = "sparkle.selectedChannel"
    private let defaultsInitializedKey = "sparkle.defaultsInitialized"

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0"
    }

    var currentBuildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
    }

    var currentVersionWithBuild: String {
        "\(currentVersion) (\(currentBuildNumber))"
    }

    var isPrereleaseBuild: Bool {
        Self.detectPrereleaseBuild()
    }

    private override init() {
        let defaults = UserDefaults.standard
        let isFirstLaunchDefaultsInit = !defaults.bool(forKey: defaultsInitializedKey)

        let initialChannel: UpdateChannel
        if isFirstLaunchDefaultsInit {
            initialChannel = Self.detectPrereleaseBuild() ? .beta : .stable
            defaults.set(initialChannel.rawValue, forKey: selectedChannelKey)
        } else {
            let stored = defaults.string(forKey: selectedChannelKey)
            initialChannel = UpdateChannel(rawValue: stored ?? "") ?? .stable
        }

        selectedChannel = initialChannel
        updaterDelegateProxy = SparkleChannelDelegate(channel: initialChannel)
        updaterController = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: updaterDelegateProxy,
            userDriverDelegate: nil
        )
        super.init()

        updaterController.updater.automaticallyChecksForUpdates = true
        updaterController.updater.automaticallyDownloadsUpdates = true
        if isFirstLaunchDefaultsInit {
            defaults.set(true, forKey: defaultsInitializedKey)
        }

        bindUpdaterState()
        refreshState()
    }

    func checkForUpdates() {
        updaterController.checkForUpdates(nil)
    }

    func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
        updaterController.updater.automaticallyChecksForUpdates = enabled
        refreshState()
    }

    func setAutomaticallyDownloadsUpdates(_ enabled: Bool) {
        updaterController.updater.automaticallyDownloadsUpdates = enabled
        refreshState()
    }

    func setChannel(_ channel: UpdateChannel) {
        guard channel != selectedChannel else { return }
        selectedChannel = channel
        updaterDelegateProxy.channel = channel
        UserDefaults.standard.set(channel.rawValue, forKey: selectedChannelKey)
        updaterController.updater.resetUpdateCycleAfterShortDelay()
    }

    private func bindUpdaterState() {
        updaterController.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] value in
                self?.canCheckForUpdates = value
            }
            .store(in: &cancellables)
    }

    private func refreshState() {
        canCheckForUpdates = updaterController.updater.canCheckForUpdates
        automaticallyChecksForUpdates = updaterController.updater.automaticallyChecksForUpdates
        automaticallyDownloadsUpdates = updaterController.updater.automaticallyDownloadsUpdates
    }

    private static func detectPrereleaseBuild() -> Bool {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0"
        return version.contains("-") || version.rangeOfCharacter(from: .letters) != nil
    }

    private var cancellables = Set<AnyCancellable>()
}

private final class SparkleChannelDelegate: NSObject, SPUUpdaterDelegate {
    var channel: SparkleUpdaterService.UpdateChannel

    init(channel: SparkleUpdaterService.UpdateChannel) {
        self.channel = channel
        super.init()
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        channel == .beta ? ["beta"] : []
    }
}

@MainActor
final class AppReleaseChecker: ObservableObject {
    static let shared = AppReleaseChecker()

    struct RemoteRelease: Equatable {
        let version: String
        let build: String
        let notes: [ReleaseNote.Entry]
    }

    struct Prompt: Equatable, Identifiable {
        let version: String
        let isUpdate: Bool
        let title: String
        let message: String
        let entries: [ReleaseNote.Entry]

        var id: String { (isUpdate ? "update-" : "notes-") + version }
    }

    @Published private(set) var latestRelease: RemoteRelease?
    @Published private(set) var pendingPrompt: Prompt?
    @Published private(set) var suppressedVersion: String?

    private let seenVersionKey = "releaseNotesSeenVersion"
    private let suppressedVersionKey = "releaseNotesSuppressedVersion"
    private var didCheckAtLaunch = false

    private init() {
        suppressedVersion = UserDefaults.standard.string(forKey: suppressedVersionKey)
    }

    func checkAtLaunch() async {
        guard !didCheckAtLaunch else { return }
        didCheckAtLaunch = true

        let updater = SparkleUpdaterService.shared
        let current = updater.currentVersion
        let latest = await Self.fetchLatestRelease(includeBeta: updater.selectedChannel == .beta)
        latestRelease = latest

        if let latest, Self.compareVersions(latest.version, current) == .orderedDescending,
           suppressedVersion != latest.version {
            pendingPrompt = Prompt(
                version: latest.version,
                isUpdate: true,
                title: "FnMacAssistant \(latest.version) is available",
                message: "You are running version \(current). This is what changed and what was fixed in the latest release.",
                entries: notes(for: latest.version, remote: latest)
            )
            return
        }

        let defaults = UserDefaults.standard
        guard defaults.string(forKey: seenVersionKey) != current, suppressedVersion != current else { return }
        let entries = notes(for: current, remote: latest?.version == current ? latest : nil)
        guard !entries.isEmpty else {
            defaults.set(current, forKey: seenVersionKey)
            return
        }
        pendingPrompt = Prompt(
            version: current,
            isUpdate: false,
            title: "What's new in FnMacAssistant \(current)",
            message: "You are up to date. This is what changed and what was fixed in this version.",
            entries: entries
        )
    }

    func markPresented() {
        guard let pendingPrompt, !pendingPrompt.isUpdate else { return }
        UserDefaults.standard.set(pendingPrompt.version, forKey: seenVersionKey)
    }

    func isSuppressed(_ prompt: Prompt) -> Bool {
        suppressedVersion == prompt.version
    }

    var promptVersion: String {
        pendingPrompt?.version ?? SparkleUpdaterService.shared.currentVersion
    }

    var isPromptVersionSuppressed: Bool {
        get { suppressedVersion == promptVersion }
        set { setSuppressed(newValue, version: promptVersion) }
    }

    func setSuppressed(_ suppressed: Bool, for prompt: Prompt) {
        setSuppressed(suppressed, version: prompt.version)
    }

    func setSuppressed(_ suppressed: Bool, version: String) {
        if suppressed {
            suppressedVersion = version
            UserDefaults.standard.set(version, forKey: suppressedVersionKey)
        } else if suppressedVersion == version {
            suppressedVersion = nil
            UserDefaults.standard.removeObject(forKey: suppressedVersionKey)
        }
    }

    private func notes(for version: String, remote: RemoteRelease?) -> [ReleaseNote.Entry] {
        let local = ReleaseNotes.all
            .filter { $0.product == "FnMacAssistant" && $0.version == version }
            .flatMap(\.entries)
        if !local.isEmpty { return local }
        return remote?.notes ?? []
    }

    nonisolated static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = numericComponents(lhs)
        let right = numericComponents(rhs)
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a < b ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    nonisolated private static func numericComponents(_ version: String) -> [Int] {
        let core = version.split(whereSeparator: { $0 == "-" || $0 == "+" || $0 == " " }).first.map(String.init) ?? version
        return core.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
    }

    private static func fetchLatestRelease(includeBeta: Bool) async -> RemoteRelease? {
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("FnMacAssistant (macOS)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { return nil }
        let parser = AppcastParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        guard xml.parse() else { return nil }
        let candidates = parser.items.filter { item in
            guard !item.shortVersion.isEmpty || !item.title.isEmpty else { return false }
            guard let channel = item.channel, !channel.isEmpty else { return true }
            return includeBeta && channel == "beta"
        }
        let best = candidates.max { compareVersions($0.displayVersion, $1.displayVersion) == .orderedAscending }
        guard let best else { return nil }
        return RemoteRelease(version: best.displayVersion, build: best.version, notes: entries(fromHTML: best.description))
    }

    static func entries(fromHTML html: String) -> [ReleaseNote.Entry] {
        var text = html
        for pattern in ["(?i)<br\\s*/?>", "(?i)</h[1-6]>", "(?i)</p>", "(?i)</li>", "(?i)<li[^>]*>"] {
            let replacement = pattern.contains("<li") ? "\n- " : "\n"
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let bullets = lines.filter { $0.hasPrefix("-") || $0.hasPrefix("•") || $0.hasPrefix("*") }
            .map { String($0.drop(while: { $0 == "-" || $0 == "•" || $0 == "*" || $0 == " " })) }
            .filter { !$0.isEmpty }
        let source = bullets.isEmpty ? Array(lines.dropFirst()) : bullets
        return source.map { line in
            let lower = line.lowercased()
            let tag: ReleaseNote.Tag
            if lower.contains("fix") || lower.contains("bug") {
                tag = .bugFix
            } else if lower.hasPrefix("new") || lower.hasPrefix("added") || lower.hasPrefix("add ") {
                tag = .new
            } else {
                tag = .update
            }
            return ReleaseNote.Entry(tag: tag, text: line)
        }
    }
}

private final class AppcastParser: NSObject, XMLParserDelegate {
    struct Item {
        var title = ""
        var shortVersion = ""
        var version = ""
        var channel: String?
        var description = ""

        var displayVersion: String { shortVersion.isEmpty ? title : shortVersion }
    }

    private(set) var items: [Item] = []
    private var current: Item?
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        text = ""
        if elementName == "item" {
            current = Item()
        } else if elementName == "enclosure", var item = current {
            if item.shortVersion.isEmpty, let value = attributeDict["sparkle:shortVersionString"] { item.shortVersion = value }
            if item.version.isEmpty, let value = attributeDict["sparkle:version"] { item.version = value }
            current = item
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        text += String(data: CDATABlock, encoding: .utf8) ?? ""
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { text = "" }
        guard var item = current else { return }
        switch elementName {
        case "item":
            items.append(item)
            current = nil
            return
        case "title": item.title = value
        case "sparkle:shortVersionString": item.shortVersion = value
        case "sparkle:version": item.version = value
        case "sparkle:channel": item.channel = value
        case "description": item.description = value
        default: break
        }
        current = item
    }
}
