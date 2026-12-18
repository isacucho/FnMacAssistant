import Darwin
import Foundation

nonisolated struct V3TweakScriptFailure: LocalizedError {
    let script: URL
    let underlying: Error

    var errorDescription: String? { underlying.localizedDescription }
}

enum V3IPAExport {
    enum Failure: LocalizedError {
        case invalidTool(String)
        case toolFailed(String, detail: String? = nil)
        case notEnrolled(hostNote: String? = nil)
        case timeout(String)
        case invalidDestination
        case destinationChanged
        case invalidArchive
        case invalidDylibs

        var errorDescription: String? {
            switch self {
            case .invalidTool(let name):
                "Select an executable \(name) binary."
            case .toolFailed(let name, let detail):
                if let detail, !detail.isEmpty {
                    "\(name) couldn’t prepare this IPA: \(detail) Details are in the Tool Console."
                } else {
                    "\(name) couldn’t prepare this IPA. See the Tool Console for the tool’s output."
                }
            case .notEnrolled(let hostNote):
                if let hostNote {
                    "UnfairPlay is installed but not enrolled on this Mac, so it can’t decrypt App Store IPAs. Finish UnfairPlay Setup to enroll. \(hostNote)"
                } else {
                    "UnfairPlay is installed but not enrolled on this Mac, so it can’t decrypt App Store IPAs. Finish UnfairPlay Setup to enroll."
                }
            case .timeout(let name):
                "\(name) took too long to finish."
            case .invalidDestination:
                "Choose an IPA destination other than the source file."
            case .destinationChanged:
                "The export destination already exists or changed. Choose the destination again."
            case .invalidArchive:
                "The prepared archive couldn’t be verified."
            case .invalidDylibs:
                "Select unique, compatible ARM64 dylib files."
            }
        }
    }

    static func export(
        source: URL,
        to destination: URL,
        unfairPlay: URL?,
        dylibs: [URL] = [],
        substrate: [String: Data]? = nil,
        scripts: [URL] = [],
        python: URL? = nil,
        replaceExisting: Bool = false,
        directTemporaryOutput: Bool = false,
        onDecrypted: (() -> Void)? = nil
    ) async throws -> V3IPAArchive.Metadata {
        let files = FileManager.default
        guard source.isFileURL, destination.isFileURL, destination.pathExtension.lowercased() == "ipa",
              source.resolvingSymlinksInPath() != destination.resolvingSymlinksInPath() else {
            throw Failure.invalidDestination
        }
        let destinationAccess = destination.startAccessingSecurityScopedResource()
        defer { if destinationAccess { destination.stopAccessingSecurityScopedResource() } }
        let sourceAccess = source.startAccessingSecurityScopedResource()
        defer { if sourceAccess { source.stopAccessingSecurityScopedResource() } }

        let previousDestination = try FileIdentity.at(destination)
        if let previousDestination {
            guard replaceExisting else { throw Failure.destinationChanged }
            if let sourceIdentity = try FileIdentity.at(source), sourceIdentity.matchesFile(previousDestination) {
                throw Failure.invalidDestination
            }
        }

        let metadata = try await V3IPAArchive.shared.inspect(source)
        let directory = try makeStagingDirectory(in: destination.deletingLastPathComponent())
        defer { try? files.removeItem(at: directory) }

        if directTemporaryOutput, unfairPlay == nil || previousDestination != nil || !dylibs.isEmpty || substrate != nil || !scripts.isEmpty {
            throw Failure.invalidDestination
        }
        var completed = false
        let stagedIPA = directTemporaryOutput ? destination : directory.appendingPathComponent("Prepared.ipa")
        defer {
            if directTemporaryOutput && !completed { try? files.removeItem(at: stagedIPA) }
        }
        let allowStoreMetadata = unfairPlay == nil
        if let unfairPlay {
            try await decrypt(source, to: stagedIPA, using: unfairPlay, in: directory)
            _ = try await verifyArchive(stagedIPA, expected: metadata, in: directory)
            onDecrypted?()
        } else {
            try files.copyItem(at: source, to: stagedIPA)
            _ = try await verifyArchive(stagedIPA, expected: metadata, in: directory, allowStoreMetadata: true)
        }
        let prepared = try await applyScripts(scripts, python: python, to: stagedIPA,
                                              expected: metadata, in: directory, allowStoreMetadata: allowStoreMetadata)
        if !dylibs.isEmpty {
            try await injectDylibs(dylibs, substrate: substrate, into: prepared,
                                   expected: metadata, in: directory, allowStoreMetadata: allowStoreMetadata)
        }
        if !directTemporaryOutput {
            try await applyMacPlistTweaks(to: prepared, expected: metadata, in: directory,
                                         allowStoreMetadata: allowStoreMetadata)
        }

        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: prepared.path)
        try Task.checkCancellation()
        if directTemporaryOutput {
            completed = true
            return metadata
        }
        guard try FileIdentity.at(destination) == previousDestination else { throw Failure.destinationChanged }
        try prepared.withUnsafeFileSystemRepresentation { preparedPath in
            try destination.withUnsafeFileSystemRepresentation { destinationPath in
                guard let preparedPath, let destinationPath else { throw Failure.invalidDestination }
                let result = previousDestination == nil
                    ? renamex_np(preparedPath, destinationPath, UInt32(RENAME_EXCL))
                    : rename(preparedPath, destinationPath)
                guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            }
        }
        return metadata
    }

    private static func decrypt(_ source: URL, to destination: URL, using unfairPlay: URL, in directory: URL) async throws {
        try await V3UnfairPlayReadiness.requireEnrollment(unfairPlay, in: directory)
        let report = directory.appendingPathComponent("UnfairPlay.json")
        let decryption: Data
        do {
            decryption = try await runData(unfairPlay, name: "UnfairPlay", arguments: [
                "decrypt", "--input", source.path, "--output", destination.path,
                "--report", report.path, "--strip-account-data"
            ], in: directory, captureLimit: 1024 * 1024)
        } catch Failure.toolFailed(let name, let detail) {
            if detail?.contains("no saved enrollment models") == true {
                throw Failure.notEnrolled(hostNote: await V3UnfairPlayReadiness.hostNote(unfairPlay, in: directory))
            }
            let note = await V3UnfairPlayReadiness.hostNote(unfairPlay, in: directory)
            let combined = [detail, note].compactMap { $0 }.joined(separator: " ")
            throw Failure.toolFailed(name, detail: combined.isEmpty ? nil : combined)
        }
        guard let result = try? JSONDecoder().decode(DecryptionResult.self, from: decryption),
              result.accountDataStripped, result.encryptedImages > 0 else { throw Failure.invalidArchive }

        try? FileManager.default.removeItem(at: report)
    }

    private static let zipTool = URL(fileURLWithPath: "/usr/bin/zip")
    private static let unzip = URL(fileURLWithPath: "/usr/bin/unzip")
    private static let otool = URL(fileURLWithPath: "/usr/bin/otool")

    private struct DecryptionResult: Decodable {
        let accountDataStripped: Bool
        let encryptedImages: Int

        enum CodingKeys: String, CodingKey {
            case accountDataStripped = "AccountDataStripped"
            case encryptedImages = "EncryptedImages"
        }
    }

    private struct FileIdentity: Equatable {
        let device: Int32
        let inode: UInt64
        let size: Int64
        let modificationSeconds: Int
        let modificationNanoseconds: Int

        func matchesFile(_ other: Self) -> Bool {
            device == other.device && inode == other.inode
        }

        static func at(_ url: URL) throws -> Self? {
            try url.withUnsafeFileSystemRepresentation { path in
                guard let path else { throw Failure.invalidDestination }
                var file = stat()
                guard lstat(path, &file) == 0 else {
                    if errno == ENOENT { return nil }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                guard file.st_mode & S_IFMT == S_IFREG else { throw Failure.invalidDestination }
                return Self(device: file.st_dev, inode: file.st_ino, size: file.st_size,
                            modificationSeconds: file.st_mtimespec.tv_sec,
                            modificationNanoseconds: file.st_mtimespec.tv_nsec)
            }
        }
    }

    private static func makeStagingDirectory(in parent: URL) throws -> URL {
        let directory = parent.appendingPathComponent(".FnMacAssistant-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }

    static func applyScripts(_ scripts: [URL], python: URL?, to source: URL,
                             expected: V3IPAArchive.Metadata, in directory: URL,
                             allowStoreMetadata: Bool = false) async throws -> URL {
        guard !scripts.isEmpty else { return source }
        guard let python, await V3TweakPython.probe(python, in: directory)?.isSupported == true else {
            throw Failure.invalidTool("Python \(V3TweakPython.minimumVersionLabel) or later")
        }
        let files = FileManager.default
        var input = source
        for (index, script) in scripts.enumerated() {
            let output = directory.appendingPathComponent("Patched-\(index + 1).ipa")
            do {
                _ = try await runData(python, name: "Python tweak",
                    arguments: ["-E", "-s", "-B", script.path, "patch", input.path, output.path],
                    in: directory, logOutput: true)
                _ = try await verifyArchive(output, expected: expected, in: directory,
                                            allowStoreMetadata: allowStoreMetadata)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                throw V3TweakScriptFailure(script: script, underlying: error)
            }
            if input != source { try files.removeItem(at: input) }
            input = output
        }
        return input
    }

    // The caller owns the archive as staging output.
    static func applyMacPlistTweaks(to archive: URL, expected: V3IPAArchive.Metadata,
                                   in directory: URL, allowStoreMetadata: Bool) async throws {
        let layout = try await verifyArchive(archive, expected: expected, in: directory,
                                             allowStoreMetadata: allowStoreMetadata)
        let entry = layout.app + "Info.plist"
        let staging = directory.appendingPathComponent("MacPlist", isDirectory: true)
        let plist = staging.appendingPathComponent(entry)
        try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = try await runData(unzip, name: "IPA metadata", arguments: ["-p", archive.path, entry],
                                         in: staging, captureLimit: 1024 * 1024)
        guard let info = try PropertyListSerialization.propertyList(from: original, format: nil) as? [String: Any]
        else { throw Failure.invalidArchive }
        try original.write(to: plist)

        var commands = [String]()
        for key in ["UISupportsTrueScreenSizeOnMac", "UISupportsDocumentBrowser"] {
            if info[key] != nil { commands += ["-c", "Delete :\(key)"] }
            commands += ["-c", "Add :\(key) bool true"]
        }
        if info["MinimumOSVersion"] is String {
            commands += ["-c", "Set :MinimumOSVersion 10.0"]
        } else {
            if info["MinimumOSVersion"] != nil { commands += ["-c", "Delete :MinimumOSVersion"] }
            commands += ["-c", "Add :MinimumOSVersion string 10.0"]
        }
        _ = try await run(URL(fileURLWithPath: "/usr/libexec/PlistBuddy"), name: "PlistBuddy",
                          arguments: commands + [plist.path], in: staging)
        _ = try await run(zipTool, name: "IPA repackaging",
                          arguments: ["-q", "-X", "-nw", archive.path, entry], in: staging)
        let updated = try await runData(unzip, name: "IPA metadata", arguments: ["-p", archive.path, entry],
                                        in: staging, captureLimit: 1024 * 1024)
        guard updated == (try Data(contentsOf: plist)) else { throw Failure.invalidArchive }
    }

    private static func verifyArchive(
        _ archive: URL,
        expected: V3IPAArchive.Metadata,
        in directory: URL,
        allowStoreMetadata: Bool = false
    ) async throws -> (app: String, entries: Set<String>) {
        guard try await V3IPAArchive.shared.inspect(archive) == expected else { throw Failure.invalidArchive }
        let entries = try await run(unzip, name: "ZIP inspection", arguments: ["-Z1", archive.path],
                                    in: directory, captureLimit: 8 * 1024 * 1024)
        let paths = entries.split(separator: "\n").map(String.init)
        let foldedPaths = paths.map { $0.precomposedStringWithCanonicalMapping.lowercased() }
        guard Set(foldedPaths).count == paths.count, paths.allSatisfy({ isSafeArchivePath($0, allowStoreMetadata: allowStoreMetadata) }) else {
            throw Failure.invalidArchive
        }
        let detail = try await run(unzip, name: "ZIP inspection", arguments: ["-Zl", archive.path],
                                   in: directory, captureLimit: 8 * 1024 * 1024)
        guard !detail.split(separator: "\n").contains(where: { $0.first == "l" }) else {
            throw Failure.invalidArchive
        }
        _ = try await run(unzip, name: "ZIP integrity check", arguments: ["-tqq", archive.path], in: directory)
        guard let info = paths.first(where: {
            let parts = $0.split(separator: "/")
            return parts.count == 3 && parts[0] == "Payload" && parts[1].hasSuffix(".app") && parts[2] == "Info.plist"
        }) else {
            throw Failure.invalidArchive
        }
        return (String(info.dropLast("Info.plist".count)), Set(paths))
    }

    private static func isSafeArchivePath(_ path: String, allowStoreMetadata: Bool) -> Bool {
        let clean = path.hasSuffix("/") ? path.dropLast() : path[...]
        let components = clean.split(separator: "/", omittingEmptySubsequences: false)
        return !path.contains("\\") && !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            && components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && (allowStoreMetadata || $0.lowercased() != "sc_info") }
    }

    private static func stageDylibs(_ sources: [URL], in directory: URL) async throws -> [URL] {
        let folder = directory.appendingPathComponent("Dylibs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        var staged: [URL] = []
        var names = Set<String>()
        guard sources.count <= 8 else { throw Failure.invalidDylibs }
        for source in sources {
            let name = source.lastPathComponent
            guard source.isFileURL, source.pathExtension == "dylib", name.utf8.count < 128,
                  name.utf8.allSatisfy({ (45...46).contains($0) || (48...57).contains($0)
                      || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 }),
                  names.insert(name.lowercased()).inserted,
                  let attributes = try FileIdentity.at(source),
                  (1...64 * 1024 * 1024).contains(attributes.size) else { throw Failure.invalidDylibs }

            let stagedFile = folder.appendingPathComponent(name)
            try FileManager.default.copyItem(at: source, to: stagedFile)
            let header = try await run(otool, name: "Dylib validation", arguments: ["-arch", "arm64", "-hv", stagedFile.path],
                                       in: directory, captureLimit: 64 * 1024)
            guard header.split(whereSeparator: \.isWhitespace).contains("DYLIB") else { throw Failure.invalidDylibs }
            staged.append(stagedFile)
        }
        return staged
    }

    private static func injectDylibs(
        _ sources: [URL], substrate: [String: Data]?, into archive: URL,
        expected: V3IPAArchive.Metadata, in directory: URL, allowStoreMetadata: Bool
    ) async throws {
        let files = FileManager.default
        let layout = try await verifyArchive(archive, expected: expected, in: directory, allowStoreMetadata: allowStoreMetadata)
        let plistData = try await runData(unzip, name: "IPA metadata",
                                         arguments: ["-p", archive.path, layout.app + "Info.plist"],
                                         in: directory, captureLimit: 1024 * 1024)
        guard let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let executable = plist["CFBundleExecutable"] as? String else { throw Failure.invalidArchive }
        let executablePath = layout.app + executable
        let tweakFolder = layout.app + "Frameworks/FnMacOptional/"
        let reserved = String(tweakFolder.dropLast()).lowercased()
        guard allowStoreMetadata || !layout.entries.contains(where: {
            let path = $0.lowercased()
            return path == reserved || path.hasPrefix(reserved + "/")
        }) else { throw Failure.invalidArchive }

        let staging = directory.appendingPathComponent("Injection", isDirectory: true)
        try files.createDirectory(at: staging.appendingPathComponent(tweakFolder), withIntermediateDirectories: true)
        let binary = staging.appendingPathComponent(executablePath)
        _ = try await run(unzip, name: "IPA executable extraction",
                          arguments: ["-p", archive.path, executablePath], in: staging, outputURL: binary)
        let originalAdapters = if allowStoreMetadata {
            Set(try await linkedLibraries(in: binary, directory: staging)).intersection(V3AdapterLoader.paths)
        } else {
            Set<String>()
        }

        let libraries = try await stageDylibs(sources, in: directory)
        let links = libraries.map { V3AdapterLoader.optionalPrefix + $0.lastPathComponent }
        var newEntries = libraries.map { tweakFolder + $0.lastPathComponent }
        for (library, entry) in zip(libraries, newEntries) {
            try files.moveItem(at: library, to: staging.appendingPathComponent(entry))
        }
        if let substrate {
            newEntries += try await embedSubstrate(substrate, beside: newEntries, in: staging, folder: tweakFolder)
        }
        try Task.checkCancellation()
        try V3AdapterLoader.link(binary, additionalPaths: links, includeAdapters: false)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)

        // The IPA is still private staging output. Update only the changed entries.
        _ = try await run(zipTool, name: "IPA repackaging",
                          arguments: ["-q", "-X", archive.path, executablePath] + newEntries, in: staging)
        let modified = try await verifyArchive(archive, expected: expected, in: directory, allowStoreMetadata: allowStoreMetadata)
        guard modified.app == layout.app, modified.entries == layout.entries.union(newEntries) else {
            throw Failure.invalidArchive
        }

        let verifiedBinary = staging.appendingPathComponent("VerifyExecutable")
        _ = try await run(unzip, name: "IPA executable extraction",
                          arguments: ["-p", archive.path, executablePath], in: staging, outputURL: verifiedBinary)
        let dependencies = try await linkedLibraries(in: verifiedBinary, directory: staging)
        guard links.allSatisfy(dependencies.contains),
              Set(dependencies).intersection(V3AdapterLoader.paths) == originalAdapters else {
            throw Failure.invalidArchive
        }
    }

    private static func embedSubstrate(
        _ framework: [String: Data], beside libraries: [String], in staging: URL, folder: String
    ) async throws -> [String] {
        let frameworkPath = "CydiaSubstrate.framework/CydiaSubstrate"
        let bundledPath = "@loader_path/" + frameworkPath
        let oldPaths = ["/Library/Frameworks/" + frameworkPath, "@rpath/" + frameworkPath]
        let installNameTool = URL(fileURLWithPath: "/usr/bin/install_name_tool")
        for library in libraries {
            let url = staging.appendingPathComponent(library)
            let dependencies = try await linkedLibraries(in: url, directory: staging)
            let pathsToChange = oldPaths.filter(dependencies.contains)
            if !pathsToChange.isEmpty {
                let arguments = pathsToChange.flatMap { ["-change", $0, bundledPath] }
                _ = try await run(installNameTool, name: "Substrate linking",
                                  arguments: arguments + [url.path], in: staging)
            }
        }
        let frameworkFolder = folder + "CydiaSubstrate.framework/"
        try FileManager.default.createDirectory(at: staging.appendingPathComponent(frameworkFolder),
                                                withIntermediateDirectories: false)
        return try ["CydiaSubstrate", "Info.plist", "LICENSE"].map { name in
            guard let bytes = framework[name] else { throw Failure.invalidDylibs }
            let entry = frameworkFolder + name
            try bytes.write(to: staging.appendingPathComponent(entry), options: .withoutOverwriting)
            if name == "CydiaSubstrate" {
                try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                      ofItemAtPath: staging.appendingPathComponent(entry).path)
            }
            return entry
        }
    }

    private static func linkedLibraries(in executable: URL, directory: URL) async throws -> Set<String> {
        let dependencies = try await run(otool, name: "Dylib dependency verification",
                                         arguments: ["-arch", "arm64", "-L", executable.path],
                                         in: directory, captureLimit: 1024 * 1024)
        return Set(dependencies.split(separator: "\n").compactMap {
            $0.split(whereSeparator: \.isWhitespace).first.map(String.init)
        })
    }

    private static func run(
        _ tool: URL, name: String, arguments: [String], in directory: URL,
        captureLimit: Int = 0, outputURL: URL? = nil
    ) async throws -> String {
        let data = try await runData(tool, name: name, arguments: arguments, in: directory,
                                     captureLimit: captureLimit, outputURL: outputURL)
        return String(decoding: data, as: UTF8.self)
    }

    static func runData(
        _ tool: URL, name: String, arguments: [String], in directory: URL,
        captureLimit: Int = 0, outputURL: URL? = nil, logOutput: Bool = false,
        timeout: Duration = .seconds(1800)
    ) async throws -> Data {
        let files = FileManager.default
        guard tool.isFileURL, files.isExecutableFile(atPath: tool.path) else { throw Failure.invalidTool(name) }
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.currentDirectoryURL = directory
        let inherited = ProcessInfo.processInfo.environment
        process.environment = [
            "HOME": files.homeDirectoryForCurrentUser.path,
            "PATH": "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin",
            "TMPDIR": directory.path,
            "LC_ALL": "C"
        ]
        if let modelDirectory = inherited["UNFAIRPLAY_MODEL_DIR"] {
            process.environment?["UNFAIRPLAY_MODEL_DIR"] = modelDirectory
        }
        process.standardInput = FileHandle.nullDevice
        let errorTail = logOutput ? nil : StandardErrorTail()
        if let errorTail {
            process.standardError = errorTail.pipe
        } else {
            process.standardError = FileHandle.nullDevice
        }

        let stdout = outputURL ?? directory.appendingPathComponent(UUID().uuidString)
        guard files.createFile(atPath: stdout.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw Failure.invalidArchive
        }
        let writer = try FileHandle(forWritingTo: stdout)
        process.standardOutput = captureLimit > 0 || outputURL != nil ? writer : FileHandle.nullDevice
        defer { try? writer.close() }

        do {
            try process.runLogged(name, logOutput ? "Apply binary patch" : "Run export step", captureStages: logOutput)
        } catch {
            errorTail?.close()
            throw error
        }
        errorTail?.start()
        defer {
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while process.isRunning {
            try Task.checkCancellation()
            guard clock.now < deadline else { throw Failure.timeout(name) }
            if captureLimit > 0, try writer.offset() > UInt64(captureLimit) { throw Failure.invalidArchive }
            try await Task.sleep(for: .milliseconds(50))
        }
        let errorLines = errorTail?.finish() ?? []
        guard process.terminationStatus == 0 else {
            errorLines.suffix(12).forEach { ToolConsole.log(name, "stderr · \($0)", failed: true) }
            throw Failure.toolFailed(name, detail: errorLines.last.map { String($0.prefix(300)) })
        }
        guard captureLimit > 0 else { return Data() }
        guard try writer.offset() <= UInt64(captureLimit) else { throw Failure.invalidArchive }
        return try Data(contentsOf: stdout)
    }
}

final class StandardErrorTail: @unchecked Sendable {
    static let limit = 16 * 1024
    let pipe = Pipe()
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private var buffer = Data()
    private var truncated = false

    func start() {
        let reader = pipe.fileHandleForReading
        DispatchQueue.global(qos: .utility).async { [self] in
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                lock.lock()
                buffer.append(chunk)
                if buffer.count > Self.limit {
                    buffer.removeFirst(buffer.count - Self.limit)
                    truncated = true
                }
                lock.unlock()
            }
            done.signal()
        }
    }

    func close() {
        try? pipe.fileHandleForWriting.close()
        try? pipe.fileHandleForReading.close()
    }

    func finish() -> [String] {
        _ = done.wait(timeout: .now() + 2)
        lock.lock()
        let data = buffer
        let partial = truncated
        lock.unlock()
        var lines = String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { Self.redact(String($0)).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if partial, !lines.isEmpty { lines.removeFirst() }
        return lines
    }

    static func redact(_ line: String) -> String {
        var result = line.replacingOccurrences(of: #"\x1B\[[0-?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#,
                                             with: "<redacted>", options: .regularExpression)
        result = result.replacingOccurrences(
            of: #"(?i)\b(apple ?id|dsid|dsPersonId|account|user(name)?|password|token|purchaser)\b(["']?\s*[:=]\s*)("[^"]*"|'[^']*'|\S+)"#,
            with: "$1$3<redacted>", options: .regularExpression)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        result = result.replacingOccurrences(of: home, with: "~")
        return String(result.prefix(1024))
    }
}
