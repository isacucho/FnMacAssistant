import AppKit
import Darwin
import CryptoKit
import CoreServices
import UniformTypeIdentifiers

nonisolated struct DirectInstallError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

nonisolated struct V3CommandResult {
    let status: Int32
    let log: String
}

// V3Compatibility preparation and transactional placement adapted from FnMacInstaller.
nonisolated enum V3DirectInstall {
    static let fm = FileManager.default
    static let destination = URL(fileURLWithPath: "/Applications/Fortnite.app", isDirectory: true)
    static let wrapperID = "local.fnmacinstaller.fortnite"
    static let embeddedGamePath = "Contents/Resources/Fortnite.app"
    static let gameID = "com.epicgames.FortniteGame"
    static let installMarker = "FnMacAssistantDirectInstall"
    static let frameAdapterName = "FnMacFrameCompat.dylib"
    static let frameAdapterDigestKey = "FnMacAssistantFrameAdapterSHA256"
    static let reportName = "FnMacAssistant-DirectInstall.txt"
    static let scriptReceiptKey = "FnMacAssistantPythonTweaks"

    struct BinaryPatches: Sendable {
        var scripts: [URL] = []
        var python: URL? = nil
        var receipt: [String: String] = [:]
    }

    private static let substrateFrameworkName = "CydiaSubstrate.framework"
    private static let baselineName = "FnMacAssistantUnpatchedExecutable.bin"
    private static let undoReceiptKey = "FnMacAssistantBinaryUndoID"
    private static let baselineReceiptKey = "FnMacAssistantUnpatchedExecutableSHA256"
    private static let baselineCache = V3TweakCatalog.defaultCacheDirectory
        .appendingPathComponent("BinaryBaselines", isDirectory: true)

    @MainActor
    static func confirmReplacement() throws -> V3InstallIdentity? {
        let replacement = try V3InstallTransaction.existing(at: destination, allowExternal: true)
        if replacement != nil {
            let alert = NSAlert()
            alert.messageText = "Replace Fortnite.app?"
            alert.informativeText = "Direct Install will replace Fortnite in Applications after verifying the new copy."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { throw CancellationError() }
        }

        return replacement
    }

    @MainActor
    static func install(
        ipa: URL, dylibs: [URL], patches: BinaryPatches, substrate: [String: Data]?,
        replacement: V3InstallIdentity?,
        status: @escaping @MainActor (String, Double) -> Void
    ) async throws {
        let worker = Task.detached(priority: .userInitiated) {
            try await extract(ipa, replacement: replacement, optionalDylibs: dylibs.map(V3OptionalDylibs.read), patches: patches, substrate: substrate) { message, progress in
                await status(message, progress)
                ToolConsole.log("Direct Install", message)
            }
        }
        try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    static func installedScripts() -> [String: String]? {
        guard isStandalone(at: destination), let info = installationInfo(in: destination) else { return nil }
        return info[scriptReceiptKey] as? [String: String] ?? [:]
    }

    @MainActor
    static func updateTweaks(
        dylibs: [URL], patches: BinaryPatches, substrate: [String: Data]? = nil,
        status: @escaping @MainActor (String, Double) -> Void
    ) async throws {
        guard let identity = try V3InstallTransaction.existing(at: destination),
              installedScripts() != nil else {
            throw DirectInstallError(message: "The Direct Install changed. Check your tweak selections and try again.")
        }
        guard FortniteContainerWriteGuard.confirmCanModifyContainer(
            message: "Fortnite is currently running. Close Fortnite to continue."
        ) else { throw CancellationError() }
        let worker = Task.detached(priority: .userInitiated) {
            try await updateInstalledTweaks(dylibs.map(V3OptionalDylibs.read), patches: patches, substrate: substrate, approved: identity) { message, progress in
                await status(message, progress)
                ToolConsole.log("Direct Install", message)
            }
        }
        try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func updateInstalledTweaks(
        _ dylibs: [V3OptionalDylib], patches: BinaryPatches, substrate: [String: Data]?, approved: V3InstallIdentity, progress: (String, Double) async -> Void
    ) async throws {
        try V3OptionalDylibs.validateSelection(dylibs)
        let scratch = destination.deletingLastPathComponent()
            .appendingPathComponent(".FnMacTweaks-\(UUID().uuidString).noindex", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }

        let log = scratch.appendingPathComponent("tweaks.log")
        func verify(_ app: URL, cancellable: Bool = true) throws {
            let result = try command("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path],
                                     log: log, cancellable: cancellable)
            guard result.status == 0 else { throw DirectInstallError(message: "Fortnite’s signature could not be verified. " + result.log) }
        }

        await progress("Staging Fortnite for the tweak update…", 0.12)
        let staged = scratch.appendingPathComponent("Fortnite.app", isDirectory: true)
        try stageBundleForTweakUpdate(from: destination, to: staged)
        try Task.checkCancellation()
        guard try V3InstallTransaction.entry(destination) == approved,
              let info = installationInfo(in: staged),
              let executable = info["CFBundleExecutable"] as? String,
              !executable.isEmpty, executable != ".", executable != "..", !executable.contains("/") else {
            throw DirectInstallError(message: "Could not verify the staged Fortnite app.")
        }
        try cleanSigningMetadata(in: staged)
        try verify(staged)

        await progress("Replacing and linking selected tweaks…", 0.34)
        let binary = staged.appendingPathComponent(executable)
        let folder = staged.appendingPathComponent(V3OptionalDylibs.relativeFolder, isDirectory: true)
        let binaryValues = try binary.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard binaryValues.isRegularFile == true, binaryValues.isSymbolicLink == false,
              try V3InstallTransaction.entry(staged.appendingPathComponent("Frameworks", isDirectory: true)) != nil else {
            throw DirectInstallError(message: "The installed game has an unexpected executable or Frameworks folder.")
        }
        let hasManagedFolder = try V3InstallTransaction.entry(folder) != nil
        let oldNames: [String]
        if hasManagedFolder {
            let entries = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            oldNames = try entries.compactMap { item in
                if item.lastPathComponent == substrateFrameworkName {
                    guard try V3InstallTransaction.entry(item) != nil else {
                        throw DirectInstallError(message: "The managed Substrate framework is invalid.")
                    }
                    return nil
                }
                let values = try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink == false,
                      item.pathExtension.lowercased() == "dylib" else {
                    throw DirectInstallError(message: "The managed tweak folder contains unexpected files.")
                }
                return V3AdapterLoader.optionalPrefix + item.lastPathComponent
            }
        } else {
            oldNames = []
        }
        let previousScripts = info[scriptReceiptKey] as? [String: String] ?? [:]
        let cleanBinary = scratch.appendingPathComponent("CleanExecutable")
        if !previousScripts.isEmpty {
            try restoreCleanBinary(info: info, app: staged, installed: binary, to: cleanBinary)
        }
        try V3AdapterLoader.removeOptionalLinks(from: binary, names: Set(oldNames))
        if previousScripts != patches.receipt {
            if previousScripts.isEmpty {
                try stageBundleForTweakUpdate(from: binary, to: cleanBinary)
            }
            await progress("Applying binary patches to Fortnite…", 0.42)
            try await applyBinaryPatches(patches, baseline: cleanBinary, binary: binary, scratch: scratch)
        }
        let undo = try prepareUndoReceipt(patches.receipt, clean: cleanBinary, app: staged)
        defer { discardUncommittedUndo(undo) }
        if hasManagedFolder { try fm.removeItem(at: folder) }
        let optional = try V3OptionalDylibs.install(dylibs, into: staged)
        if let substrate { try installSubstrate(substrate, into: staged, log: log) }
        try V3AdapterLoader.link(binary, additionalPaths: optional.paths)

        await progress("Signing the updated tweaks…", 0.62)
        for dylib in dylibs {
            let file = folder.appendingPathComponent(dylib.name)
            _ = try V3Compatibility.retarget(file, usesBundledSubstrate: substrate != nil)
            let result = try command("/usr/bin/codesign", ["--force", "--sign", "-", "--timestamp=none", file.path], log: log)
            guard result.status == 0 else { throw DirectInstallError(message: "Could not sign \(dylib.name). " + result.log) }
        }
        try updateFrameAdapter(in: staged, log: log)
        try migrateInstallReport(from: staged)
        let legacyNotices = staged.appendingPathComponent("FnMacAssistantThirdPartyNotices", isDirectory: true)
        if try V3InstallTransaction.entry(legacyNotices) != nil { try fm.removeItem(at: legacyNotices) }
        try V3Compatibility.signMainBundle(staged, scratch: scratch)
        try verify(staged)
        try saveUndo(undo, clean: cleanBinary, signed: binary)
        try Task.checkCancellation()

        await progress("Installing the updated tweaks…", 0.95)
        try await V3InstallTransaction.commit(staged, to: destination, approved: approved) { try verify($0, cancellable: false) }
        removePreviousUndo(from: info)
        LSRegisterURL(destination as CFURL, true)
        await progress("Tweaks updated.", 1)
    }

    @discardableResult
    private static func saveInstallReport(_ report: Data) -> Bool {
        let directory = AppTempDirectory.subdirectory("reports")
        let destination = directory.appendingPathComponent(reportName)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try report.write(to: destination, options: .atomic)
            ToolConsole.log("Direct Install", "Install report saved to \(destination.path)")
            return true
        } catch {
            ToolConsole.log("Direct Install", "Could not save the install report. \(error.localizedDescription)", failed: true)
            return false
        }
    }

    private static func migrateInstallReport(from app: URL) throws {
        let reports = [reportName, "FnMacInstaller-REPORT.txt"].map { app.appendingPathComponent($0) }
            .filter { url in
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
                    return false
                }
                return values.isRegularFile == true && values.isSymbolicLink == false
            }
        guard let report = reports.first, saveInstallReport(try Data(contentsOf: report)) else { return }
        for url in reports { try fm.removeItem(at: url) }
    }

    static func bundledAdapter(named name: String) throws -> URL {
        guard let frameworks = Bundle.main.privateFrameworksURL else {
            throw DirectInstallError(message: "The app’s Frameworks directory is missing.")
        }
        let adapter = frameworks.appendingPathComponent(name)
        guard fm.fileExists(atPath: adapter.path) else {
            throw DirectInstallError(message: "The bundled compatibility adapter \(name) is missing.")
        }
        return adapter
    }

    private static func updateFrameAdapter(in app: URL, log: URL) throws {
        let bundled = try bundledAdapter(named: frameAdapterName)
        let data = try Data(contentsOf: bundled)
        let digest = DirectInstallResources.hash(data)
        guard var info = installationInfo(in: app) else {
            throw DirectInstallError(message: "Could not read Fortnite’s bundle metadata.")
        }
        if info[frameAdapterDigestKey] as? String == digest { return }

        let installed = app.appendingPathComponent("Frameworks").appendingPathComponent(frameAdapterName)
        let values = try installed.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false else {
            throw DirectInstallError(message: "The installed frame adapter could not be verified.")
        }
        try data.write(to: installed, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: installed.path)
        let result = try command("/usr/bin/codesign", ["--force", "--sign", "-", "--timestamp=none", installed.path], log: log)
        guard result.status == 0 else {
            throw DirectInstallError(message: "Could not sign the updated frame adapter. " + result.log)
        }

        info[frameAdapterDigestKey] = digest
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"), options: .atomic)
        ToolConsole.log("Direct Install", "Updated the frame compatibility adapter.")
    }

    static func installSubstrate(_ files: [String: Data], into app: URL, log: URL) throws {
        let folder = app.appendingPathComponent(V3OptionalDylibs.relativeFolder, isDirectory: true)
            .appendingPathComponent(substrateFrameworkName, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in ["CydiaSubstrate", "Info.plist"] {
            guard let content = files[name] else { throw DirectInstallError(message: "The Substrate framework is incomplete.") }
            try content.write(to: folder.appendingPathComponent(name), options: .withoutOverwriting)
        }
        let infoURL = folder.appendingPathComponent("Info.plist")
        guard var info = try PropertyListSerialization.propertyList(from: Data(contentsOf: infoURL), format: nil) as? [String: Any],
              info["CFBundleExecutable"] as? String == "CydiaSubstrate" else {
            throw DirectInstallError(message: "The Substrate framework metadata is invalid.")
        }
        info["CFBundlePackageType"] = "FMWK"
        info["CFBundleSupportedPlatforms"] = ["MacOSX"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: infoURL, options: .atomic)
        _ = try V3Compatibility.retarget(folder.appendingPathComponent("CydiaSubstrate"))
        let signed = try command("/usr/bin/codesign", ["--force", "--sign", "-", "--timestamp=none", folder.path], log: log)
        guard signed.status == 0 else {
            throw DirectInstallError(message: "Could not sign the Substrate framework. " + signed.log)
        }
    }

    private static func applyBinaryPatches(
        _ patches: BinaryPatches, baseline: URL, binary: URL, scratch: URL
    ) async throws {
        guard patches.scripts.count == patches.receipt.count else {
            throw DirectInstallError(message: "The binary patch selection changed. Check your selections and try again.")
        }
        var output = baseline
        if !patches.scripts.isEmpty {
            guard let python = patches.python,
                  await V3TweakPython.probe(python, in: scratch)?.isSupported == true else {
                throw V3IPAExport.Failure.invalidTool("Python \(V3TweakPython.minimumVersionLabel) or later")
            }
            let original = try binaryDependencies(baseline)
            for (index, script) in patches.scripts.enumerated() {
                let next = scratch.appendingPathComponent("PatchedBinary-\(index + 1)")
                do {
                    _ = try await V3IPAExport.runData(python, name: "Python tweak",
                        arguments: ["-E", "-s", "-B", script.path, "patch-binary", output.path, next.path],
                        in: scratch, logOutput: true)
                    guard try binaryDependencies(next) == original else {
                        throw DirectInstallError(message: "The binary patch changed Fortnite’s linked libraries.")
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try Task.checkCancellation()
                    throw V3TweakScriptFailure(script: script, underlying: error)
                }
                if output != baseline { try fm.removeItem(at: output) }
                output = next
            }
        }
        try Task.checkCancellation()
        try fm.removeItem(at: binary)
        if output == baseline {
            try stageBundleForTweakUpdate(from: baseline, to: binary)
        } else {
            try fm.moveItem(at: output, to: binary)
        }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
    }

    private struct UndoReceipt {
        let id: UUID
        let cleanDigest: String
    }

    private static func prepareUndoReceipt(_ scripts: [String: String], clean: URL, app: URL) throws -> UndoReceipt? {
        guard var info = installationInfo(in: app) else {
            throw DirectInstallError(message: "Could not read Fortnite’s bundle metadata.")
        }
        let receipt = scripts.isEmpty ? nil : UndoReceipt(id: UUID(), cleanDigest: try baselineDigest(at: clean))
        info[scriptReceiptKey] = scripts
        info[undoReceiptKey] = receipt?.id.uuidString
        info[baselineReceiptKey] = receipt?.cleanDigest
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"), options: .atomic)
        return receipt
    }

    private static func undoFile(_ id: UUID, extension suffix: String) -> URL {
        baselineCache.appendingPathComponent(id.uuidString).appendingPathExtension(suffix)
    }

    private static func saveUndo(_ receipt: UndoReceipt?, clean: URL, signed: URL) throws {
        guard let receipt else { return }
        let original = try readBaseline(clean)
        let current = try readBaseline(signed)
        let undo = try ExecutableUndo.make(original: original, patched: current)
        try fm.createDirectory(at: baselineCache, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        if undo.ranges == nil {
            try stageBundleForTweakUpdate(from: clean, to: undoFile(receipt.id, extension: "bin"))
        }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(undo)
        try data.write(to: undoFile(receipt.id, extension: "undo"), options: .atomic)
        ToolConsole.log("Direct Install", undo.ranges == nil
                       ? "The patch changed too much of the executable for compact undo. Saved a complete backup."
                       : "Saved compact binary undo (\(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))).")
    }

    private static func restoreCleanBinary(info: [String: Any], app: URL, installed: URL, to clean: URL) throws {
        let missing = DirectInstallError(message: "The binary patch backup is missing or damaged. Import an unpatched IPA once to restore it.")
        if let text = info[undoReceiptKey] as? String {
            guard let id = UUID(uuidString: text), let expected = info[baselineReceiptKey] as? String else { throw missing }
            let url = undoFile(id, extension: "undo")
            guard let data = try? readBaseline(url), data.count <= ExecutableUndo.maximumEncodedBytes,
                  let undo = try? PropertyListDecoder().decode(ExecutableUndo.self, from: data),
                  try baselineDigest(at: installed) == undo.patchedDigest else { throw missing }
            if let ranges = undo.ranges {
                try stageBundleForTweakUpdate(from: installed, to: clean)
                try undo.restore(ranges, in: clean)
            } else {
                try stageBundleForTweakUpdate(from: undoFile(id, extension: "bin"), to: clean)
            }
            guard try baselineDigest(at: clean) == expected else { throw missing }
            return
        }

        let embedded = app.appendingPathComponent(baselineName)
        if fm.fileExists(atPath: embedded.path) {
            _ = try readBaseline(embedded)
            try stageBundleForTweakUpdate(from: embedded, to: clean)
            try fm.removeItem(at: embedded)
        } else {
            guard let digest = legacyBaselineDigest(in: info) else { throw missing }
            let old = baselineCache.appendingPathComponent(digest + ".bin")
            guard (try? baselineDigest(at: old)) == digest else { throw missing }
            try stageBundleForTweakUpdate(from: old, to: clean)
        }
    }

    private static func legacyBaselineDigest(in info: [String: Any]) -> String? {
        guard info[undoReceiptKey] == nil, let digest = info[baselineReceiptKey] as? String,
              digest.utf8.count == 64,
              digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return digest
    }

    private static func removePreviousUndo(from info: [String: Any]) {
        if let text = info[undoReceiptKey] as? String, let id = UUID(uuidString: text) {
            try? fm.removeItem(at: undoFile(id, extension: "undo"))
            try? fm.removeItem(at: undoFile(id, extension: "bin"))
        } else if let digest = legacyBaselineDigest(in: info) {
            try? fm.removeItem(at: baselineCache.appendingPathComponent(digest + ".bin"))
        }
    }

    private static func discardUncommittedUndo(_ receipt: UndoReceipt?) {
        guard let receipt, installationInfo(in: destination)?[undoReceiptKey] as? String != receipt.id.uuidString else { return }
        try? fm.removeItem(at: undoFile(receipt.id, extension: "undo"))
        try? fm.removeItem(at: undoFile(receipt.id, extension: "bin"))
    }

    private static func readBaseline(_ url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false else {
            throw DirectInstallError(message: "The saved unpatched executable is invalid.")
        }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    private static func baselineDigest(at url: URL) throws -> String {
        DirectInstallResources.hash(try readBaseline(url))
    }

    private static func binaryDependencies(_ url: URL) throws -> [String] {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false else {
            throw DirectInstallError(message: "The binary patch did not produce a regular executable.")
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard try V3AdapterLoader.word(data, 12) == 2 else {
            throw DirectInstallError(message: "The binary patch did not produce a Mach-O executable.")
        }
        return try V3AdapterLoader.dependencies(V3AdapterLoader.commands(data))
    }

    static func stageBundleForTweakUpdate(from source: URL, to destination: URL) throws {
        // Clone file data where supported. The filesystem copies blocks as they change.
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_CLONE | COPYFILE_NOFOLLOW)
        guard copyfile(source.path, destination.path, nil, flags) == 0 else {
            let failure = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            throw DirectInstallError(message: "Could not stage Fortnite for the tweak update. " + failure.localizedDescription)
        }
    }

    static func cleanSigningMetadata(in app: URL) throws {
        func cleanItem(_ url: URL) throws {
            try Task.checkCancellation()
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            let type = info.st_mode & S_IFMT
            guard type == S_IFDIR || (type == S_IFREG && info.st_nlink == 1) else { return }
            for attribute in ["com.apple.FinderInfo", "com.apple.ResourceFork"] {
                if removexattr(url.path, attribute, XATTR_NOFOLLOW) != 0 && errno != ENOATTR {
                    let reason = String(cString: strerror(errno))
                    throw DirectInstallError(message: "Could not remove \(attribute) from \(url.lastPathComponent). \(reason)")
                }
            }
        }

        try cleanItem(app)
        var enumerationError: Error?
        guard let items = fm.enumerator(at: app, includingPropertiesForKeys: [], errorHandler: { _, error in
            enumerationError = error
            return false
        }) else {
            throw DirectInstallError(message: "Could not read the staged app’s signing metadata.")
        }
        for case let item as URL in items { try cleanItem(item) }
        if let enumerationError { throw enumerationError }
    }

    static func command(_ executable: String, _ arguments: [String], log: URL, cancellable: Bool = true,
                        timeout: Duration = .seconds(900)) throws -> V3CommandResult {
        try Data().write(to: log)
        let logHandle = try FileHandle(forWritingTo: log)
        defer { try? logHandle.close() }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.standardOutput = logHandle
        task.standardError = logHandle
        task.standardInput = FileHandle.nullDevice
        if cancellable { try Task.checkCancellation() }
        try task.runLogged("Direct Install", URL(fileURLWithPath: executable).lastPathComponent)
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while task.isRunning {
            let cancelled = cancellable && Task.isCancelled
            if cancelled || clock.now >= deadline {
                task.terminate()
                let graceDeadline = clock.now + .seconds(2)
                while task.isRunning && clock.now < graceDeadline {
                    Thread.sleep(forTimeInterval: 0.05)
                }
                if task.isRunning { Darwin.kill(task.processIdentifier, SIGKILL) }
                task.waitUntilExit()
                if cancelled { throw CancellationError() }
                throw DirectInstallError(message: "\(task.executableURL?.lastPathComponent ?? executable) timed out.")
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        if cancellable { try Task.checkCancellation() }
        let reader = try FileHandle(forReadingFrom: log)
        defer { try? reader.close() }
        let bytes = try reader.read(upToCount: 4096) ?? Data()
        let output = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        ToolConsole.output("Direct Install", output)
        return V3CommandResult(status: task.terminationStatus, log: output)
    }

    static func preserveQuarantine(from source: URL, to app: URL) throws {
        let name = "com.apple.quarantine"
        let size = getxattr(source.path, name, nil, 0, 0, 0)
        if size < 0 && errno == ENOATTR { return }
        guard size >= 0, size <= 65536 else { throw DirectInstallError(message: "Could not read the IPA security attributes.") }
        if size == 0 { return }
        var bytes = Data(count: size)
        let copied = bytes.withUnsafeMutableBytes { getxattr(source.path, name, $0.baseAddress, $0.count, 0, 0) }
        guard copied == size, bytes.withUnsafeBytes({ setxattr(app.path, name, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }) == 0 else {
            throw DirectInstallError(message: "Could not preserve the original file quarantine attribute.")
        }
    }

    private static func extract(
        _ input: URL, replacement: V3InstallIdentity?, optionalDylibs: [V3OptionalDylib], patches: BinaryPatches, substrate: [String: Data]?,
        progress: (String, Double) async -> Void
    ) async throws {
        let replacedInfo = replacement == nil ? nil : installationInfo(in: destination)
        let out = destination.deletingLastPathComponent()
        try V3OptionalDylibs.validateSelection(optionalDylibs)
        guard input.isFileURL, input.pathExtension.lowercased() == "ipa",
              try input.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw DirectInstallError(message: "Choose a local .ipa file.")
        }

        let header = try FileHandle(forReadingFrom: input)
        let magic = try header.read(upToCount: 4)
        try header.close()
        guard magic == Data([0x50, 0x4b, 0x03, 0x04]) else {
            throw DirectInstallError(message: "This file is not a valid IPA ZIP archive.")
        }

        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let scratch = out.appendingPathComponent(".FnMacAssistant-Install-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: NSNumber(value: 0o700)])
        defer { try? fm.removeItem(at: scratch) }
        let expanded = scratch.appendingPathComponent("Expanded", isDirectory: true)
        try fm.createDirectory(at: expanded, withIntermediateDirectories: false)

        await progress("Extracting the IPA…", 0.08)
        let unpack = try command("/usr/bin/tar", [
            "-xkf", input.path, "--safe-writes", "--no-same-owner", "--no-same-permissions", "--no-acls", "--no-fflags",
            "-C", expanded.path
        ], log: scratch.appendingPathComponent("extraction.log"))
        guard unpack.status == 0 else {
            throw DirectInstallError(message: "Extraction failed (exit code \(unpack.status)).\n\(unpack.log)")
        }

        await progress("Checking the app bundle…", 0.30)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .linkCountKey]
        let payload = expanded.appendingPathComponent("Payload", isDirectory: true)
        let payloadValues = try? payload.resourceValues(forKeys: Set(keys))
        guard payloadValues?.isDirectory == true, payloadValues?.isSymbolicLink != true else {
            throw DirectInstallError(message: "The IPA does not contain a valid Payload folder.")
        }
        let bundles = try fm.contentsOfDirectory(at: payload, includingPropertiesForKeys: keys)
            .filter { $0.pathExtension.lowercased() == "app" }
        guard bundles.count == 1, let bundle = bundles.first else {
            throw DirectInstallError(message: "Expected exactly one .app inside Payload.")
        }
        let bundleValues = try bundle.resourceValues(forKeys: Set(keys))
        guard bundleValues.isDirectory == true, bundleValues.isSymbolicLink != true else {
            throw DirectInstallError(message: "The IPA app bundle is not a regular directory.")
        }
        if let permission = try? fm.attributesOfItem(atPath: bundle.path)[.posixPermissions] as? NSNumber, permission.intValue & 0o7000 != 0 {
            throw DirectInstallError(message: "The bundle contains unexpected permissions.")
        }
        var enumerationError: Error?
        guard let members = fm.enumerator(at: bundle, includingPropertiesForKeys: keys, errorHandler: { _, error in
            enumerationError = error
            return false
        }) else {
            throw DirectInstallError(message: "Could not inspect the app bundle.")
        }
        while let member = members.nextObject() as? URL {
            let v = try member.resourceValues(forKeys: Set(keys))
            guard v.isSymbolicLink != true,
                  v.isDirectory == true || (v.isRegularFile == true && (v.linkCount ?? 1) == 1) else {
                throw DirectInstallError(message: "The app contains a link or a special file.")
            }
        }
        if let enumerationError { throw enumerationError }

        let plist = bundle.appendingPathComponent("Info.plist")
        guard let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any],
              let executable = info["CFBundleExecutable"] as? String, !executable.isEmpty,
              executable != ".", executable != "..", !executable.contains("/"),
              (try? bundle.appendingPathComponent(executable).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw DirectInstallError(message: "The app does not declare a valid executable.")
        }
        let executableURL = bundle.appendingPathComponent(executable)
        let executableHandle = try FileHandle(forReadingFrom: executableURL)
        let executableMagic = try executableHandle.read(upToCount: 4)
        try executableHandle.close()
        let machOHeaders: Set<Data> = [
            Data([0xcf, 0xfa, 0xed, 0xfe]), Data([0xce, 0xfa, 0xed, 0xfe]),
            Data([0xfe, 0xed, 0xfa, 0xcf]), Data([0xfe, 0xed, 0xfa, 0xce]),
            Data([0xca, 0xfe, 0xba, 0xbe]), Data([0xca, 0xfe, 0xba, 0xbf])
        ]
        guard let executableMagic, machOHeaders.contains(executableMagic),
              let mode = try fm.attributesOfItem(atPath: executableURL.path)[.posixPermissions] as? NSNumber else {
            throw DirectInstallError(message: "The main executable is not a valid Mach-O file.")
        }
        if mode.intValue & 0o100 == 0 {
            try fm.setAttributes([.posixPermissions: NSNumber(value: (mode.intValue & 0o777) | 0o100)],
                                 ofItemAtPath: executableURL.path)
        }

        await progress("Checking the tested IPA list…", 0.35)
        let resources = try expandResources(in: scratch)
        let registryStatus = V3SupportedBuilds.refresh(resources: resources)
        ToolConsole.log("Direct Install", registryStatus)
        try Task.checkCancellation()
        let validation = try V3Compatibility.patchKnownBuild(bundle)
        let report = try await V3Compatibility.prepare(bundle, scratch: scratch, resources: resources,
                                  validation: validation, optionalDylibs: optionalDylibs, substrate: substrate, progress: progress)
        let cleanBinary = scratch.appendingPathComponent("CleanExecutable")
        var undo: UndoReceipt?
        defer { discardUncommittedUndo(undo) }
        if !patches.scripts.isEmpty {
            await progress("Applying binary patches to Fortnite…", 0.79)
            let links = optionalDylibs.map { V3AdapterLoader.optionalPrefix + $0.name }
            try V3AdapterLoader.removeOptionalLinks(from: executableURL, names: Set(links))
            try stageBundleForTweakUpdate(from: executableURL, to: cleanBinary)
            try await applyBinaryPatches(patches, baseline: cleanBinary, binary: executableURL, scratch: scratch)
            undo = try prepareUndoReceipt(patches.receipt, clean: cleanBinary, app: bundle)
            try V3AdapterLoader.link(executableURL, additionalPaths: links)
            try V3Compatibility.signMainBundle(bundle, scratch: scratch)
        }
        await progress("Verifying the signed game bundle…", 0.82)
        let verified = try command("/usr/bin/codesign", ["--verify", "--deep", "--strict", bundle.path],
                                   log: scratch.appendingPathComponent("game-signature.log"))
        guard verified.status == 0 else {
            throw DirectInstallError(message: "The prepared game failed signature verification. " + verified.log)
        }
        try saveUndo(undo, clean: cleanBinary, signed: executableURL)
        try preserveQuarantine(from: input, to: bundle)
        try Task.checkCancellation()
        let canModify = await MainActor.run { FortniteContainerWriteGuard.confirmCanModifyContainer() }
        guard canModify else { throw CancellationError() }
        try Task.checkCancellation()
        await progress("Installing Fortnite in Applications…", 0.95)
        try await V3InstallTransaction.commit(bundle, to: destination, approved: replacement, verify: { target in
            let check = try command("/usr/bin/codesign", ["--verify", "--deep", "--strict", target.path],
                                    log: scratch.appendingPathComponent("installed-signature.log"), cancellable: false)
            guard check.status == 0 else {
                throw DirectInstallError(message: "The installed copy failed signature verification. " + check.log)
            }
        })
        if let replacedInfo { removePreviousUndo(from: replacedInfo) }
        LSRegisterURL(destination as CFURL, true)
        saveInstallReport(Data(report.utf8))
        await progress("Fortnite installed.", 1)
    }

    private static func expandResources(in scratch: URL) throws -> URL {
        guard let archive = Bundle.main.url(forResource: "DirectInstallResources", withExtension: "zip") else {
            throw DirectInstallError(message: "Direct Install resources are missing.")
        }
        let resources = scratch.appendingPathComponent("Resources", isDirectory: true)
        let extraction = try command("/usr/bin/ditto", ["-x", "-k", archive.path, resources.path],
                                     log: scratch.appendingPathComponent("resources.log"))
        guard extraction.status == 0 else {
            throw DirectInstallError(message: "Could not extract the Direct Install resources. " + extraction.log)
        }
        return resources
    }
}

// Loader metadata only: no gameplay, integrity, authentication, or machine-security patches.
nonisolated enum V3Compatibility {
    static let fm = FileManager.default
    static func fail(_ message: String) -> DirectInstallError { DirectInstallError(message: message) }
    // Discover the unique constant by content; never guess between matches.
    static func memoryConstantOffset(_ binary: Data, old: Data) throws -> Int {
        guard !old.isEmpty, let match = binary.range(of: old),
              binary.range(of: old, in: match.upperBound..<binary.endIndex) == nil else {
            throw fail("The memory-configuration constant is missing or ambiguous. No patch was applied.")
        }
        return match.lowerBound
    }
    static func patchKnownBuild(_ app: URL) throws -> V3BuildValidationReceipt {
        let plist = app.appendingPathComponent("Info.plist")
        guard let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String:Any],
              info["CFBundleIdentifier"] as? String == "com.epicgames.FortniteGame",
              let version = info["CFBundleShortVersionString"] as? String,
              let name = info["CFBundleExecutable"] as? String,
              !name.isEmpty,name != ".",name != "..",!name.contains("/"),!name.contains("\\") else {
            throw fail("Choose an unprepared Fortnite IPA with a valid app identity and executable.")
        }
        guard V3ExperimentalIPA.validVersion(version) else { throw fail("Invalid Fortnite version metadata. No patch was applied.") }
        let executable = app.appendingPathComponent(name)
        let handle = try FileHandle(forReadingFrom: executable)
        defer { try? handle.close() }
        var digest = SHA256()
        while let data = try handle.read(upToCount: 1024*1024), !data.isEmpty { digest.update(data: data) }
        let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
        let tested = V3SupportedBuilds.accepts(hash,version:version)
        let old = "RequiredEntitlements".data(using: .utf16LittleEndian)! + Data([0,0])
        let new = "OptionalEntitlements".data(using: .utf16LittleEndian)! + Data([0,0])
        var binary = try Data(contentsOf: executable)
        guard SHA256.hash(data:binary).map({String(format:"%02x",$0)}).joined() == hash else {
            throw fail("The executable changed during validation. No patch was applied.")
        }
        let offset = try memoryConstantOffset(binary, old: old)
        if !tested {
            try V3ExperimentalIPA.check(binary, memoryOffset: offset, constantLength: old.count)
        }
        try Task.checkCancellation()
        binary.replaceSubrange(offset..<offset+old.count, with: new)
        try binary.write(to: executable, options: .atomic)
        return V3BuildValidationReceipt(version:version,sha256:hash,tested:tested)
    }
    static func u32(_ b: Data, _ n: Int, big: Bool = false) throws -> UInt32 {
        guard n >= 0, n <= b.count - 4 else { throw fail("Truncated Mach-O header.") }
        let bytes = Array(b[n..<n+4])
        return big ? bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            : bytes.reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
    static func put(_ value: UInt32, in b: inout Data, at offset: Int) {
        b.replaceSubrange(offset..<offset+4, with: (0..<4).map { UInt8((value >> ($0*8)) & 255) })
    }
    static func headerIsMachO(_ b: Data) -> Bool {
        guard b.count >= 4 else { return false }
        return [Data([0xcf,0xfa,0xed,0xfe]), Data([0xca,0xfe,0xba,0xbe]),
                Data([0xca,0xfe,0xba,0xbf])].contains(Data(b.prefix(4)))
    }
    static func thin(_ original: Data) throws -> Data {
        let magic = try u32(original, 0, big: true)
        if magic != 0xcafebabe && magic != 0xcafebabf { return original }
        let count = Int(try u32(original, 4, big: true))
        guard count > 0, count <= 32, magic == 0xcafebabe else {
            throw fail("Unsupported universal executable format.")
        }
        for i in 0..<count {
            let at = 8 + i*20
            let cpu = try u32(original, at, big: true)
            let sub = try u32(original, at+4, big: true)
            let offset = Int(try u32(original, at+8, big: true))
            let size = Int(try u32(original, at+12, big: true))
            guard offset >= 8 + count*20, size >= 32, offset <= original.count,
                  size <= original.count-offset else { throw fail("Invalid universal slice.") }
            if cpu == 0x100000c && (sub & 0xffffff) == 0 {
                return Data(original[offset..<offset+size])
            }
        }
        throw fail("The executable has no generic ARM64 slice.")
    }
    static func retarget(_ url: URL, usesBundledSubstrate: Bool = false) throws -> String {
        let original = try Data(contentsOf: url, options: .mappedIfSafe)
        var binary = try thin(original)
        guard try u32(binary, 0) == 0xfeedfacf, try u32(binary,4) == 0x100000c,
              try u32(binary,8) & 0xffffff == 0 else { throw fail("Expected a generic ARM64 Mach-O: " + url.lastPathComponent) }
        let count = Int(try u32(binary,16)), commandBytes = Int(try u32(binary,20))
        guard count > 0, count <= 8192, commandBytes <= binary.count-32,
              commandBytes < 1024*1024 else { throw fail("Invalid load-command table.") }
        var offset = 32
        var commands: [Data] = []
        var changes = [String]()
        var foundVersion = false
        for _ in 0..<count {
            let kind = try u32(binary, offset), size = Int(try u32(binary, offset+4))
            guard size >= 8, size % 8 == 0, offset <= 32+commandBytes-size else {
                throw fail("Invalid load command.")
            }
            var command = Data(binary[offset..<offset+size])
            if kind == 0x21 || kind == 0x2c {
                guard size >= 20, try u32(command,16) == 0 else {
                    throw fail("The binary is encrypted; no changes were made.")
                }
            }
            if kind == 0x32 {
                guard size >= 24 else { throw fail("Incomplete LC_BUILD_VERSION.") }
                let platform = try u32(command,8)
                guard [1,2,6].contains(platform) else { throw fail("Unsupported Mach-O platform.") }
                foundVersion = true
                if platform == 2 {
                    put(6, in: &command, at: 8)
                    put(0x000d0100, in: &command, at: 12)
                    changes.append("LC_BUILD_VERSION.platform 2→6; minos→13.1; SDK preserved")
                }
            }
            if kind == 0x25 { // LC_VERSION_MIN_IPHONEOS
                guard size == 16 else { throw fail("Invalid legacy iOS version command.") }
                var replacement = Data(count: 24)
                put(0x32, in: &replacement, at: 0)
                put(24, in: &replacement, at: 4)
                put(6, in: &replacement, at: 8)
                put(0x000d0100, in: &replacement, at: 12)
                put(try u32(command,12), in: &replacement, at: 16)
                command = replacement
                foundVersion = true
                changes.append("LC_VERSION_MIN_IPHONEOS→LC_BUILD_VERSION Mac Catalyst 13.1")
            }
            if kind == 0x24 { foundVersion = true } // Already native macOS
            if [0xc,0x80000018,0x8000001f,0x80000023].contains(kind) {
                let nameOffset = Int(try u32(command,8))
                guard nameOffset >= 24, nameOffset < command.count,
                      let zero = command[nameOffset...].firstIndex(of: 0) else { throw fail("Invalid library name.") }
                let name = String(decoding: command[nameOffset..<zero], as: UTF8.self)
                if usesBundledSubstrate && [
                    "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
                    "@rpath/CydiaSubstrate.framework/CydiaSubstrate"
                ].contains(name) {
                    let path = Data("@loader_path/CydiaSubstrate.framework/CydiaSubstrate".utf8)
                    let needed = (nameOffset + path.count + 1 + 7) & ~7
                    if needed > command.count { command.append(Data(count: needed - command.count)) }
                    command.replaceSubrange(nameOffset..<command.count,
                                            with: path + Data(count: command.count - nameOffset - path.count))
                    put(UInt32(command.count), in: &command, at: 4)
                    changes.append("Linked app-bundled Substrate")
                }
                if name == "@rpath/libswiftUIKit.dylib" {
                    throw fail("This IPA needs an additional Swift UIKit library fix that this installer does not apply.")
                }
            }
            commands.append(command)
            offset += size
        }
        guard offset == 32+commandBytes, foundVersion else { throw fail("Missing or inconsistent platform metadata.") }
        let newCommands = commands.reduce(into: Data()) { $0.append($1) }
        if newCommands.count > commandBytes {
            let growth = newCommands.count-commandBytes, start = 32+commandBytes
            guard growth <= binary.count-start,
                  binary[start..<start+growth].allSatisfy({ $0 == 0 }) else {
                throw fail("Insufficient header padding; the original binary was left unchanged.")
            }
        }
        let occupied = max(commandBytes,newCommands.count)
        binary.replaceSubrange(32..<32+occupied, with: newCommands + Data(count: occupied-newCommands.count))
        put(UInt32(newCommands.count), in: &binary, at: 20)
        try binary.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: url.path)
        if binary.count != original.count { changes.append("ARM64 slice selected from universal binary") }
        return changes.isEmpty ? "Platform already compatible; local signature renewed" : changes.joined(separator: "; ")
    }

    static func prepare(
        _ app: URL, scratch: URL, resources: URL, validation: V3BuildValidationReceipt,
        optionalDylibs: [V3OptionalDylib], substrate: [String: Data]?, progress: (String, Double) async -> Void
    ) async throws -> String {
        try V3OptionalDylibs.validateSelection(optionalDylibs)
        let frameworks = app.appendingPathComponent("Frameworks", isDirectory: true)
        try fm.createDirectory(at: frameworks, withIntermediateDirectories: true)
        let optional=try V3OptionalDylibs.install(optionalDylibs,into:app)
        await progress("Applying compatibility fixes…", 0.50)
        let contents = try bundleContents(at: app)
        var binaries = contents.binaries
        let bundles = contents.bundles
        var report = ["FnMacAssistant — Direct Install compatibility preparation", "Original IPA preserved. This copy uses local ad-hoc signing without an Apple ID.", "Compatibility adapters: memory estimate, landscape window, playback audio and UDP socket binding."]
        report.append(validation.report)
        report.append(contentsOf:optional.report)
        report.append("Located the unique UTF-16 memory-configuration constant by content; RequiredEntitlements → OptionalEntitlements.")
        for binary in binaries {
            let managed = binary.deletingLastPathComponent().path == app.appendingPathComponent(V3OptionalDylibs.relativeFolder).path
            report.append(binary.path.replacingOccurrences(of: app.path+"/", with: "")
                          + ": " + (try retarget(binary, usesBundledSubstrate: managed && substrate != nil)))
        }
        // These adapters already target macOS. Preserve their load commands and sign them with the game.
        var frameAdapterDigest: String?
        for name in V3AdapterLoader.names {
            let source = try V3DirectInstall.bundledAdapter(named: name)
            let target = frameworks.appendingPathComponent(name)
            guard !fm.fileExists(atPath: target.path) else {
                throw fail("The IPA already contains \(name). Import an IPA without Direct Install adapters.")
            }
            try fm.copyItem(at: source, to: target)
            if name == V3DirectInstall.frameAdapterName {
                frameAdapterDigest = DirectInstallResources.hash(try Data(contentsOf: source))
            }
            binaries.append(target)
        }
        let mainInfo = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Info.plist")), format: nil) as? [String:Any]
        guard let mainName = mainInfo?["CFBundleExecutable"] as? String else { throw fail("Missing main executable.") }
        try V3AdapterLoader.link(app.appendingPathComponent(mainName),additionalPaths:optional.paths)
        report.append("Compatibility adapters linked as ordinary executable dependencies; DYLD_INSERT_LIBRARIES is not required.")
        for bundle in bundles + [app] {
            let plist = bundle.appendingPathComponent("Info.plist")
            if fm.fileExists(atPath: plist.path) {
                guard var info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String:Any] else {
                    throw fail("Invalid Info.plist: " + bundle.lastPathComponent)
                }
                info["CFBundleSupportedPlatforms"] = ["MacOSX"]
                info["LSMinimumSystemVersion"] = "13.1"
                info["LSRequiresIPhoneOS"] = false
                info.removeValue(forKey: "UIRequiredDeviceCapabilities")
                if bundle == app {
                    info["CFBundleName"] = "Fortnite"
                    info["CFBundleDisplayName"] = "Fortnite"
                    info[V3DirectInstall.installMarker] = true
                    info[V3DirectInstall.frameAdapterDigestKey] = frameAdapterDigest
                    info[V3DirectInstall.scriptReceiptKey] = [String: String]()
                    let icon = resources.appendingPathComponent("Fortnite.icns")
                    if fm.fileExists(atPath: icon.path) {
                        let installedIcon = app.appendingPathComponent("Fortnite.icns")
                        if fm.fileExists(atPath: installedIcon.path) { try fm.removeItem(at: installedIcon) }
                        try fm.copyItem(at: icon, to: installedIcon)
                        info["CFBundleIconFile"] = "Fortnite"
                    }
                    let landscape = ["UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight"]
                    for key in ["UISupportedInterfaceOrientations", "UISupportedInterfaceOrientations~ipad", "UISupportedInterfaceOrientations~iphone"] { info[key] = landscape }
                    info["UIDeviceFamily"] = [2]
                }
                try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: plist, options: .atomic)
            }
            // The original profile stays in the source IPA, never reused with a local identity.
            let profile = bundle.appendingPathComponent("embedded.mobileprovision")
            if fm.fileExists(atPath: profile.path) { try fm.removeItem(at: profile) }
        }
        func sign(_ path: URL) throws {
            let args = ["--force","--sign","-","--timestamp=none",path.path]
            let result = try V3DirectInstall.command("/usr/bin/codesign",args,log: scratch.appendingPathComponent("signing.log"))
            guard result.status == 0 else { throw fail("Local signing failed for " + path.lastPathComponent + ":\n" + result.log) }
        }
        try V3DirectInstall.cleanSigningMetadata(in: app)
        for (index, binary) in binaries.enumerated() {
            await progress("Signing \(binary.lastPathComponent)…", 0.60 + 0.16 * Double(index) / Double(binaries.count))
            try sign(binary)
        }
        await progress("Signing Fortnite and its extensions…", 0.77)
        for bundle in bundles.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) { try sign(bundle) }
        report.append("Local entitlements: sandbox, network.client, network.server, disable-library-validation and device.audio-input. No restricted iOS memory entitlements are added.")
        report.append("No ARM64 instructions, gameplay controls or global macOS settings were changed.")
        report.append("Reference: https://github.com/isacucho/FnMacAssistant/blob/main/FnMacAssistant/Services/PatchManager.swift")
        report.append("This installer does not generate provisioning profiles. Microphone input follows the game audio session; macOS still asks for microphone consent.")
        if let substrate {
            try V3DirectInstall.installSubstrate(substrate, into: app, log: scratch.appendingPathComponent("substrate.log"))
        }
        try signMainBundle(app, scratch: scratch)
        return report.joined(separator: "\n")
    }

    private static func bundleContents(at app: URL) throws -> (binaries: [URL], bundles: [URL]) {
        guard let iterator = fm.enumerator(at: app, includingPropertiesForKeys: [.isRegularFileKey]) else {
            throw fail("Could not enumerate the bundle.")
        }
        var binaries = [URL]()
        var bundles = [URL]()
        for case let item as URL in iterator {
            if ["app","appex","framework"].contains(item.pathExtension) { bundles.append(item) }
            guard (try item.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
            let handle = try FileHandle(forReadingFrom: item)
            let head = try handle.read(upToCount: 4) ?? Data()
            try handle.close()
            if headerIsMachO(head) { binaries.append(item) }
        }
        guard !binaries.isEmpty else { throw fail("The IPA contains no recognized binaries.") }
        return (binaries, bundles)
    }

    static func signMainBundle(_ app: URL, scratch: URL) throws {
        let entitlementFile = scratch.appendingPathComponent("local-entitlements.plist")
        let entitlements: [String:Bool] = [
            "com.apple.security.app-sandbox": true,
            "com.apple.security.network.client": true,
            "com.apple.security.network.server": true,
            "com.apple.security.cs.disable-library-validation": true,
            "com.apple.security.device.audio-input": true
        ]
        try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
            .write(to: entitlementFile)
        let result = try V3DirectInstall.command("/usr/bin/codesign",
            ["--force", "--sign", "-", "--timestamp=none", "--entitlements", entitlementFile.path, app.path],
            log: scratch.appendingPathComponent("signing.log"))
        guard result.status == 0 else { throw fail("Could not sign the updated Fortnite app. " + result.log) }
    }
}


extension V3DirectInstall {
    nonisolated static func isWrapper(at url: URL) -> Bool {
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let directory = try? contents.resourceValues(forKeys: keys),
              directory.isDirectory == true, directory.isSymbolicLink == false else { return false }
        return installationInfo(in: contents)?["CFBundleIdentifier"] as? String == wrapperID
    }

    nonisolated static func isStandalone(at url: URL) -> Bool {
        guard let info = installationInfo(in: url) else { return false }
        return info["CFBundleIdentifier"] as? String == gameID
            && info[installMarker] as? Bool == true
            && info["CFBundleSupportedPlatforms"] as? [String] == ["MacOSX"]
    }

    nonisolated private static func installationInfo(in directory: URL) -> [String: Any]? {
        let info = directory.appendingPathComponent("Info.plist")
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let file = try? info.resourceValues(forKeys: keys),
              file.isRegularFile == true, file.isSymbolicLink == false,
              let size = file.fileSize, size <= 1024 * 1024,
              let bytes = try? Data(contentsOf: info) else { return nil }
        return try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any]
    }
}

nonisolated struct V3InstallTransactionError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
nonisolated struct V3InstallIdentity: Equatable {
    let device: Int32
    let inode: UInt64
    var external = false
}

nonisolated enum V3InstallTransaction {
    static let fm = FileManager.default
    static func entry(_ path: URL) throws -> V3InstallIdentity? {
        var s = stat()
        guard lstat(path.path,&s) == 0 else {
            if errno == ENOENT { return nil }
            throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno))
        }
        guard s.st_mode & S_IFMT == S_IFDIR else { throw V3InstallTransactionError("The destination is a link or is not an application folder.") }
        return V3InstallIdentity(device:s.st_dev,inode:s.st_ino)
    }
    static func existing(at target: URL, allowExternal:Bool = false) throws -> V3InstallIdentity? {
        guard let id = try entry(target) else { return nil }
        if V3DirectInstall.isWrapper(at: target) || V3DirectInstall.isStandalone(at: target) { return id }
        if allowExternal, V3Sideloading.installation(at: target) != nil {
            var approved = id
            approved.external = true
            return approved
        }
        throw V3InstallTransactionError("Fortnite.app already exists in Applications and could not be verified as Fortnite.")
    }

    static func commit(_ staged: URL, to target: URL, approved: V3InstallIdentity?,
                       verify: (URL) throws -> Void) async throws {
        let lock = try DirectInstallResources.acquireLock(target)
        defer { flock(lock,LOCK_UN); Darwin.close(lock) }
        let current = try existing(at:target,allowExternal:approved?.external == true)
        guard current == approved else { throw V3InstallTransactionError("The destination changed or replacement was not confirmed. Start installation again.") }
        let isRunning = await MainActor.run { FortniteContainerWriteGuard.isMainFortniteAppRunning() }
        guard !isRunning else {
            throw V3InstallTransactionError("Quit Fortnite before replacing the installation.")
        }
        try Task.checkCancellation()
        guard V3DirectInstall.isStandalone(at: staged), let candidateID = try entry(staged) else { throw V3InstallTransactionError("The prepared application is missing.") }
        let backupFolder = target.deletingLastPathComponent()
            .appendingPathComponent(".FnMacPrevious-\(UUID().uuidString).noindex", isDirectory: true)
        let backup = backupFolder.appendingPathComponent("Previous.app", isDirectory: true)
        if current != nil { try fm.createDirectory(at:backupFolder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]) }
        var movedPrevious = false, installed = false
        do {
            if current != nil { try fm.moveItem(at:target,to:backup);movedPrevious = true }
            try fm.moveItem(at:staged,to:target);installed = true
            try verify(target)
        } catch {
            do {
                if installed {
                    guard try entry(target) == candidateID else { throw V3InstallTransactionError("The destination changed during installation.") }
                    try fm.removeItem(at:target)
                }
                if movedPrevious { try fm.moveItem(at:backup,to:target) }
                try? fm.removeItem(at:backupFolder)
            } catch {
                throw V3InstallTransactionError("Replacement failed. The previous application is retained at \(backup.path). \(error.localizedDescription)")
            }
            throw error
        }
        try? fm.removeItem(at:backupFolder)
    }
}
