import Darwin
import Foundation

actor V3IPAArchive {
    static let shared = V3IPAArchive()

    struct Metadata: Equatable, Sendable {
        let version: String
        let build: String?
    }

    enum ArchiveError: LocalizedError {
        case notRegularIPA
        case unreadableArchive
        case invalidFortniteMetadata
        case unsafeCacheDirectory
        case inspectionLimit
        case inspectionTimedOut

        var errorDescription: String? {
            switch self {
            case .notRegularIPA:
                "Select a regular IPA file."
            case .unreadableArchive:
                "This IPA could not be read."
            case .invalidFortniteMetadata:
                "The IPA must contain one Fortnite app with valid version and executable metadata."
            case .unsafeCacheDirectory:
                "FnMacAssistant could not access a private IPA cache directory."
            case .inspectionLimit:
                "The IPA exceeded the archive inspection limit."
            case .inspectionTimedOut:
                "Reading the IPA took too long."
            }
        }
    }

    private let directoryOverride: URL?
    private let files = FileManager.default
    private let maximumListingSize = 512 * 1024
    private let maximumPropertyListSize = 1024 * 1024

    init(directory: URL? = nil) {
        directoryOverride = directory
    }

    /// Reads only bundle metadata and entry names. The installer must validate the full archive before extraction.
    func inspect(_ source: URL, expectedBundleID: String = "com.epicgames.FortniteGame") throws -> Metadata {
        let hasAccess = source.startAccessingSecurityScopedResource()
        defer { if hasAccess { source.stopAccessingSecurityScopedResource() } }
        return try inspectRegularIPA(source, expectedBundleID: expectedBundleID)
    }

    func stage(_ source: URL) throws -> (url: URL, metadata: Metadata) {
        let directory = try privateDirectory()
        return try copyAndInspect(source, in: directory)
    }

    @discardableResult
    func pin(_ source: URL) throws -> Metadata {
        let directory = try privateDirectory()
        let staged = try copyAndInspect(source, in: directory)
        defer { try? files.removeItem(at: staged.url) }

        let destination = directory.appendingPathComponent("pinned.ipa")
        try staged.url.withUnsafeFileSystemRepresentation { sourcePath in
            try destination.withUnsafeFileSystemRepresentation { destinationPath in
                guard let sourcePath, let destinationPath else { throw ArchiveError.unsafeCacheDirectory }
                guard rename(sourcePath, destinationPath) == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
            }
        }
        return staged.metadata
    }

    func pinned() throws -> (url: URL, metadata: Metadata)? {
        let url = try privateDirectory().appendingPathComponent("pinned.ipa")
        do {
            return (url, try inspectRegularIPA(url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func copyAndInspect(_ source: URL, in directory: URL) throws -> (url: URL, metadata: Metadata) {
        let hasAccess = source.startAccessingSecurityScopedResource()
        defer { if hasAccess { source.stopAccessingSecurityScopedResource() } }
        try requireRegularIPA(source)

        let staged = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("ipa")
        do {
            try files.copyItem(at: source, to: staged)
            let metadata = try inspectRegularIPA(staged)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
            return (staged, metadata)
        } catch {
            try? files.removeItem(at: staged)
            throw error
        }
    }

    private func privateDirectory() throws -> URL {
        let directory: URL
        if let directoryOverride {
            directory = directoryOverride
        } else {
            let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            directory = support.appendingPathComponent("FnMacAssistant/IPA", isDirectory: true)
        }
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard directory.standardizedFileURL.resolvingSymlinksInPath().path == directory.standardizedFileURL.path,
              let attributes = try? files.attributesOfItem(atPath: directory.path),
              attributes[.type] as? FileAttributeType == .typeDirectory,
              attributes[.ownerAccountID] as? NSNumber == NSNumber(value: geteuid()),
              let permissions = attributes[.posixPermissions] as? NSNumber,
              permissions.intValue & 0o077 == 0 else {
            throw ArchiveError.unsafeCacheDirectory
        }
        return directory
    }

    private func requireRegularIPA(_ url: URL) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "ipa" else { throw ArchiveError.notRegularIPA }
        let attributes = try files.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw ArchiveError.notRegularIPA }
    }

    private func inspectRegularIPA(_ url: URL, expectedBundleID: String = "com.epicgames.FortniteGame") throws -> Metadata {
        try requireRegularIPA(url)

        let listings = try unzip(["-Z1", url.path, "Payload/*.app/Info.plist"], limit: maximumListingSize)
        let lines = String(decoding: listings, as: UTF8.self).split(separator: "\n")
        let candidates = lines.filter { line in
            let components = line.split(separator: "/", omittingEmptySubsequences: false)
            return components.count == 3 && components[0] == "Payload" && components[1].hasSuffix(".app") &&
                Self.isZipLiteral(components[1]) && components[2] == "Info.plist"
        }
        guard candidates.count == 1, let plist = candidates.first else {
            throw ArchiveError.invalidFortniteMetadata
        }

        let data = try unzip(["-p", url.path, String(plist)], limit: maximumPropertyListSize)
        guard let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              info["CFBundleIdentifier"] as? String == expectedBundleID,
              let version = info["CFBundleShortVersionString"] as? String, Self.isVersion(version),
              let executable = info["CFBundleExecutable"] as? String, executable != "Info.plist",
              Self.isZipLiteral(executable[...]) else {
            throw ArchiveError.invalidFortniteMetadata
        }

        let executablePath = plist.dropLast("Info.plist".count) + executable
        let executableListing = try unzip(["-Z1", url.path, String(executablePath)], limit: maximumListingSize)
        guard String(decoding: executableListing, as: UTF8.self).split(separator: "\n") == [executablePath] else {
            throw ArchiveError.invalidFortniteMetadata
        }

        let build = info["CFBundleVersion"] as? String
        return Metadata(version: version, build: build.flatMap { Self.isVersion($0) ? $0 : nil })
    }

    private static func isZipLiteral(_ component: Substring) -> Bool {
        !component.isEmpty && component != "." && component != ".." && component.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) ||
                [32, 45, 46, 95].contains(byte)
        }
    }

    private static func isVersion(_ version: String) -> Bool {
        let segments = version.utf8.split(separator: 46, omittingEmptySubsequences: false)
        return !version.isEmpty && version.utf8.count <= 64 && segments.allSatisfy { segment in
            !segment.isEmpty && segment.allSatisfy { (48...57).contains($0) }
        }
    }

    private func unzip(_ arguments: [String], limit: Int) throws -> Data {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments
        process.environment = ["LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.runLogged("unzip", "Inspect IPA")

        let readHandle = pipe.fileHandleForReading
        defer {
            try? readHandle.close()
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }

        let deadline = ProcessInfo.processInfo.systemUptime + 15
        var descriptor = pollfd(fd: readHandle.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var data = Data()
        while true {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw ArchiveError.inspectionTimedOut }
            let ready = poll(&descriptor, 1, 250)
            if ready == 0 || ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { throw ArchiveError.unreadableArchive }

            let count = buffer.withUnsafeMutableBytes { read(descriptor.fd, $0.baseAddress, $0.count) }
            if count == 0 { break }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw ArchiveError.unreadableArchive }
            guard data.count + count <= limit else { throw ArchiveError.inspectionLimit }
            data.append(contentsOf: buffer.prefix(count))
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ArchiveError.unreadableArchive }
        return data
    }
}
