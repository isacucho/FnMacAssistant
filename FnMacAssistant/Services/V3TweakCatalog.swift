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

struct V3SupplementalTweak: Sendable {
    let id: String
    let name: String
    let version: String
    let authors: [String]
    let description: String
    let kind: V3Tweak.Kind
    let downloadURL: URL?
    let sha256: String?
    let requiresSubstrate: Bool

    var tweak: V3Tweak? {
        guard let downloadURL, downloadURL.scheme?.lowercased() == "https", downloadURL.host != nil,
              downloadURL.user == nil, downloadURL.password == nil,
              let sha256, sha256.count == 64, sha256.allSatisfy(\.isHexDigit) else { return nil }
        return V3Tweak(id: id, name: name, description: description, version: version, revision: nil,
                       kind: kind, downloadURL: downloadURL, sha256: sha256, authors: authors,
                       requiresSubstrate: requiresSubstrate, selectedByDefault: nil, deselectionWarning: nil)
    }

    static let entries: [V3SupplementalTweak] = [
        V3SupplementalTweak(
            id: "FnMacTweak",
            name: "FnMac Tweak",
            version: "44.11.2",
            authors: ["KohlerVG"],
            description: "Adds mouse aiming through a gyroscope proxy, with raw mouse input and key remapping for Fortnite on Mac.",
            kind: .dylib,
            downloadURL: nil,
            sha256: nil,
            requiresSubstrate: true
        )
    ]

    static func merged(into remote: [V3Tweak]) -> [V3Tweak] {
        var ids = Set(remote.map(\.id))
        return remote + entries.compactMap(\.tweak).filter { ids.insert($0.id).inserted }
    }
}

actor V3TweakCatalog {
    nonisolated static let defaultCacheDirectory = URL.applicationSupportDirectory
        .appending(path: "FnMacAssistant/Tweaks", directoryHint: .isDirectory)

    struct Snapshot: Sendable {
        let tweaks: [V3Tweak]
        let isCached: Bool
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
                return "The download for \(name) did not match the catalog."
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

    func refresh() async throws -> Snapshot {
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
            let tweaks = try V3SupplementalTweak.merged(into: Self.decodeManifest(data))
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
            return Snapshot(tweaks: V3SupplementalTweak.merged(into: tweaks), isCached: true)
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
