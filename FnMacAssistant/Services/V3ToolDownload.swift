import Darwin
import CryptoKit
import Foundation

nonisolated enum V3Tool: String, Sendable {
    case ipaTool, unfairPlay, sidelight

    var name: String {
        switch self {
        case .ipaTool: "IPATool"
        case .unfairPlay: "UnfairPlay"
        case .sidelight: "Sidelight"
        }
    }

    var repository: String {
        switch self {
        case .ipaTool: "majd/ipatool"
        case .unfairPlay: "DrWhax/unfairplay"
        case .sidelight: "second-light/Sidelight"
        }
    }

    var bundledVersion: String {
        switch self {
        case .ipaTool: V3ToolDownload.ipatoolVersion
        case .unfairPlay: V3ToolDownload.unfairPlayVersion
        case .sidelight: V3ToolDownload.sidelightVersion
        }
    }

    var author: String { String(repository.prefix { $0 != "/" }) }
    var githubURL: URL { URL(string: "https://github.com/\(repository)")! }
}

actor V3ToolDownload {
    nonisolated static let ipatoolVersion = "2.8.1"
    nonisolated static let unfairPlayVersion = "0.4.0"
    nonisolated static let unfairPlaySHA256 = "af21629eca8df7c9c1a161759a2fcc30ccb2393374184e103f338e864aac37cf"
    private static let unfairPlayAsset = "unfairplay-v0.4.0-darwin-arm64"
    private static let unfairPlayArchiveSHA256 = "98e7df0dfcc07f984bddf8afac7a260b8dbbf96646de529461c78d17d0d4bd51"
    nonisolated static let sidelightVersion = "1.0.0"

    private static let assetName = "ipatool-\(ipatoolVersion)-macos-arm64"
    private static let assetURL = URL(
        string: "https://github.com/majd/ipatool/releases/download/v\(ipatoolVersion)/\(assetName).tar.gz"
    )!
    nonisolated static let ipaToolSHA256 = "3c84c92cb2fd9d733763decaae96b4199d394d03f0e299e600d16ae894f24b53"
    private static let assetSHA256 = "3ad673375ea6bc479df0340df03950c3f6669ab554466b05e4bb99b3369d0dd2"
    private static let sidelightAssetURL = URL(
        string: "https://github.com/second-light/Sidelight/releases/download/v\(sidelightVersion)/sidelight-cli-macos-universal"
    )!
    nonisolated static let sidelightSHA256 = "4755da1094f20f6e816a695c227d061ea2061e2725df4923fe4d2388c2feeed4"
    nonisolated private static let maximumArchiveBytes = 32 * 1_048_576
    private let session: URLSession

    enum InstallError: LocalizedError {
        case invalidLocation
        case invalidDownload(String)
        case modifiedExecutable
        case noCompatibleRelease(String)

        var errorDescription: String? {
            switch self {
            case .invalidLocation:
                return "Choose a folder where FnMacAssistant can install IPATool."
            case .modifiedExecutable:
                return "The executable has changed since FnMacAssistant downloaded it. Update it manually."
            case .noCompatibleRelease(let name):
                return "GitHub didn’t provide a compatible, verified \(name) release."
            case .invalidDownload(let name):
                return "The \(name) download did not match the pinned release."
            }
        }
    }

    init(session: URLSession = .shared) {
        self.session = session
    }

    func ipaDownloadSize() async throws -> Int64? {
        let endpoint = URL(string: "https://api.github.com/repos/majd/ipatool/releases/tags/v\(Self.ipatoolVersion)")!
        let (data, _) = try await session.data(for: URLRequest(url: endpoint, timeoutInterval: 12))
        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        return release.assets.first { $0.browser_download_url == Self.assetURL }?.size
    }

    func installIPATool(to destination: URL, progress: @escaping @Sendable (Double?) -> Void) async throws -> URL {
        guard destination.isFileURL, destination.lastPathComponent == "ipatool" else {
            throw InstallError.invalidLocation
        }

        let request = URLRequest(url: Self.assetURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        let staging = try makeStagingDirectory(in: destination.deletingLastPathComponent(), name: "ipatool")
        defer { try? FileManager.default.removeItem(at: staging) }
        let download = staging.appendingPathComponent("Download")
        try await downloadFile(request, to: download, name: "IPATool", progress: progress)
        let installed = try installArchive(at: download, to: destination)
        await saveLicenses(for: .ipaTool, version: Self.ipatoolVersion)
        return installed
    }

    func installUnfairPlay(to destination: URL) async throws -> URL {
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try verifiedBytes(at: destination, sha256: Self.unfairPlaySHA256, name: "UnfairPlay")
            return destination
        }
        let url = URL(string: "https://github.com/DrWhax/unfairplay/releases/download/v0.4.0/\(Self.unfairPlayAsset).tar.gz")!
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        let download = try await downloadArchive(request, name: "UnfairPlay")
        defer { try? FileManager.default.removeItem(at: download) }
        let installed = try extractBinary(at: download, to: destination, member: "\(Self.unfairPlayAsset)/unfairplay",
                                          archiveSHA256: Self.unfairPlayArchiveSHA256, name: "UnfairPlay",
                                          binarySHA256: Self.unfairPlaySHA256)
        await saveLicenses(for: .unfairPlay, version: Self.unfairPlayVersion)
        return installed
    }

    private func downloadArchive(_ request: URLRequest, name: String) async throws -> URL {
        ToolConsole.log(name, "Downloading tool")
        let (download, response) = try await session.download(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              http.url?.scheme == "https" else {
            try? FileManager.default.removeItem(at: download)
            throw InstallError.invalidDownload(name)
        }
        return download
    }

    func installArchive(at archive: URL, to destination: URL) throws -> URL {
        try extractBinary(at: archive, to: destination, member: "bin/\(Self.assetName)",
                          archiveSHA256: Self.assetSHA256, name: "IPATool")
    }

    private func extractBinary(
        at archive: URL, to destination: URL, member: String, archiveSHA256: String,
        name: String, binarySHA256: String? = nil, replacingDigest: String? = nil
    ) throws -> URL {
        let fileManager = FileManager.default
        ToolConsole.log(name, "Verifying archive checksum")
        let bytes = try verifiedBytes(at: archive, sha256: archiveSHA256, name: name)
        let staging = try makeStagingDirectory(in: destination.deletingLastPathComponent(),
                                               name: destination.lastPathComponent)
        defer { try? fileManager.removeItem(at: staging) }

        let pinnedArchive = staging.appendingPathComponent("Release.tar.gz")
        try bytes.write(to: pinnedArchive)
        let stagedBinary = staging.appendingPathComponent(destination.lastPathComponent)
        guard fileManager.createFile(atPath: stagedBinary.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw InstallError.invalidDownload(name)
        }
        let output = try FileHandle(forWritingTo: stagedBinary)
        defer { try? output.close() }

        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xOzf", pinnedArchive.path, member]
        tar.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        tar.standardOutput = output
        tar.standardError = FileHandle.nullDevice
        try tar.runLogged(name, "Extract tool archive")
        tar.waitUntilExit()

        let binarySize = try stagedBinary.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard tar.terminationStatus == 0, let binarySize, binarySize > 0 else {
            throw InstallError.invalidDownload(name)
        }
        if let binarySHA256 {
            _ = try verifiedBytes(at: stagedBinary, sha256: binarySHA256, name: name)
        }
        try Task.checkCancellation()
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stagedBinary.path)
        try publish(stagedBinary, to: destination, replacingDigest: replacingDigest)
        return destination
    }

    func installSidelight(
        to directory: URL,
        progress: @escaping @Sendable (Double?) -> Void
    ) async throws -> URL {
        guard directory.isFileURL else {
            throw InstallError.invalidLocation
        }

        let fileManager = FileManager.default
        let destination = directory.appendingPathComponent("sidelight-cli")
        if fileManager.fileExists(atPath: destination.path) {
            _ = try verifiedBytes(at: destination, sha256: Self.sidelightSHA256, name: "Sidelight")
            return destination
        }

        let request = URLRequest(url: Self.sidelightAssetURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        let staging = try makeStagingDirectory(in: directory, name: "sidelight")
        defer { try? fileManager.removeItem(at: staging) }
        let download = staging.appendingPathComponent("Download")
        try await downloadFile(request, to: download, name: "Sidelight", progress: progress)
        let bytes = try verifiedBytes(at: download, sha256: Self.sidelightSHA256, name: "Sidelight")
        try Task.checkCancellation()

        let binary = staging.appendingPathComponent(destination.lastPathComponent)
        try bytes.write(to: binary, options: .withoutOverwriting)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        try Task.checkCancellation()
        do {
            try fileManager.linkItem(at: binary, to: destination)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            _ = try verifiedBytes(at: destination, sha256: Self.sidelightSHA256, name: "Sidelight")
        }
        await saveLicenses(for: .sidelight, version: Self.sidelightVersion)
        return destination
    }

    func installTweakPython(to destination: URL, progress: @escaping @Sendable (Double?) -> Void) async throws -> URL {
        let files = FileManager.default
        let staging = try makeStagingDirectory(in: destination.deletingLastPathComponent(), name: "python")
        defer { try? files.removeItem(at: staging) }
        let archive = staging.appendingPathComponent("Python.tar.gz")
        let asset = "cpython-3.11.18+20261211-aarch64-apple-darwin-install_only_stripped.tar.gz"
        let url = URL(string: "https://github.com/astral-sh/python-build-standalone/releases/download/20261211/\(asset)")!
        try await downloadFile(URLRequest(url: url, timeoutInterval: 60), to: archive, name: "Python", progress: progress)
        _ = try verifiedBytes(at: archive, sha256: "4b206adc9ae9d1e0cb8047e46321f441a1161f5aa894b9ec4a9aa2a48b7b120b",
                              name: "Python")
        _ = try await V3IPAExport.runData(URL(fileURLWithPath: "/usr/bin/tar"), name: "Python extraction",
            arguments: ["-xkf", archive.path, "--safe-writes", "--no-same-owner", "-C", staging.path],
            in: staging, timeout: .seconds(120))
        let extracted = staging.appendingPathComponent("python", isDirectory: true)
        guard let interpreter = await V3TweakPython.probe(V3TweakPython.executable(in: extracted), in: staging),
              interpreter.isSupported else { throw InstallError.invalidDownload("Python") }
        try Task.checkCancellation()
        try files.moveItem(at: extracted, to: destination)
        await saveLicenses(name: "Python", repository: "astral-sh/python-build-standalone", ref: "20261211")
        return V3TweakPython.executable(in: destination)
    }

    private struct RepositoryFile: Decodable {
        let name: String
        let type: String
    }

    private func saveLicenses(for tool: V3Tool, version: String) async {
        await saveLicenses(name: tool.name, repository: tool.repository, ref: "v\(version)")
    }

    private func saveLicenses(name: String, repository: String, ref: String) async {
        let destination = URL.applicationSupportDirectory
            .appending(path: "FnMacAssistant/ToolLicenses", directoryHint: .isDirectory)
            .appendingPathComponent(name, isDirectory: true)
            .appendingPathComponent(ref, isDirectory: true)
        do {
            let root = try await repositoryFiles(repository: repository, ref: ref)
            var paths = root.filter { $0.type == "file" && Self.isLicenseName($0.name) }.map(\.name)
            if let licenses = root.first(where: { $0.type == "dir" && $0.name.lowercased() == "licenses" }) {
                let entries = try await repositoryFiles(repository: repository, ref: ref, folder: licenses.name)
                paths += entries.filter { $0.type == "file" && Self.isSafeLicenseFilename($0.name) }
                    .map { licenses.name + "/" + $0.name }
            }
            guard !paths.isEmpty else { return }

            for path in paths {
                try Task.checkCancellation()
                let file = destination.appendingPathComponent(path)
                if FileManager.default.fileExists(atPath: file.path) { continue }
                let source = URL(string: "https://raw.githubusercontent.com/\(repository)/")!
                    .appendingPathComponent(ref).appendingPathComponent(path)
                let bytes = try await licenseData(from: source)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try bytes.write(to: file, options: .atomic)
            }
            ToolConsole.log(name, "Saved license notices to \(destination.path)")
        } catch is CancellationError {
        } catch {
            ToolConsole.log(name, "Could not save all license notices. \(error.localizedDescription)", failed: true)
        }
    }

    private func repositoryFiles(repository: String, ref: String, folder: String? = nil) async throws -> [RepositoryFile] {
        let base = URL(string: "https://api.github.com/repos/\(repository)/contents")!
        let url = folder.map { base.appendingPathComponent($0) } ?? base
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "ref", value: ref)]
        let data = try await licenseData(from: components.url!)
        return try JSONDecoder().decode([RepositoryFile].self, from: data)
    }

    private func licenseData(from url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("FnMacAssistant", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url?.scheme == "https",
              http.url?.host == url.host, (200...299).contains(http.statusCode),
              !data.isEmpty, data.count <= 1_048_576 else { throw URLError(.badServerResponse) }
        return data
    }

    private static func isLicenseName(_ name: String) -> Bool {
        guard isSafeLicenseFilename(name) else { return false }
        let stem = name.uppercased().split(whereSeparator: { "-_.".contains($0) }).first
        return stem.map { ["LICENSE", "LICENCE", "NOTICE", "NOTICES", "COPYING", "COPYRIGHT"].contains($0) } ?? false
    }

    private static func isSafeLicenseFilename(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count < 128 && !name.hasPrefix(".")
            && name.utf8.allSatisfy { byte in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                    || [45, 46, 95].contains(byte)
            }
    }

    private func downloadFile(
        _ request: URLRequest, to download: URL, name: String,
        progress: @escaping @Sendable (Double?) -> Void
    ) async throws {
        ToolConsole.log(name, "Downloading tool")
        let (responses, continuation) = AsyncThrowingStream<URLResponse, Error>.makeStream()
        let delegate = DownloadProgress(name: name, destination: download, continuation: continuation, onProgress: progress)
        let downloadSession = URLSession(configuration: session.configuration, delegate: delegate, delegateQueue: nil)
        defer { downloadSession.invalidateAndCancel() }
        let task = downloadSession.downloadTask(with: request)
        task.resume()
        var iterator = responses.makeAsyncIterator()
        guard let response = try await iterator.next() else { throw CancellationError() }
        progress(1)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              http.url?.scheme == "https" else {
            throw InstallError.invalidDownload(name)
        }
    }

    private final class DownloadProgress: NSObject, URLSessionDownloadDelegate {
        let name: String
        let destination: URL
        let continuation: AsyncThrowingStream<URLResponse, Error>.Continuation
        let onProgress: @Sendable (Double?) -> Void

        init(name: String, destination: URL, continuation: AsyncThrowingStream<URLResponse, Error>.Continuation,
             onProgress: @escaping @Sendable (Double?) -> Void) {
            self.name = name
            self.destination = destination
            self.continuation = continuation
            self.onProgress = onProgress
        }

        nonisolated func urlSession(
            _ session: URLSession, downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
        ) {
            guard totalBytesWritten <= V3ToolDownload.maximumArchiveBytes else {
                continuation.finish(throwing: InstallError.invalidDownload(name))
                downloadTask.cancel()
                return
            }
            let fraction = totalBytesExpectedToWrite > 0
                ? min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) : nil
            if totalBytesExpectedToWrite > 0 {
                let step = totalBytesWritten * 10 / totalBytesExpectedToWrite
                if step > (totalBytesWritten - bytesWritten) * 10 / totalBytesExpectedToWrite {
                    ToolConsole.log(name, "Download · \(step * 10)%")
                }
            }
            onProgress(fraction)
        }

        nonisolated func urlSession(
            _ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL
        ) {
            do {
                guard let response = downloadTask.response else { throw URLError(.badServerResponse) }
                try FileManager.default.moveItem(at: location, to: destination)
                continuation.yield(response)
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }

        nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            continuation.finish(throwing: error)
        }
    }

    private func makeStagingDirectory(in parent: URL, name: String) throws -> URL {
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return staging
    }

    struct Update: Sendable {
        let version: String
        let installedDigest: String?
    }

    private struct GitHubRelease: Decodable {
        let tag_name: String
        let assets: [Asset]

        struct Asset: Decodable {
            let name: String
            let digest: String?
            let size: Int64?
            let browser_download_url: URL
        }
    }

    func executableDigest(at url: URL, limit: Int = 128 * 1_048_576) throws -> String {
        try validateRegularFile(url, limit: limit, name: url.lastPathComponent)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        var total = 0
        while let bytes = try file.read(upToCount: 1_048_576), !bytes.isEmpty {
            total += bytes.count
            guard total <= limit else { throw InstallError.modifiedExecutable }
            hash.update(data: bytes)
        }
        guard total > 0 else { throw InstallError.modifiedExecutable }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func update(_ tool: V3Tool, at destination: URL, installedDigest: String, version installedVersion: String?) async throws -> Update {
        guard try executableDigest(at: destination) == installedDigest else { throw InstallError.modifiedExecutable }

        let endpoint = URL(string: "https://api.github.com/repos/\(tool.repository)/releases/latest")!
        var request = URLRequest(url: endpoint, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.host == "api.github.com", data.count <= 1_048_576 else {
            throw InstallError.noCompatibleRelease(tool.name)
        }
        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        let version = String(release.tag_name.dropFirst())
        guard release.tag_name.first == "v",
              version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil else {
            throw InstallError.noCompatibleRelease(tool.name)
        }
        let currentVersion = installedVersion ?? tool.bundledVersion
        if version.compare(currentVersion, options: .numeric) != .orderedDescending {
            return Update(version: currentVersion, installedDigest: nil)
        }

        let name: String
        let member: String?
        switch tool {
        case .ipaTool:
            let binary = "ipatool-\(version)-macos-arm64"
            name = "\(binary).tar.gz"
            member = "bin/\(binary)"
        case .unfairPlay:
            let folder = "unfairplay-\(release.tag_name)-darwin-arm64"
            name = "\(folder).tar.gz"
            member = "\(folder)/unfairplay"
        case .sidelight:
            name = "sidelight-cli-macos-universal"
            member = nil
        }
        let releaseURL = URL(string: "https://github.com/\(tool.repository)/releases/download/\(release.tag_name)/\(name)")!
        guard let asset = release.assets.first(where: { $0.name == name }),
              asset.browser_download_url == releaseURL, let assetDigest = asset.digest, assetDigest.hasPrefix("sha256:"),
              assetDigest.dropFirst(7).range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil else {
            throw InstallError.noCompatibleRelease(tool.name)
        }

        let download = try await downloadArchive(URLRequest(url: releaseURL, timeoutInterval: 60), name: tool.name)
        defer { try? FileManager.default.removeItem(at: download) }
        let checksum = String(assetDigest.dropFirst(7))
        if let member {
            _ = try extractBinary(at: download, to: destination, member: member,
                                  archiveSHA256: checksum, name: tool.name, replacingDigest: installedDigest)
        } else {
            let bytes = try verifiedBytes(at: download, sha256: checksum, name: tool.name)
            let staging = try makeStagingDirectory(in: destination.deletingLastPathComponent(), name: tool.rawValue)
            defer { try? FileManager.default.removeItem(at: staging) }
            let binary = staging.appendingPathComponent("sidelight-cli")
            try bytes.write(to: binary, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
            try publish(binary, to: destination, replacingDigest: installedDigest)
        }
        let newDigest = try executableDigest(at: destination)
        await saveLicenses(for: tool, version: version)
        return Update(version: version, installedDigest: newDigest)
    }

    private func publish(_ binary: URL, to destination: URL, replacingDigest: String?) throws {
        try Task.checkCancellation()
        guard let replacingDigest else {
            try FileManager.default.linkItem(at: binary, to: destination)
            return
        }
        guard try executableDigest(at: destination) == replacingDigest else { throw InstallError.modifiedExecutable }
        // Both paths are on the same volume. Rename publishes the verified file atomically.
        guard rename(binary.path, destination.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined()
    }

    private func verifiedBytes(at url: URL, sha256: String, name: String) throws -> Data {
        try validateRegularFile(url, limit: Self.maximumArchiveBytes, name: name)
        let bytes = try Data(contentsOf: url)
        guard bytes.count <= Self.maximumArchiveBytes, digest(bytes) == sha256 else { throw InstallError.invalidDownload(name) }
        return bytes
    }

    private func validateRegularFile(_ url: URL, limit: Int, name: String) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, size > 0, size <= limit else {
            throw InstallError.invalidDownload(name)
        }
    }
}

nonisolated enum IPAToolHomebrew {
    enum InstallError: Error { case failed }

    enum Command: String { case install, upgrade }

    private static var executables: [URL] {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static var executable: URL? { executables.first }

    static func owner(of tool: URL) -> URL? {
        let resolved = tool.resolvingSymlinksInPath()
        return executables.first { brew in
            let bin = brew.deletingLastPathComponent()
            let formula = bin.deletingLastPathComponent().appendingPathComponent("Cellar/ipatool")
            // A manually installed binary can also live in /usr/local/bin.
            return resolved.path.hasPrefix(formula.resolvingSymlinksInPath().path + "/")
                && bin.appendingPathComponent("ipatool").resolvingSymlinksInPath() == resolved
        }
    }

    struct Package: Sendable {
        let cache: URL
        let bytes: Int64

        func progress() -> Double? {
            let partial = cache.appendingPathExtension("incomplete")
            guard let size = try? partial.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size > 0, size < bytes else { return nil }
            return Double(size) / Double(bytes)
        }
    }

    // Ask brew which bottle it selected, including the architecture and macOS release.
    static func package(using brew: URL) async throws -> Package? {
        let process = Process()
        let output = Pipe()
        process.executableURL = brew
        process.arguments = ["--cache", "--formula", "ipatool"]
        process.standardOutput = output
        process.standardInput = FileHandle.nullDevice
        try process.runLogged("Homebrew", "Check IPATool package")
        let path = String(decoding: try output.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        process.waitUntilExit()
        guard process.terminationStatus == 0, path.hasPrefix("/"),
              let tag = path.components(separatedBy: ".bottle.").first?.split(separator: ".").last else { return nil }

        struct Formula: Decodable {
            struct Bottle: Decodable { let stable: Stable }
            struct Stable: Decodable { let files: [String: File] }
            struct File: Decodable { let url: URL }
            let bottle: Bottle
        }
        let endpoint = URL(string: "https://formulae.brew.sh/api/formula/ipatool.json")!
        let (data, _) = try await URLSession.shared.data(for: URLRequest(url: endpoint, timeoutInterval: 12))
        let formula = try JSONDecoder().decode(Formula.self, from: data)
        guard let url = formula.bottle.stable.files[String(tag)]?.url,
              url.scheme == "https", url.host == "ghcr.io" else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = "HEAD"
        // Anonymous access for public Homebrew bottles.
        request.setValue("Bearer QQ==", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let length = http.value(forHTTPHeaderField: "Content-Length"),
              let bytes = Int64(length), bytes > 0 else { return nil }
        return Package(cache: URL(fileURLWithPath: path), bytes: bytes)
    }

    static func run(_ command: Command, using brew: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = brew
            let formula = "ipatool"
            process.arguments = [command.rawValue, formula]
            process.standardInput = FileHandle.nullDevice
            process.terminationHandler = { result in
                let tool = brew.deletingLastPathComponent().appendingPathComponent(formula)
                if result.terminationStatus == 0 && FileManager.default.isExecutableFile(atPath: tool.path) {
                    continuation.resume(returning: tool)
                } else {
                    continuation.resume(throwing: InstallError.failed)
                }
            }
            do {
                try process.runLogged("Homebrew", "\(command == .install ? "Install" : "Upgrade") IPATool", captureStages: true)
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}
