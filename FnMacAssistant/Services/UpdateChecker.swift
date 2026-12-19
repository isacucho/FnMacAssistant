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

        if isFirstLaunchDefaultsInit {
            updaterController.updater.automaticallyDownloadsUpdates = true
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
        let notes: String
    }

    struct Prompt: Equatable, Identifiable {
        let version: String
        let isUpdate: Bool
        let title: String
        let message: String
        let notes: String

        var id: String { (isUpdate ? "update-" : "notes-") + version }
    }

    @Published private(set) var latestRelease: RemoteRelease?
    @Published private(set) var pendingPrompt: Prompt?
    @Published private(set) var suppressedVersion: String?

    private let seenVersionKey = "releaseNotesSeenVersion"
    private let suppressedVersionKey = "releaseNotesSuppressedVersion"
    private var didCheckAtLaunch = false
    @Published private(set) var isLoading = false
    @Published private(set) var feedError: String?
    private var request: (channel: SparkleUpdaterService.UpdateChannel, task: Task<RemoteRelease?, Never>)?

    private init() {
        suppressedVersion = UserDefaults.standard.string(forKey: suppressedVersionKey)
    }

    func checkAtLaunch() async {
        guard !didCheckAtLaunch else { return }
        didCheckAtLaunch = true

        let updater = SparkleUpdaterService.shared
        let current = updater.currentVersion
        let latest = await refreshLatestRelease()

        if let latest, Self.compareVersions(latest.version, current) == .orderedDescending,
           suppressedVersion != latest.version {
            pendingPrompt = Prompt(
                version: latest.version,
                isUpdate: true,
                title: "FnMacAssistant \(latest.version) is available",
                message: "You are running version \(current). This is what changed and what was fixed in the latest release.",
                notes: latest.notes
            )
            return
        }

        let defaults = UserDefaults.standard
        guard defaults.string(forKey: seenVersionKey) != current, suppressedVersion != current else { return }
        guard let latest, latest.version == current, !latest.notes.isEmpty else { return }
        pendingPrompt = Prompt(
            version: current,
            isUpdate: false,
            title: "What's new in FnMacAssistant \(current)",
            message: "You are up to date. This is what changed and what was fixed in this version.",
            notes: latest.notes
        )
    }

    func markPresented() {
        guard let pendingPrompt, !pendingPrompt.isUpdate else { return }
        UserDefaults.standard.set(pendingPrompt.version, forKey: seenVersionKey)
    }

    func isSuppressed(_ prompt: Prompt) -> Bool {
        suppressedVersion == prompt.version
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

    @discardableResult
    func refreshLatestRelease() async -> RemoteRelease? {
        let channel = SparkleUpdaterService.shared.selectedChannel
        if let request, request.channel == channel { return await request.task.value }

        request?.task.cancel()
        isLoading = true
        feedError = nil
        let task = Task { await Self.fetchLatestRelease(includeBeta: channel == .beta) }
        request = (channel, task)
        let release = await task.value
        guard request?.task == task else { return release }

        request = nil
        isLoading = false
        latestRelease = release
        if release == nil { feedError = "Couldn’t load the latest release from the Sparkle appcast." }
        return release
    }

    nonisolated static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = versionParts(lhs)
        let right = versionParts(rhs)
        for index in 0..<max(left.numbers.count, right.numbers.count) {
            let a = index < left.numbers.count ? left.numbers[index] : 0
            let b = index < right.numbers.count ? right.numbers[index] : 0
            if a != b { return a < b ? .orderedAscending : .orderedDescending }
        }
        // Same release number: a final release is newer than any pre-release of it (3.0.0 > 3.0.0b2).
        switch (left.preRelease, right.preRelease) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending
        case (_, nil): return .orderedAscending
        case let (a?, b?): return a.compare(b, options: [.numeric, .caseInsensitive])
        }
    }

    // Splits "3.0.0b2" or "3.0.0-beta.2" into [3, 0, 0] and the pre-release tag ("b2", "beta.2").
    nonisolated private static func versionParts(_ version: String) -> (numbers: [Int], preRelease: String?) {
        let withoutBuild = version.split(separator: "+", maxSplits: 1).first.map(String.init) ?? version
        let start = withoutBuild.firstIndex(where: \.isNumber) ?? withoutBuild.endIndex
        let text = withoutBuild[start...]
        let coreEnd = text.firstIndex(where: { !$0.isNumber && $0 != "." }) ?? text.endIndex
        let numbers = text[..<coreEnd].split(separator: ".").map { Int($0) ?? 0 }
        let tag = text[coreEnd...].trimmingCharacters(in: CharacterSet(charactersIn: "-. "))
        return (numbers, tag.isEmpty ? nil : tag)
    }

    private static func fetchLatestRelease(includeBeta: Bool) async -> RemoteRelease? {
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("FnMacAssistant (macOS)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              data.count <= 2 * 1024 * 1024 else { return nil }
        let parser = AppcastParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        guard xml.parse() else { return nil }
        let candidates = parser.items.filter { item in
            guard !item.shortVersion.isEmpty || !item.title.isEmpty else { return false }
            guard let channel = item.channel, !channel.isEmpty else { return true }
            return includeBeta && channel == "beta"
        }
        let best = candidates.max {
            let order = compareVersions($0.displayVersion, $1.displayVersion)
            if order == .orderedSame {
                return $0.version.compare($1.version, options: .numeric) == .orderedAscending
            }
            return order == .orderedAscending
        }
        guard let best else { return nil }

        var notes = plainText(fromHTML: best.description)
        if let link = best.notesLink, let notesURL = URL(string: link, relativeTo: response.url ?? url)?.absoluteURL,
           notesURL.scheme == "https" {
            let request = URLRequest(url: notesURL, timeoutInterval: 15)
            if let (data, response) = try? await URLSession.shared.data(for: request),
               let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               http.url?.scheme == "https", data.count <= 2 * 1024 * 1024,
               let contents = String(data: data, encoding: .utf8) {
                let linkedNotes = plainText(fromHTML: contents)
                if !linkedNotes.isEmpty { notes = linkedNotes }
            }
        }
        return RemoteRelease(version: best.displayVersion, build: best.version, notes: notes)
    }

    private static func plainText(fromHTML html: String) -> String {
        var text = html.replacingOccurrences(of: #"(?is)<!--.*?-->|<(head|script|style)\b[^>]*>.*?</\1\s*>"#,
                                             with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)<li\b[^>]*>"#, with: "\n• ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)<br\s*/?>|</(?:h[1-6]|p|li|ul|ol|div)\s*>"#,
                                         with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"<[A-Za-z/][^>]*>"#, with: "", options: .regularExpression)
        let entities = ["&lt;": "<", "&gt;": ">", "&nbsp;": " ", "&quot;": "\"", "&#39;": "'"]
        for (entity, value) in entities { text = text.replacingOccurrences(of: entity, with: value) }
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        return text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

}

private final class AppcastParser: NSObject, XMLParserDelegate {
    struct Item {
        var title = ""
        var shortVersion = ""
        var version = ""
        var channel: String?
        var description = ""
        var notesLink: String?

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
        case "sparkle:releaseNotesLink": item.notesLink = value
        default: break
        }
        current = item
    }
}
