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
        case weatherAlreadyInstalled
        case weatherInstallFailed
        case authorizationCanceled
        case setupFailed
        case missingModel

        var errorDescription: String? {
            switch self {
            case .invalidApp:
                "Select a Mac App Store installation of an iPhone or iPad app."
            case .invalidExecutable:
                "Select a readable, executable UnFairPlay binary."
            case .weatherAlreadyInstalled:
                "Multiple copies of iOS Weather were found, or another copy appeared during setup. Keep one copy and try again."
            case .weatherInstallFailed:
                "macOS didn’t finish installing Weather. If it appears in Applications, try setup again."
            case .authorizationCanceled:
                "Administrator authorization was canceled. You can retry setup."
            case .setupFailed:
                "UnfairPlay couldn’t enroll with this app. Check that the Mac App Store uses the same Apple Account as IPATool, or try a different iOS app."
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
        return Build(url: resolved, digest: digest)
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

    nonisolated static func trashTemporaryWeather(_ app: InstalledApp) throws {
        guard app.bundleID == weatherID,
              applicationFolders.contains(where: { $0.path == app.url.deletingLastPathComponent().path }),
              installedApp(at: app.url) == app else { throw Failure.invalidApp }
        try FileManager.default.trashItem(at: app.url, resultingItemURL: nil)
    }

    nonisolated static func enroll(using build: Build, app: InstalledApp, modelDirectory: URL) async throws {
        try Task.checkCancellation()
        guard installedApp(at: app.url) == app else { throw Failure.invalidApp }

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
        trap - EXIT
        /usr/bin/printf '%s' "$work"
        """
        let values = [script, build.url.path, app.url.path, String(getuid()), String(getgid()), build.digest]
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
