import AppKit
import Darwin
import Foundation

enum V3UnfairPlaySetup {
    static let managedExecutable = V3Sideloading.toolsDirectory.appendingPathComponent("unfairplay")
    nonisolated private static let weatherID = "com.apple.weather"
    private static let weatherStoreID: Int64 = 1069513131
    nonisolated private static let applicationFolders = [
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
    ]

    struct InstalledApp: Equatable, Sendable {
        let url: URL
        let bundleID: String
        let device: Int32
        let inode: UInt64

        var name: String { url.deletingPathExtension().lastPathComponent }
    }

    enum Failure: LocalizedError {
        case invalidApp
        case invalidExecutable
        case notUnfairPlay
        case weatherAlreadyInstalled
        case weatherInstallFailed
        case authorizationCanceled
        case setupFailed
        case missingModel

        var errorDescription: String? {
            switch self {
            case .invalidApp:
                "The app is no longer eligible for enrollment. Reopen setup to scan again."
            case .invalidExecutable:
                "Select a readable, executable UnFairPlay binary."
            case .notUnfairPlay:
                "This file isn’t UnfairPlay. Select the unfairplay binary or use Download UnfairPlay."
            case .weatherAlreadyInstalled:
                "Multiple copies of iOS Weather were found, or another copy appeared during setup. Keep one copy and try again."
            case .weatherInstallFailed:
                "macOS didn’t finish installing Weather. If it appears in Applications, try setup again."
            case .authorizationCanceled:
                "Administrator authorization was canceled. You can retry setup."
            case .setupFailed:
                "UnfairPlay couldn’t enroll with this app. Check that the Mac App Store uses the same Apple Account as IPATool."
            case .missingModel:
                "UnfairPlay finished but didn’t produce a readable enrollment model."
            }
        }
    }

    nonisolated static func installedApp(at url: URL) -> InstalledApp? {
        let url = url.standardizedFileURL
        guard url.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
              url.resolvingSymlinksInPath().path == url.path else { return nil }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }

        let wrapper = url.appendingPathComponent("Wrapper", isDirectory: true)
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: wrapper, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return nil }
        let bundles = children.filter { $0.pathExtension.lowercased() == "app" }
        guard bundles.count == 1, let bundle = bundles.first?.standardizedFileURL,
              bundle.resolvingSymlinksInPath().path == bundle.path,
              let identifier = bundleIdentifier(in: bundle),
              ![identifier, url.lastPathComponent, bundle.lastPathComponent].contains(where: {
                  $0.localizedCaseInsensitiveContains("Fortnite")
              }),
              FileManager.default.fileExists(atPath: bundle.appendingPathComponent("SC_Info").path) else { return nil }

        // Reject embedded profiles, dangling symlinks and access errors without reading the profile.
        let profile = bundle.appendingPathComponent("embedded.mobileprovision")
        var profileInfo = stat()
        guard lstat(profile.path, &profileInfo) == -1, errno == ENOENT else { return nil }
        return InstalledApp(url: url, bundleID: identifier, device: info.st_dev, inode: info.st_ino)
    }

    nonisolated private static func bundleIdentifier(in bundle: URL) -> String? {
        let plist = bundle.appendingPathComponent("Info.plist")
        guard let values = try? plist.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, (1...1_048_576).contains(size),
              let data = try? Data(contentsOf: plist),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        else { return nil }
        return info["CFBundleIdentifier"] as? String
    }

    nonisolated static func installedWeatherApps() async -> [InstalledApp] {
        await discoverApps().filter { $0.bundleID == weatherID }
    }

    nonisolated static func discoverApps() async -> [InstalledApp] {
        applicationFolders.flatMap { folder in
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                           options: [.skipsHiddenFiles])) ?? []
        }
        .compactMap { installedApp(at: $0) }
        .sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
    }

    struct Build: Sendable {
        let url: URL
        let digest: String
    }

    nonisolated static func prepareBuild(at url: URL) async throws -> Build {
        let resolved = url.resolvingSymlinksInPath()
        guard resolved.isFileURL, FileManager.default.isExecutableFile(atPath: resolved.path),
              let digest = try? await V3ToolDownload().executableDigest(at: resolved, limit: .max) else {
            throw Failure.invalidExecutable
        }
        try await validateExecutable(at: resolved)
        guard (try? await V3ToolDownload().executableDigest(at: resolved, limit: .max)) == digest else {
            throw Failure.invalidExecutable
        }
        return Build(url: resolved, digest: digest)
    }

    nonisolated static func validateExecutable(at url: URL) async throws {
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard resolved.isFileURL else { throw Failure.invalidExecutable }
        var info = stat()
        guard lstat(resolved.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              FileManager.default.isExecutableFile(atPath: resolved.path) else {
            throw Failure.invalidExecutable
        }
        let bundled = resolved.deletingLastPathComponent().pathComponents.contains { component in
            ["app", "appex", "framework"].contains((component as NSString).pathExtension.lowercased())
                || ["payload", "wrapper"].contains(component.lowercased())
        }
        guard !bundled else { throw Failure.notUnfairPlay }

        let version = try await probe(resolved, argument: "--version")
        let firstLine = version.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        guard firstLine.range(of: #"^unfairplay version v?\d+(\.\d+)*"#,
                              options: [.regularExpression, .caseInsensitive]) != nil else {
            throw Failure.notUnfairPlay
        }

        let help = try await probe(resolved, argument: "--help")
        let commands = Set(help.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            guard line.first?.isWhitespace == true else { return nil }
            return line.split(whereSeparator: \.isWhitespace).first.map { $0.lowercased() }
        })
        guard commands.isSuperset(of: ["decrypt", "setup"]) else { throw Failure.notUnfairPlay }
    }

    nonisolated private static func probe(_ executable: URL, argument: String) async throws -> String {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("UnfairPlayCheck-\(UUID().uuidString)",
                                                                         isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }

        let process = Process()
        process.executableURL = executable
        process.arguments = [argument]
        process.currentDirectoryURL = directory
        process.environment = [
            "HOME": files.homeDirectoryForCurrentUser.path,
            "PATH": "/usr/bin:/bin",
            "TMPDIR": directory.path,
            "LC_ALL": "C"
        ]
        process.standardInput = FileHandle.nullDevice
        let output = BoundedOutput(limit: 8 * 1024)
        process.standardOutput = output.pipe
        process.standardError = output.pipe
        do {
            try process.run()
        } catch {
            output.close()
            throw Failure.notUnfairPlay
        }
        output.start()
        defer {
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
            output.close()
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while process.isRunning {
            try Task.checkCancellation()
            guard clock.now < deadline else { throw Failure.notUnfairPlay }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw Failure.notUnfairPlay
        }
        return String(decoding: await output.finish(waitingUpTo: .seconds(1)), as: UTF8.self)
    }

    nonisolated private final class BoundedOutput: @unchecked Sendable {
        let pipe = Pipe()
        private let limit: Int
        private let queue = DispatchQueue(label: "FnMacAssistant.UnfairPlayProbeOutput", qos: .utility)
        private var source: DispatchSourceRead?
        private var buffer = Data()
        private var finished = false
        private var waiter: CheckedContinuation<Data, Never>?

        init(limit: Int) {
            self.limit = limit
        }

        func start() {
            try? pipe.fileHandleForWriting.close()
            let reader = pipe.fileHandleForReading
            queue.async { [self] in
                let source = DispatchSource.makeReadSource(fileDescriptor: reader.fileDescriptor, queue: queue)
                source.setEventHandler { [weak self] in
                    guard let self else { return }
                    let chunk = reader.availableData
                    if chunk.isEmpty {
                        complete()
                    } else {
                        let room = max(0, limit - buffer.count)
                        buffer.append(chunk.prefix(room))
                    }
                }
                source.setCancelHandler { try? reader.close() }
                self.source = source
                source.activate()
            }
        }

        func finish(waitingUpTo timeout: DispatchTimeInterval) async -> Data {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    if finished {
                        continuation.resume(returning: buffer)
                    } else {
                        waiter = continuation
                        queue.asyncAfter(deadline: .now() + timeout) { [self] in complete() }
                    }
                }
            }
        }

        private func complete() {
            guard !finished else { return }
            finished = true
            source?.cancel()
            source = nil
            waiter?.resume(returning: buffer)
            waiter = nil
        }

        func close() {
            try? pipe.fileHandleForWriting.close()
            queue.async { [self] in complete() }
        }
    }

    static func downloadWeather(using ipaTool: URL, installing: () -> Void) async throws -> InstalledApp {
        guard await installedWeatherApps().isEmpty else {
            throw Failure.weatherAlreadyInstalled
        }

        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("WeatherSetup-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }
        let ipa = folder.appendingPathComponent("Weather.ipa")
        try await V3IPATool.download(at: ipaTool, appID: weatherStoreID, to: ipa)
        do {
            _ = try await V3IPAArchive.shared.inspect(ipa, expectedBundleID: weatherID)
        } catch {
            throw Failure.weatherInstallFailed
        }
        guard await installedWeatherApps().isEmpty else {
            throw Failure.weatherAlreadyInstalled
        }

        installing()
        guard NSWorkspace.shared.open(ipa) else { throw Failure.weatherInstallFailed }
        for _ in 0..<120 {
            let weather = await installedWeatherApps()
            if weather.count == 1, let app = weather.first { return app }
            if weather.count > 1 { break }
            try await Task.sleep(for: .seconds(1))
        }
        throw Failure.weatherInstallFailed
    }

    nonisolated private static let systemWeatherPath = "/Applications/Weather.app"

    nonisolated static func finishWeatherCleanup(_ app: InstalledApp) async -> Bool {
        guard app.bundleID == weatherID else { return false }
        if app.url.path == systemWeatherPath {
            var info = stat()
            return lstat(systemWeatherPath, &info) == -1 && errno == ENOENT
        }
        // Other install locations only use the original, unprivileged Trash workflow.
        guard applicationFolders.contains(where: { $0.path == app.url.deletingLastPathComponent().path }),
              installedApp(at: app.url) == app else { return false }
        do {
            try FileManager.default.trashItem(at: app.url, resultingItemURL: nil)
            return true
        } catch {
            return false
        }
    }

    nonisolated static func enroll(using build: Build, app: InstalledApp, modelDirectory: URL,
                                    temporaryWeather: InstalledApp?) async throws {
        try Task.checkCancellation()
        guard installedApp(at: app.url) == app else { throw Failure.invalidApp }
        let removeWeather = temporaryWeather == app && app.bundleID == weatherID
            && app.url.path == systemWeatherPath
        let weatherIdentity = removeWeather ? "\(app.device):\(app.inode)" : ""

        // Check that the private copy still matches the build the user approved.
        let script = """
        set -eu
        umask 077
        work=$(/usr/bin/mktemp -d /private/tmp/FnMacAssistant-enrollment.XXXXXXXX)
        trap '/bin/rm -r -- "$work"' EXIT
        /usr/bin/sudo -u "#$3" -- /bin/cat -- "$1" > "$work/unfairplay"
        digest=$(/usr/bin/shasum -a 256 "$work/unfairplay")
        [ "${digest%% *}" = "$5" ]
        /bin/chmod 700 "$work/unfairplay"
        /usr/bin/env -i PATH=/usr/bin:/bin TMPDIR="$work" "$work/unfairplay" setup --app "$2" --model-dir "$work/models" >/dev/null 2>&1
        /bin/rm -- "$work/unfairplay"
        /usr/sbin/chown -R "$3:$4" "$work"
        # Only remove the temporary app if it is still the same directory after setup.
        if [ -n "$6" ] && [ "$2" = /Applications/Weather.app ] &&
           [ "$(/usr/bin/stat -f '%d:%i' /Applications/Weather.app 2>/dev/null)" = "$6" ]; then
            /bin/rm -rf /Applications/Weather.app 2>/dev/null || true
        fi
        trap - EXIT
        /usr/bin/printf '%s' "$work"
        """
        let values = [script, build.url.path, app.url.path, String(getuid()), String(getgid()), build.digest, weatherIdentity]
        let output = try await Task.detached {
            try authorize(values)
        }.value

        let directory = URL(fileURLWithPath: output, isDirectory: true).standardizedFileURL
        let rootTemp = URL(fileURLWithPath: "/private/tmp", isDirectory: true).standardizedFileURL
        let files = FileManager.default
        guard directory.deletingLastPathComponent().path == rootTemp.path,
              directory.lastPathComponent.hasPrefix("FnMacAssistant-enrollment."),
              directory.path == directory.resolvingSymlinksInPath().path,
              (try files.attributesOfItem(atPath: directory.path)[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
        else { throw Failure.missingModel }
        defer { try? files.removeItem(at: directory) }

        let models = try files.contentsOfDirectory(at: directory.appendingPathComponent("models"),
                                                   includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard models.count == 1, let model = models.first?.standardizedFileURL,
              model.lastPathComponent.range(of: #"^[a-f0-9]{8}-[a-f0-9]{8}-[a-f0-9]{64}\.bin$"#,
                                           options: .regularExpression) != nil,
              model.path == model.resolvingSymlinksInPath().path,
              try model.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw Failure.missingModel
        }
        guard modelDirectory.path == modelDirectory.resolvingSymlinksInPath().path else {
            throw Failure.missingModel
        }
        try files.createDirectory(at: modelDirectory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let data = try Data(contentsOf: model)
        guard !data.isEmpty else { throw Failure.missingModel }
        let target = modelDirectory.appendingPathComponent(model.lastPathComponent)
        // Copy under the current user and publish without replacing an existing model.
        let staged = modelDirectory.appendingPathComponent(".\(UUID().uuidString)")
        guard files.createFile(atPath: staged.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw Failure.missingModel
        }
        defer { try? files.removeItem(at: staged) }
        try data.write(to: staged)
        do {
            try files.linkItem(at: staged, to: target)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            guard target.path == target.resolvingSymlinksInPath().path, try Data(contentsOf: target) == data else {
                throw Failure.missingModel
            }
        }
    }

    nonisolated private static func authorize(_ values: [String]) throws -> String {
        let appleScript = """
        on run argv
            set commandLine to "/bin/sh -c " & quoted form of (item 1 of argv) & " setup"
            repeat with i from 2 to count of argv
                set commandLine to commandLine & " " & quoted form of (item i of argv)
            end repeat
            return do shell script commandLine with administrator privileges
        end run
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", appleScript, "--"] + values
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        try process.runLogged("UnfairPlay", "Request administrator approval for setup")
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let result = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            if result.hasSuffix("(-128)") { throw Failure.authorizationCanceled }
            throw Failure.setupFailed
        }
        return result
    }
}

enum V3UnfairPlayReadiness {
    private struct Doctor: Decodable {
        struct Host: Decodable {
            struct Support: Decodable {
                let status: String?
                let endToEndDecryption: Bool?

                enum CodingKeys: String, CodingKey {
                    case status
                    case endToEndDecryption = "end_to_end_decryption"
                }
            }

            let productVersion: String?
            let buildVersion: String?
            let enrollmentSupport: Support?

            enum CodingKeys: String, CodingKey {
                case productVersion = "product_version"
                case buildVersion = "build_version"
                case enrollmentSupport = "enrollment_support"
            }
        }

        let schema: String?
        let host: Host?
    }

    enum Enrollment: Sendable {
        case found, missing, unknown
    }

    nonisolated static var modelDirectory: URL {
        if let custom = ProcessInfo.processInfo.environment["UNFAIRPLAY_MODEL_DIR"], custom.hasPrefix("/") {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/unfairplay/models", directoryHint: .isDirectory)
    }

    nonisolated static func savedEnrollment() -> Enrollment {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        do {
            let entries = try FileManager.default.contentsOfDirectory(
                at: modelDirectory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            let models = entries.filter { entry in
                guard entry.pathExtension.lowercased() == "bin",
                      let values = try? entry.resourceValues(forKeys: Set(keys)) else { return false }
                return values.isRegularFile == true && values.isSymbolicLink == false
            }
            return models.isEmpty ? .missing : .found
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .missing
        } catch {
            return .unknown
        }
    }

    static func hostNote(_ tool: URL, in directory: URL) async -> String? {
        guard let data = try? await V3IPAExport.runData(tool, name: "UnfairPlay doctor", arguments: ["doctor"],
                                                        in: directory, captureLimit: 256 * 1024,
                                                        timeout: .seconds(20)),
              let doctor = try? JSONDecoder().decode(Doctor.self, from: data),
              doctor.schema?.hasPrefix("unfairplay-doctor") == true,
              let host = doctor.host, let support = host.enrollmentSupport else { return nil }
        let status = support.status ?? ""
        let validated = support.endToEndDecryption ?? true
        guard !validated || ["unsupported", "validation-required"].contains(where: { status.contains($0) }) else {
            return nil
        }
        let version = [host.productVersion, host.buildVersion.map { "(\($0))" }]
            .compactMap { $0 }.joined(separator: " ")
        let system = version.isEmpty ? "this macOS build" : "macOS \(version)"
        let label = status.isEmpty ? "not validated" : status
        return "UnfairPlay reports \(system) as “\(label)”: end-to-end decryption isn’t validated on this build, so enrollment or decryption may fail until UnfairPlay supports it."
    }

    static func requireEnrollment(_ tool: URL, in directory: URL) async throws {
        guard savedEnrollment() == .missing else { return }
        ToolConsole.log("UnfairPlay", "No saved enrollment model in UnfairPlay’s models folder", failed: true)
        let note = await hostNote(tool, in: directory)
        if let note { ToolConsole.log("UnfairPlay", note, failed: true) }
        throw V3IPAExport.Failure.notEnrolled(hostNote: note)
    }
}
