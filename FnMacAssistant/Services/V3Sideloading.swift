import AppKit
import Foundation
import Darwin
import os

enum V3Sideloading {
    nonisolated struct Installation: Equatable {
        let url: URL
        let version: String
        let modificationDate: Date?
        let provisioningDate: Date?
        let fileNumber: UInt64?
    }

    enum Failure: LocalizedError {
        case versionChanged
        case signIn
        case missingCLI
        case signingFailed
        case storageFull
        case installationUnverified
        case invalidDestination
        case placementFailed
        case patchInProgress

        var errorDescription: String? {
            switch self {
            case .versionChanged: "The downloaded IPA version differs from the version you selected. Check for updates and try again."
            case .signIn: "Sign in to IPATool and confirm Fortnite is available for your Apple Account."
            case .missingCLI: "Install or select the Sidelight CLI in Setup."
            case .signingFailed: "Sidelight couldn’t sign or install the IPA. Open Console for details."
            case .storageFull: "Sidelight ran out of disk space while signing or installing Fortnite. Free up space and try again."
            case .invalidDestination: "The existing Fortnite.app couldn’t be verified. Move it out of Applications and try again."
            case .patchInProgress: "Wait for the current Fortnite patch to finish before installing."
            case .placementFailed: "Couldn’t move Fortnite to Applications. Check App Management permission and available space."
            case .installationUnverified: "Sidelight finished, but FnMacAssistant couldn’t confirm a new Fortnite installation."
            }
        }
    }

    static let toolsDirectory = URL.applicationSupportDirectory.appending(path: "FnMacAssistant/Tools", directoryHint: .isDirectory)

    static let managedDirectory = toolsDirectory.appendingPathComponent("Sidelight", isDirectory: true)
    static let managedCLI = managedDirectory.appendingPathComponent("sidelight-cli")

    static var hasManagedCLI: Bool { FileManager.default.isExecutableFile(atPath: managedCLI.path) }

    static func locateCLI() -> URL? {
        let candidates = [
            UserDefaults.standard.url(forKey: "v3SidelightExecutable"),
            managedCLI,
            URL(fileURLWithPath: "/opt/homebrew/bin/sidelight-cli"),
            URL(fileURLWithPath: "/usr/local/bin/sidelight-cli")
        ]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    // The upstream CLI otherwise reuses Impactor's configuration on first launch.
    static func environment(for executable: URL) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        if executable.standardizedFileURL.path == managedCLI.path {
            let shared = environment["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0) }
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
            let sharedAccounts = shared.appendingPathComponent("Sidelight/accounts.json")
            if !FileManager.default.fileExists(atPath: sharedAccounts.path) {
                environment["XDG_CONFIG_HOME"] = managedDirectory.appendingPathComponent("Config").path
            }
        }
        environment["RUST_LOG"] = "info"
        environment["RUST_LOG_STYLE"] = "never"
        return environment
    }

    private enum SigningPhase: Int {
        case preparing, restoringSession, registering, signingComponents, sealingResources
        case signingExecutable, installing, installationComplete

        nonisolated var display: (String, Double) {
            switch self {
            case .preparing: ("Preparing IPA for Sidelight…", 0.02)
            case .restoringSession: ("Restoring Sidelight session…", 0.06)
            case .registering: ("Registering this Mac…", 0.12)
            case .signingComponents: ("Signing app components…", 0.20)
            case .sealingResources: ("Sealing Fortnite resources…", 0.30)
            case .signingExecutable: ("Signing Fortnite’s main executable…", 0.47)
            case .installing: ("Installing on this Mac…", 0.55)
            case .installationComplete: ("Sidelight finished installing Fortnite", 0.80)
            }
        }

        nonisolated static func read(_ line: String) -> Self? {
            if line.contains("Installation complete!") { return .installationComplete }
            if line.contains("Installing to device:") { return .installing }
            if line.contains("signing main executable FortniteClient-IOS-Shipping") { return .signingExecutable }
            if line.contains("sealing regular file cookeddata/") { return .sealingResources }
            if line.contains("Signing bundle:") { return .signingComponents }
            if line.contains("Registering device:") { return .registering }
            if line.contains("Restoring session for") { return .restoringSession }
            return nil
        }
    }

    static func install(ipa: URL, version: String, with cli: URL, dylibs: [URL], status: (String, Double) -> Void) async throws -> Installation {
        guard FileManager.default.isExecutableFile(atPath: cli.path) else { throw Failure.missingCLI }
        let applications = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let source = applications.appendingPathComponent("iOS/FortniteClient-IOS-Shipping.app")
        guard !PatchManager.shared.isPatching else { throw Failure.patchInProgress }
        let previous = installation(at: source)
        let temp = FileManager.default.temporaryDirectory
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FnMacAssistant-sign-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }

        let process = Process()
        process.executableURL = cli
        process.environment = environment(for: cli)
        process.environment?["TMPDIR"] = temp.path
        process.currentDirectoryURL = directory
        process.arguments = ["sign", "--package", ipa.path, "--apple-id", "--mac",
                             "--register-and-install"]
        if !dylibs.isEmpty {
            process.arguments? += ["--tweaks"] + dylibs.map(\.path)
        }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        let phase = OSAllocatedUnfairLock(initialState: SigningPhase.preparing)
        let storageFull = OSAllocatedUnfairLock(initialState: false)
        let outputDrained = try process.runLogged("Sidelight", "Sign and install on Mac", captureStages: true) { line in
            if line.localizedCaseInsensitiveContains("no space left on device") {
                storageFull.withLock { $0 = true }
            }
            if let next = SigningPhase.read(line) {
                phase.withLock { if next.rawValue > $0.rawValue { $0 = next } }
            }
        }
        defer {
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
        }
        let deadline = ContinuousClock.now + .seconds(900)
        var lastProgress = -1.0
        while process.isRunning {
            let current = phase.withLock { $0 }
            let (label, progress) = current.display
            if progress > lastProgress {
                status(label, progress)
                lastProgress = progress
            }
            guard ContinuousClock.now < deadline else { throw Failure.signingFailed }
            try await Task.sleep(for: .milliseconds(200))
        }
        status("Cleaning up Sidelight staging folders…", 0.82)
        await Task.detached(priority: .utility) { cleanStages(in: temp) }.value
        if process.terminationStatus != 0 {
            await withCheckedContinuation { continuation in
                outputDrained.notify(queue: .global(qos: .utility)) { continuation.resume() }
            }
            throw storageFull.withLock { $0 } ? Failure.storageFull : Failure.signingFailed
        }
        try Task.checkCancellation()
        guard let incoming = installation(at: source), incoming.version == version,
              incoming.provisioningDate != nil, incoming != previous else { throw Failure.installationUnverified }
        guard !PatchManager.shared.isPatching else { throw Failure.patchInProgress }
        guard FortniteContainerWriteGuard.confirmCanModifyContainer() else { throw CancellationError() }
        status("Moving Fortnite to Applications…", 0.88)
        let destination = applications.appendingPathComponent("Fortnite.app")
        try place(incoming, at: destination)
        var patchProgress = 0.90
        try await PatchManager.shared.patchAfterSideload { message in
            status(message, patchProgress)
            patchProgress += 0.03
        }
        // The legacy patch changes the profile date. Save the receipt only after it finishes.
        guard let final = installation(at: destination), final.version == version,
              final.provisioningDate != nil else { throw Failure.installationUnverified }
        return final
    }

    nonisolated static func cleanStages(in root: URL) {
        let files = FileManager.default
        let prefix = "plume_stage_"
        do {
            let children = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            var removed = 0
            for child in children {
                let name = child.lastPathComponent
                guard name.hasPrefix(prefix), name.utf8.count == prefix.utf8.count + 36,
                      UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                      let attributes = try? files.attributesOfItem(atPath: child.path),
                      attributes[.type] as? FileAttributeType == .typeDirectory,
                      (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
                else { continue }
                // Newer Sidelight versions hold an exclusive lock. Older stages have no lock file.
                let lock = open(child.appendingPathComponent(".in-use").path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
                if lock < 0 && errno != ENOENT { continue }
                defer { if lock >= 0 { close(lock) } }
                guard lock < 0 || flock(lock, LOCK_EX | LOCK_NB) == 0,
                      !files.fileExists(atPath: child.appendingPathComponent(".in-use.new").path)
                else { continue }
                do {
                    try files.removeItem(at: child)
                    removed += 1
                } catch {
                    ToolConsole.log("Sidelight", "Could not remove \(child.lastPathComponent). \(error.localizedDescription)", failed: true)
                }
            }
            ToolConsole.log("Sidelight", "Staging folders removed · \(removed)")
        } catch {
            ToolConsole.log("Sidelight", "Could not inspect temporary folders", failed: true)
        }
    }

    static func place(_ incoming: Installation, at destination: URL) throws {
        let files = FileManager.default
        let wrapper = incoming.url.appendingPathComponent("Wrapper")
        let inner = wrapper.appendingPathComponent("FortniteClient-IOS-Shipping.app")
        let profile = inner.appendingPathComponent("embedded.mobileprovision")
        guard [wrapper, inner].allSatisfy({ (try? files.attributesOfItem(atPath: $0.path)[.type]) as? FileAttributeType == .typeDirectory }),
              (try? files.attributesOfItem(atPath: profile.path)[.type]) as? FileAttributeType == .typeRegular,
              installation(at: incoming.url) == incoming, incoming.provisioningDate != nil,
              incoming.url != destination else { throw Failure.installationUnverified }
        let exists = files.fileExists(atPath: destination.path)
        if exists && installation(at: destination) == nil { throw Failure.invalidDestination }
        do {
            if exists {
                _ = try files.replaceItemAt(destination, withItemAt: incoming.url, options: .usingNewMetadataOnly)
            } else {
                try files.moveItem(at: incoming.url, to: destination)
            }
        } catch {
            throw Failure.placementFailed
        }
        guard let moved = installation(at: destination), moved.version == incoming.version,
              moved.provisioningDate == incoming.provisioningDate else { throw Failure.installationUnverified }
        ToolConsole.log("Sidelight", "Installed Fortnite.app in Applications")
    }

    private static let standardLocations = [
        "/Applications/Fortnite.app", "/Applications/Fortnite-1.app", "/Applications/iOS/Fortnite.app",
        "/Applications/FortniteClient-IOS-Shipping.app", "/Applications/iOS/FortniteClient-IOS-Shipping.app"
    ]

    static func installed() -> Installation? { installations().first }

    nonisolated private static let ids = ["com.epicgames.FortniteGame", "com.epicgames.Fortnite"]

    static func installations() -> [Installation] {
        let applications = standardLocations.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let registered = ids.flatMap { NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0) }
        var paths = Set<String>()
        return (applications + registered).compactMap { candidate in
            let url = candidate.standardizedFileURL
            guard paths.insert(url.path).inserted else { return nil }
            return installation(at: url)
        }
    }

    nonisolated static var installedGameResources: URL {
        let app = V3DirectInstall.destination
        if V3DirectInstall.isStandalone(at: app) { return app }
        if V3DirectInstall.isWrapper(at: app) {
            return app.appendingPathComponent(V3DirectInstall.embeddedGamePath, isDirectory: true)
        }
        return app.appendingPathComponent("Wrapper/FortniteClient-IOS-Shipping.app", isDirectory: true)
    }

    nonisolated static func installation(at url: URL) -> Installation? {
        let files = FileManager.default
        guard let attributes = try? files.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeDirectory else { return nil }
        let wrapper = url.appendingPathComponent("Wrapper/FortniteClient-IOS-Shipping.app")
        // Bundle caches metadata for an already opened path, including across replacements.
        let candidates = V3DirectInstall.isWrapper(at: url)
            ? [url.appendingPathComponent(V3DirectInstall.embeddedGamePath)]
            : [wrapper, url, url.appendingPathComponent("Contents")]
        for candidate in candidates {
            guard let data = try? Data(contentsOf: candidate.appendingPathComponent("Info.plist")),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let id = info["CFBundleIdentifier"] as? String,
                  ids.contains(where: { $0.caseInsensitiveCompare(id) == .orderedSame ||
                      id.range(of: "^" + NSRegularExpression.escapedPattern(for: $0) + #"[.][A-Z0-9]{10}$"#,
                               options: [.regularExpression, .caseInsensitive]) != nil }),
                  let version = info["CFBundleShortVersionString"] as? String else { continue }
            let profile = candidate.appendingPathComponent("embedded.mobileprovision")
            let date = try? profile.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return Installation(url: url, version: version, modificationDate: attributes[.modificationDate] as? Date,
                                provisioningDate: date, fileNumber: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value)
        }
        return nil
    }

    static func prepare(
        source: URL?, executable: URL?, expectedVersion: String?,
        progress: V3IPATool.DownloadProgress? = nil
    ) async throws -> (url: URL, metadata: V3IPAArchive.Metadata, cleanupURL: URL) {
        if let source {
            let staged = try await V3IPAArchive.shared.stage(source)
            return (staged.url, staged.metadata, staged.url)
        }
        guard let executable, let expectedVersion else { throw Failure.signIn }
        let directory = AppTempDirectory.subdirectory("downloads")
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let archive = directory.appendingPathComponent("Fortnite.ipa")
        if files.fileExists(atPath: archive.path) {
            if let metadata = try? await V3IPAArchive.shared.inspect(archive), metadata.version == expectedVersion {
                return (archive, metadata, archive)
            }
            try files.removeItem(at: archive)
        }
        var verified = false
        defer { if !verified { try? files.removeItem(at: archive) } }
        try await V3IPATool.download(at: executable, appID: V3SetupModel.fortniteStoreID,
                                    bundleID: "com.epicgames.FortniteGame", to: archive, progress: progress)
        let meta = try await V3IPAArchive.shared.inspect(archive)
        guard meta.version == expectedVersion else { throw Failure.versionChanged }
        verified = true
        return (archive, meta, archive)
    }
}
