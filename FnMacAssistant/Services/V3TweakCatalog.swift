import CryptoKit
import Foundation

struct V3Tweak: Decodable, Identifiable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable {
        case dylib
        case binaryPatch
        case python
        case both

        var runsScript: Bool { self == .python || self == .both }
    }

    let id: String
    let name: String
    let description: String?
    let version: String?
    let revision: String?
    let kind: Kind
    let downloadURL: URL
    let sha256: String
    let authors: [String]?
    let requiresSubstrate: Bool?
    let selectedByDefault: Bool?
    let deselectionWarning: String?
    var rawDylib = false

    private enum CodingKeys: String, CodingKey {
        case id, name, description, version, revision, kind, downloadURL, sha256, authors
        case requiresSubstrate, selectedByDefault, deselectionWarning
    }

    var isSelectedByDefault: Bool {
        kind == .dylib && (essentialDeselectWarning != nil || selectedByDefault == true)
    }

    var disableWarning: String? { essentialDeselectWarning ?? deselectionWarning }

    private var essentialDeselectWarning: String? {
        switch id {
        case "FnMacCrashFix":
            "This tweak is essential to make the game launch on Mac. Removing it might cause compatibility issues. Are you sure you want to disable it?"
        case "FnMacBypass":
            "This tweak is essential in order to download game assets and load into matches on Mac. Removing might cause issues. Are you sure you want to disable it?"
        default:
            nil
        }
    }

    var preferenceID: String {
        kind.runsScript ? "\(kind.rawValue)/\(id)/\(sha256.lowercased())" : "\(kind.rawValue)/\(id)"
    }
}

actor V3TweakCatalog {
    nonisolated static let defaultCacheDirectory = URL.applicationSupportDirectory
        .appending(path: "FnMacAssistant/Tweaks", directoryHint: .isDirectory)

    struct Snapshot: Sendable {
        let tweaks: [V3Tweak]
        let isCached: Bool
        var sourceWarning: String? = nil
    }

    enum CatalogError: LocalizedError {
        case invalidResponse
        case invalidManifest
        case invalidArtifact(String)
        case invalidBundleLayout(String)

        var errorDescription: String? {
            switch self {
            case .invalidResponse:
                return "The tweak server returned an unexpected response."
            case .invalidManifest:
                return "The tweak catalog could not be validated."
            case .invalidArtifact(let name):
                return "The download for \(name) did not match its published checksum."
            case .invalidBundleLayout(let name):
                return "The ZIP for \(name) must contain its declared files at the root or inside one folder."
            }
        }
    }

    static let publishedManifest = URL(
        string: "https://raw.githubusercontent.com/isacucho/FnMac-Addons/refs/heads/main/catalogue.json"
    )!
    // Set to the project's GitLab raw snippet URL once the mirror is published.
    static let publishedMirror: URL? = nil

    private struct Manifest: Decodable {
        let tweaks: [V3Tweak]
    }

    private let primary: URL
    private let mirror: URL?
    private let cacheDirectory: URL
    private let session: URLSession
    private var nextRefreshID: UInt64 = 0
    private var latestSuccessfulRefresh: (id: UInt64, tweaks: [V3Tweak])?
    private static let maximumManifestBytes = 1_048_576
    private static let maximumArtifactBytes = 64 * 1_048_576

    init(primary: URL = V3TweakCatalog.publishedManifest, cacheDirectory: URL,
         mirror: URL? = V3TweakCatalog.publishedMirror, session: URLSession = .shared) {
        self.primary = primary
        self.cacheDirectory = cacheDirectory
        self.session = session
        self.mirror = mirror
    }

    static let bypassID = "FnMacBypass"
    static let bypassReleaseAPI = URL(string: "https://api.github.com/repos/AlexGRDev/FnMacBypass-Releases/releases/latest")!
    private static let bypassETagKey = "v3FnMacBypassReleaseETag"
    private static let bypassReleaseKey = "v3FnMacBypassRelease"

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: URL

            private enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }

        let tagName: String
        let draft: Bool?
        let prerelease: Bool?
        let assets: [Asset]

        private enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case draft, prerelease, assets
        }
    }

    private struct BypassRelease: Codable {
        let version: String
        let downloadURL: URL
        let sha256: String
    }

    private enum BypassReleaseResult {
        case verified(BypassRelease)
        case unverified(String)
        case unavailable
    }

    func refresh() async throws -> Snapshot {
        let snapshot = try await refreshCatalogue()
        try Task.checkCancellation()
        let result = await latestBypassRelease()
        try Task.checkCancellation()
        switch result {
        case .unavailable:
            return snapshot
        case .unverified(let warning):
            return Snapshot(tweaks: snapshot.tweaks, isCached: snapshot.isCached, sourceWarning: warning)
        case .verified(let release):
            var tweaks = snapshot.tweaks
            let base = tweaks.first { $0.id == Self.bypassID }
            let tweak = V3Tweak(
                id: Self.bypassID,
                name: base?.name ?? "FnMac Bypass",
                description: base?.description ?? "Helps Fortnite download game assets and load into matches on Mac.",
                version: release.version,
                revision: nil,
                kind: .dylib,
                downloadURL: release.downloadURL,
                sha256: release.sha256,
                authors: base?.authors ?? ["AlexGRDev"],
                requiresSubstrate: base?.requiresSubstrate ?? false,
                selectedByDefault: base?.selectedByDefault,
                deselectionWarning: base?.deselectionWarning,
                rawDylib: true
            )
            if let index = tweaks.firstIndex(where: { $0.id == Self.bypassID }) {
                tweaks[index] = tweak
            } else {
                tweaks.append(tweak)
            }
            return Snapshot(tweaks: tweaks, isCached: snapshot.isCached)
        }
    }

    private func latestBypassRelease() async -> BypassReleaseResult {
        let defaults = UserDefaults.standard
        let cached = defaults.data(forKey: Self.bypassReleaseKey)
            .flatMap { try? JSONDecoder().decode(BypassRelease.self, from: $0) }
        var apiRequest = request(for: Self.bypassReleaseAPI)
        apiRequest.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let fallback: BypassReleaseResult = cached.map { .verified($0) } ?? .unavailable
        if cached != nil, let etag = defaults.string(forKey: Self.bypassETagKey) {
            apiRequest.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        do {
            let (data, response) = try await session.data(for: apiRequest)
            guard let http = response as? HTTPURLResponse else { return fallback }
            if http.statusCode == 304 { return fallback }
            if http.statusCode == 404 || http.statusCode == 410 {
                defaults.removeObject(forKey: Self.bypassReleaseKey)
                defaults.removeObject(forKey: Self.bypassETagKey)
                return .unavailable
            }
            guard Self.validResponse(response), data.count <= Self.maximumManifestBytes else { return fallback }
            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            guard release.draft != true, release.prerelease != true else { return .unavailable }
            var version = release.tagName
            if version.first == "V" || version.first == "v" { version.removeFirst() }
            guard !version.isEmpty, version.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }) else {
                return .unavailable
            }
            let assetName = "FnMacBypass-V\(version).dylib"
            guard let dylib = release.assets.first(where: { $0.name == assetName }),
                  Self.isHTTPS(dylib.browserDownloadURL) else { return .unavailable }
            let warning = "FnMacBypass \(version) on GitHub has no valid published checksum, so it was not installed. The installed tweak was kept."
            guard let checksumAsset = release.assets.first(where: { $0.name == assetName + ".sha256" }),
                  Self.isHTTPS(checksumAsset.browserDownloadURL) else { return .unverified(warning) }
            let (checksumData, checksumResponse) = try await session.data(for: request(for: checksumAsset.browserDownloadURL))
            guard Self.validResponse(checksumResponse), checksumData.count <= 4096,
                  let token = String(decoding: checksumData, as: UTF8.self)
                      .split(whereSeparator: { $0.isWhitespace }).first.map({ String($0).lowercased() }),
                  Self.validDigest(token) else { return .unverified(warning) }
            let resolved = BypassRelease(version: version, downloadURL: dylib.browserDownloadURL, sha256: token)
            if let encoded = try? JSONEncoder().encode(resolved) {
                defaults.set(encoded, forKey: Self.bypassReleaseKey)
            }
            if let etag = http.value(forHTTPHeaderField: "ETag"), !etag.isEmpty {
                defaults.set(etag, forKey: Self.bypassETagKey)
            } else {
                defaults.removeObject(forKey: Self.bypassETagKey)
            }
            return .verified(resolved)
        } catch {
            return fallback
        }
    }

    private func refreshCatalogue() async throws -> Snapshot {
        let cacheKey = Self.hexDigest(Data(primary.absoluteString.utf8))
        let cacheURL = cacheDirectory.appendingPathComponent("\(cacheKey).json")
        nextRefreshID += 1
        let refreshID = nextRefreshID
        do {
            let data: Data
            do {
                let primary = try await fetchManifest(from: primary)
                _ = try Self.decodeManifest(primary)
                data = primary
            } catch {
                try Task.checkCancellation()
                guard let mirror else { throw error }
                data = try await fetchManifest(from: mirror)
            }
            let tweaks = try Self.decodeManifest(data)
            try Task.checkCancellation()
            if let latestSuccessfulRefresh, latestSuccessfulRefresh.id > refreshID {
                return Snapshot(tweaks: latestSuccessfulRefresh.tweaks, isCached: false)
            }
            try writeToCache(data, at: cacheURL)
            latestSuccessfulRefresh = (refreshID, tweaks)
            return Snapshot(tweaks: tweaks, isCached: false)
        } catch {
            try Task.checkCancellation()
            guard let data = try? Data(contentsOf: cacheURL),
                  let tweaks = try? Self.decodeManifest(data) else {
                throw error
            }
            return Snapshot(tweaks: tweaks, isCached: true)
        }
    }

    func substrateFramework() async throws -> [String: Data] {
        let source = URL(string: "https://raw.githubusercontent.com/asdfzxcvbn/pyzule-rw/73d1495eff77c3d80617fae7cb5e07a97e3fa35b/cyan/extras/CydiaSubstrate.framework/")!
        let checksums = [
            "CydiaSubstrate": "bca859c9413cb85ca0d3ecfca494c61d67e4acd5846660e618526a152963965b",
            "Info.plist": "0ebfa285140432c6a5a713a186c3049dd87ce6fc97f46be7b6872332773e408d",
            "LICENSE": "ac3842df55783a43c093806730c480cecdd3c011dfb7fd001ec1ed5258fb0c08"
        ]
        let folder = cacheDirectory.appendingPathComponent("ElleKit-73d1495", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var framework: [String: Data] = [:]
        for (name, checksum) in checksums {
            try Task.checkCancellation()
            let cached = folder.appendingPathComponent(name)
            if let bytes = try? Self.readArtifact(from: cached), Self.hexDigest(bytes) == checksum {
                framework[name] = bytes
                continue
            }
            let (download, response) = try await session.download(for: request(for: source.appendingPathComponent(name)))
            guard Self.validResponse(response), let bytes = try? Self.readArtifact(from: download),
                  Self.hexDigest(bytes) == checksum else { throw CatalogError.invalidArtifact("ElleKit") }
            try bytes.write(to: cached, options: .atomic)
            framework[name] = bytes
        }
        return framework
    }

    func cachedArtifacts(for tweak: V3Tweak) async throws -> [URL] {
        guard Self.validDigest(tweak.sha256), Self.isHTTPS(tweak.downloadURL) else {
            throw CatalogError.invalidArtifact(tweak.name)
        }

        let digest = tweak.sha256.lowercased()
        let folder = cacheDirectory.appendingPathComponent(Self.hexDigest(Data(tweak.id.utf8)))
            .appendingPathComponent(digest)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let cachedURL = folder.appendingPathComponent("Bundle.zip")
        if let data = try? Self.readArtifact(from: cachedURL), Self.hexDigest(data) == digest {
            return try await unpack(data, archive: cachedURL, for: tweak)
        }

        let (downloadURL, response) = try await session.download(for: request(for: tweak.downloadURL))
        guard Self.validResponse(response), let data = try? Self.readArtifact(from: downloadURL),
              Self.hexDigest(data) == digest else {
            throw CatalogError.invalidArtifact(tweak.name)
        }
        try Task.checkCancellation()
        try writeToCache(data, at: cachedURL)
        return try await unpack(data, archive: cachedURL, for: tweak)
    }

    private func unpack(_ data: Data, archive: URL, for tweak: V3Tweak) async throws -> [URL] {
        if tweak.rawDylib {
            let folder = archive.deletingLastPathComponent().appendingPathComponent("Files")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let output = folder.appendingPathComponent("\(tweak.id).dylib")
            try data.write(to: output, options: .atomic)
            return [output]
        }
        // Original catalogs provided a single dylib directly.
        if tweak.version == nil, tweak.kind == .dylib {
            let output = archive.deletingLastPathComponent().appendingPathComponent(tweak.sha256.lowercased() + ".dylib")
            try data.write(to: output, options: .atomic)
            return [output]
        }
        let folder = archive.deletingLastPathComponent().appendingPathComponent("Files")
        let scratch = archive.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let files = FileManager.default
        try files.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: scratch) }
        let unzip = URL(fileURLWithPath: "/usr/bin/unzip")
        let listing = try await V3IPAExport.runData(unzip, name: "Tweak ZIP", arguments: ["-Z1", archive.path],
                                                      in: scratch, captureLimit: 32 * 1024)
        let paths = String(decoding: listing, as: UTF8.self).split(separator: "\n")
            .filter { !$0.hasPrefix("__MACOSX/") && $0.split(separator: "/").last != ".DS_Store" }
            .map(String.init)
        let entries = paths.filter { !$0.hasSuffix("/") }.map { path in
            (path: path, parts: path.split(separator: "/", omittingEmptySubsequences: false))
        }
        let wrapper = entries.first.flatMap { $0.parts.count == 2 ? $0.parts[0] : nil }
        guard !entries.isEmpty, paths.count <= 65,
              paths.filter({ $0.hasSuffix("/") }).allSatisfy({ path in
                  wrapper.map { path == String($0) + "/" } ?? false
              }),
              entries.allSatisfy({ entry in
                  entry.parts.count == (wrapper == nil ? 1 : 2)
                      && (wrapper == nil || entry.parts.first == wrapper)
                      && entry.parts.allSatisfy(Self.isArchiveName)
              }) else { throw CatalogError.invalidBundleLayout(tweak.name) }
        let names = entries.compactMap { $0.parts.last.map(String.init) }
        guard Set(names.map { $0.lowercased() }).count == names.count else {
            throw CatalogError.invalidBundleLayout(tweak.name)
        }

        let dylibs = names.filter { $0.hasSuffix(".dylib") }
        let expectedDylibs = tweak.kind == .dylib || tweak.kind == .both
        guard expectedDylibs == !dylibs.isEmpty,
              tweak.kind.runsScript == names.contains("main.py") else {
            throw CatalogError.invalidBundleLayout(tweak.name)
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        var bytesRemaining = Self.maximumArtifactBytes
        for (entry, name) in zip(entries, names) {
            guard bytesRemaining > 0 else { throw CatalogError.invalidArtifact(tweak.name) }
            let contents = try await V3IPAExport.runData(unzip, name: "Tweak ZIP",
                arguments: ["-p", archive.path, entry.path], in: scratch, captureLimit: bytesRemaining,
                outputURL: scratch.appendingPathComponent("entry"))
            bytesRemaining -= contents.count
            try contents.write(to: folder.appendingPathComponent(name), options: .atomic)
        }
        return (dylibs + (tweak.kind.runsScript ? ["main.py"] : [])).map { folder.appendingPathComponent($0) }
    }

    private static func isArchiveName(_ name: Substring) -> Bool {
        name.utf8.count < 128 && name.first?.isASCII == true
            && name.first?.isLetter == true && name.utf8.allSatisfy(isASCIIFilenameByte)
    }

    private static func isASCIIFilenameByte(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
            || byte == 45 || byte == 46 || byte == 95
    }

    private func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("FnMacAssistant", forHTTPHeaderField: "User-Agent")
        return request
    }

    private func fetchManifest(from url: URL) async throws -> Data {
        guard Self.isHTTPS(url) else {
            throw CatalogError.invalidResponse
        }
        let (data, response) = try await session.data(for: request(for: url))
        guard Self.validResponse(response), data.count <= Self.maximumManifestBytes else {
            throw CatalogError.invalidResponse
        }
        return data
    }

    private func writeToCache(_ data: Data, at url: URL) throws {
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private static func readArtifact(from url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, size > 0, size <= maximumArtifactBytes else {
            throw CatalogError.invalidResponse
        }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    private static func decodeManifest(_ data: Data) throws -> [V3Tweak] {
        guard data.count <= maximumManifestBytes else {
            throw CatalogError.invalidManifest
        }
        let tweaks = try JSONDecoder().decode(Manifest.self, from: data).tweaks
        guard !tweaks.isEmpty else { throw CatalogError.invalidManifest }
        var ids = Set<String>()
        for tweak in tweaks {
            guard !tweak.id.isEmpty, !tweak.name.isEmpty, !(tweak.version ?? tweak.revision ?? "").isEmpty,
                  ids.insert(tweak.id).inserted, validDigest(tweak.sha256), isHTTPS(tweak.downloadURL) else {
                throw CatalogError.invalidManifest
            }
        }
        return tweaks
    }

    private static func validResponse(_ response: URLResponse) -> Bool {
        guard let response = response as? HTTPURLResponse, let url = response.url else {
            return false
        }
        return (200...299).contains(response.statusCode) && isHTTPS(url)
    }

    private static func isHTTPS(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host != nil && url.user == nil && url.password == nil
    }

    private static func validDigest(_ digest: String) -> Bool {
        digest.utf8.count == 64 && digest.utf8.allSatisfy(isHexDigit)
    }

    private static func isHexDigit(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
    }

    private static func hexDigest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
