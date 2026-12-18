import Foundation

// The selected container can be a UUID, so WatchPaths must be generated per user.
actor DiscordPresenceService {
    static let shared = DiscordPresenceService()
    private let label = "local.FnMacDiscordRPC"
    private let domain = "gui/\(getuid())"
    private var plist: URL {
        URL.libraryDirectory.appending(path: "LaunchAgents/\(label).plist")
    }

    enum Failure: LocalizedError {
        case missingLog, missingHelper, conflict, registration(String)

        var errorDescription: String? {
            switch self {
            case .missingLog:
                return "Launch Fortnite once and select its container in FnMacAssistant before enabling Discord Rich Presence."
            case .missingHelper:
                return "The Discord helper is missing from this copy of FnMacAssistant."
            case .conflict:
                return "An unrecognized service already uses this name. Its configuration was left unchanged."
            case .registration(let reason):
                return "macOS could not change the Discord service. Check System Settings → General → Login Items & Extensions. \(reason)"
            }
        }
    }

    struct State: Sendable {
        let installed: Bool
        let needsRepair: Bool
    }

    private func launchctl(_ arguments: String...) throws -> (success: Bool, message: String) {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        let data = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus == 0, String(decoding: data, as: UTF8.self))
    }

    private func installedArguments() throws -> [String]? {
        guard FileManager.default.fileExists(atPath: plist.path) else { return nil }
        let data = try Data(contentsOf: plist)
        guard let job = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              job["Label"] as? String == label,
              let args = job["ProgramArguments"] as? [String], args.count == 2,
              args[0].hasSuffix("/FnMacDiscordAgent"), args[1].hasSuffix("/FortniteGame.log") else {
            throw Failure.conflict
        }
        return args
    }

    private func logPath(_ container: String) -> String {
        URL(filePath: container).appending(path: "Data/Documents/FortniteGame/Saved/Logs/FortniteGame.log").path
    }

    func state(container: String?) throws -> State {
        guard let args = try installedArguments() else { return State(installed: false, needsRepair: false) }
        let registered = try launchctl("print", "\(domain)/\(label)").success
        let changed = container.map { logPath($0) != args[1] } ?? false
        let bundled = Bundle.main.url(forAuxiliaryExecutable: "FnMacDiscordAgent")?.path
        return State(installed: true, needsRepair: !registered || changed || bundled != args[0])
    }

    private func unload() throws {
        let id = "\(domain)/\(label)"
        guard try launchctl("print", id).success else { return }
        let result = try launchctl("bootout", id)
        if !result.success { throw Failure.registration(result.message) }
    }

    func disable() throws {
        guard try installedArguments() != nil else { return }
        try unload()
        try FileManager.default.removeItem(at: plist)
    }

    func enable(container: String?) async throws {
        guard let container, FileManager.default.isReadableFile(atPath: logPath(container)) else {
            throw Failure.missingLog
        }
        guard let helper = Bundle.main.url(forAuxiliaryExecutable: "FnMacDiscordAgent"),
              FileManager.default.isExecutableFile(atPath: helper.path) else { throw Failure.missingHelper }
        let log = logPath(container)
        let job: [String: Any] = [
            "Label": label,
            "ProgramArguments": [helper.path, log],
            "WatchPaths": [log, URL(filePath: log).deletingLastPathComponent().path]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
        try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = try installedArguments() == nil ? nil : Data(contentsOf: plist)
        if old != nil { try unload() }
        do {
            try data.write(to: plist, options: .atomic)
            let result = try launchctl("bootstrap", domain, plist.path)
            guard result.success else { throw Failure.registration(result.message) }
            // Catch a game already in progress without waiting for a new log write.
            if await FortniteContainerWriteGuard.isFortniteRunning() {
                _ = try? launchctl("kickstart", "\(domain)/\(label)")
            }
        } catch {
            if let old {
                try old.write(to: plist, options: .atomic)
                _ = try? launchctl("bootstrap", domain, plist.path)
            } else {
                try? FileManager.default.removeItem(at: plist)
            }
            throw error
        }
    }
}
