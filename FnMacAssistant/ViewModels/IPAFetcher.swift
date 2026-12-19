//
//  IPAFetcher.swift
//  FnMacAssistant
//
//  Created by Isacucho on 06/11/25.
//

import Foundation
import Combine
import SwiftUI

// Reads the newest macOS version Fortnite is known to work on from the remote IPA list.
// The IPA entries themselves are no longer used: v3 downloads Fortnite through IPATool.
@MainActor
final class IPAFetcher: ObservableObject {
    static let shared = IPAFetcher()
    private static let minimumSupportedMacOSVersion = MacOSVersion("15.1")!

    // MARK: - Models

    struct MacOSSupportStatus: Equatable {
        enum Reason: Equatable {
            case belowMinimum
            case aboveMaximum
        }

        let currentVersion: String
        let minimumVersion: String
        let maximumVersion: String?
        let reason: Reason

        var title: String {
            "Unsupported macOS Version"
        }

        var message: String {
            switch reason {
            case .belowMinimum:
                return "FnMacAssistant requires macOS \(minimumVersion) or later. You are currently on macOS \(currentVersion). Some features may not work correctly."
            case .aboveMaximum:
                if let maximumVersion {
                    return "FnMacAssistant currently supports macOS versions up to \(maximumVersion). You are currently on macOS \(currentVersion), which is newer than the latest supported version. Some features may not work correctly."
                }
                return "You are currently on macOS \(currentVersion). Some features may not work correctly."
            }
        }
    }

    private struct RemoteListEntry: Decodable {
        let max_version: String?
        let max_supported_macos: String?
    }

    private struct RemotePayload: Decodable {
        let ipas: [RemoteListEntry]
        let max_version: String?
        let max_supported_macos: String?
    }

    // MARK: - Published State

    @Published private(set) var maximumSupportedMacOSVersion: String? = nil
    @Published private(set) var macOSSupportStatus: MacOSSupportStatus? = nil

    // MARK: - Remote Source Configuration

    private let gistID = "fb6a16acae4e592603540249cbb7e08d"
    private let gistFileName = "list.json"
    private let fallbackIPAListURL = "https://gitlab.com/-/snippets/5991232/raw/main/fortnite.json"
    private let cachedIPAListDataDefaultsKey = "cachedIPAListData"

    // MARK: - Init

    private init() {}

    // MARK: - Public API

    func refreshMacOSSupport() async {
        updateMacOSSupportStatus()

        var listData: Data?
        if let rawURL = await fetchLatestGistRawURL() {
            listData = await fetchListData(rawURL)
        }
        if listData == nil {
            listData = await fetchListData(fallbackIPAListURL)
        }
        if listData == nil {
            listData = UserDefaults.standard.data(forKey: cachedIPAListDataDefaultsKey)
        }

        guard let listData, let maximum = try? Self.maximumSupportedVersion(in: listData) else { return }
        maximumSupportedMacOSVersion = maximum
        updateMacOSSupportStatus()
    }

    // MARK: - GitHub Gist API

    private func fetchLatestGistRawURL() async -> String? {
        let apiURL = URL(string: "https://api.github.com/gists/\(gistID)")!

        do {
            var request = URLRequest(url: apiURL)
            request.setValue("application/vnd.github.v3+json", forHTTPHeaderField: "Accept")
            request.setValue("FnMacAssistant/2.0 (macOS)", forHTTPHeaderField: "User-Agent")
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil

            let session = URLSession(configuration: config)
            let (data, response) = try await session.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse,
                  (200...299).contains(httpResponse.statusCode) else {
                print("Gist metadata fetch failed:", (response as? HTTPURLResponse)?.statusCode ?? -1)
                return nil
            }

            struct GistResponse: Decodable {
                struct File: Decodable {
                    let raw_url: String
                }
                let files: [String: File]
            }

            let gist = try JSONDecoder().decode(GistResponse.self, from: data)

            guard let rawURL = gist.files[gistFileName]?.raw_url else {
                print("\(gistFileName) not found in gist")
                return nil
            }
            return rawURL

        } catch {
            print("Failed to fetch Gist metadata:", error)
            return nil
        }
    }

    // MARK: - JSON Fetch (cache disabled)

    // Returns the list only if it decodes, and caches it for offline launches.
    private func fetchListData(_ urlString: String) async -> Data? {
        guard let baseURL = URL(string: urlString),
              let url = cacheBustedURL(from: baseURL) else { return nil }

        do {
            var request = URLRequest(url: url)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("FnMacAssistant/2.0 (macOS)", forHTTPHeaderField: "User-Agent")
            request.setValue("no-cache, no-store, must-revalidate", forHTTPHeaderField: "Cache-Control")
            request.setValue("no-cache", forHTTPHeaderField: "Pragma")
            request.setValue("0", forHTTPHeaderField: "Expires")
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData

            let session = URLSession(configuration: config)
            let (data, response) = try await session.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse,
                  (200...299).contains(httpResponse.statusCode) else {
                print("IPA JSON fetch failed:", (response as? HTTPURLResponse)?.statusCode ?? -1)
                return nil
            }

            _ = try Self.maximumSupportedVersion(in: data)
            UserDefaults.standard.set(data, forKey: cachedIPAListDataDefaultsKey)
            return data

        } catch {
            print("IPA JSON error:", error)
            return nil
        }
    }

    private func cacheBustedURL(from baseURL: URL) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return baseURL
        }

        var queryItems = components.queryItems ?? []
        queryItems.removeAll { $0.name == "_fnmac_ts" }
        queryItems.append(URLQueryItem(name: "_fnmac_ts", value: String(Int(Date().timeIntervalSince1970))))
        components.queryItems = queryItems
        return components.url
    }

    // The list is either {"ipas": [...], "max_supported_macos": ...} or a bare array of entries.
    private static func maximumSupportedVersion(in data: Data) throws -> String? {
        let decoder = JSONDecoder()
        let candidates: [String?]
        if let payload = try? decoder.decode(RemotePayload.self, from: data) {
            candidates = [payload.max_supported_macos, payload.max_version]
        } else {
            candidates = try decoder.decode([RemoteListEntry].self, from: data)
                .map { $0.max_supported_macos ?? $0.max_version }
        }
        return candidates.compactMap { $0 }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private func updateMacOSSupportStatus() {
        let currentVersion = MacOSVersion.current
        let minimumVersion = Self.minimumSupportedMacOSVersion
        let maximumVersion = maximumSupportedMacOSVersion.flatMap(MacOSVersion.init(_:))

        if currentVersion < minimumVersion {
            macOSSupportStatus = MacOSSupportStatus(
                currentVersion: currentVersion.displayString,
                minimumVersion: minimumVersion.displayString,
                maximumVersion: maximumVersion?.displayString,
                reason: .belowMinimum
            )
            return
        }

        if let maximumVersion, currentVersion > maximumVersion {
            macOSSupportStatus = MacOSSupportStatus(
                currentVersion: currentVersion.displayString,
                minimumVersion: minimumVersion.displayString,
                maximumVersion: maximumVersion.displayString,
                reason: .aboveMaximum
            )
            return
        }

        macOSSupportStatus = nil
    }
}

private struct MacOSVersion: Comparable {
    enum PreReleaseKind: Int, Comparable {
        case beta
        case rc

        static func < (lhs: PreReleaseKind, rhs: PreReleaseKind) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    struct PreRelease: Comparable {
        let kind: PreReleaseKind
        let number: Int

        static func < (lhs: PreRelease, rhs: PreRelease) -> Bool {
            if lhs.kind != rhs.kind {
                return lhs.kind < rhs.kind
            }
            return lhs.number < rhs.number
        }
    }

    let major: Int
    let minor: Int
    let patch: Int
    let preRelease: PreRelease?

    init?(_ rawValue: String) {
        let source = rawValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "beta", with: "b")
            .replacingOccurrences(of: " ", with: "")

        let pattern = #"^(\d+)(?:\.(\d+))?(?:\.(\d+))?(?:(b|rc)(\d*))?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        guard let match = regex.firstMatch(in: source, options: [], range: range) else { return nil }

        func capture(_ index: Int) -> String? {
            let captureRange = match.range(at: index)
            guard captureRange.location != NSNotFound,
                  let swiftRange = Range(captureRange, in: source) else {
                return nil
            }
            return String(source[swiftRange])
        }

        guard let majorString = capture(1),
              let major = Int(majorString) else {
            return nil
        }

        self.major = major
        self.minor = Int(capture(2) ?? "") ?? 0
        self.patch = Int(capture(3) ?? "") ?? 0

        if let preReleaseKindString = capture(4) {
            let kind: PreReleaseKind
            switch preReleaseKindString {
            case "b":
                kind = .beta
            case "rc":
                kind = .rc
            default:
                return nil
            }
            let number = Int(capture(5) ?? "") ?? 0
            self.preRelease = PreRelease(kind: kind, number: number)
        } else {
            self.preRelease = nil
        }
    }

    static var current: MacOSVersion {
        let processVersion = ProcessInfo.processInfo.operatingSystemVersion
        let baseVersion = "\(processVersion.majorVersion).\(processVersion.minorVersion).\(processVersion.patchVersion)"
        let extraVersion = currentVersionExtra()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return MacOSVersion(baseVersion + extraVersion) ?? MacOSVersion(baseVersion) ?? MacOSVersion("0")!
    }

    var displayString: String {
        var value = "\(major).\(minor)"
        if patch != 0 || preRelease != nil {
            value += ".\(patch)"
        }
        if let preRelease {
            switch preRelease.kind {
            case .beta:
                value += "b"
            case .rc:
                value += "rc"
            }
            if preRelease.number > 0 {
                value += "\(preRelease.number)"
            }
        }
        return value
    }

    static func < (lhs: MacOSVersion, rhs: MacOSVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.preRelease, rhs.preRelease) {
        case let (lhs?, rhs?):
            return lhs < rhs
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        case (.none, .none):
            return false
        }
    }

    private static func currentVersionExtra() -> String? {
        guard let dictionary = NSDictionary(contentsOfFile: "/System/Library/CoreServices/SystemVersion.plist"),
              let value = dictionary["ProductVersionExtra"] as? String,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return value
    }
}
