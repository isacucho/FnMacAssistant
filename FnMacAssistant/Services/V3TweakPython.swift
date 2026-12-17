import Foundation

enum V3TweakPython {
    // The KBM patch uses f-strings and otherwise relies on APIs available in CPython 3.6.
    nonisolated static let minimumVersionLabel = "3.6"
    static let managedDirectory = URL.applicationSupportDirectory
        .appendingPathComponent("FnMacAssistant/Tools/Python/3.11.18-20261211", isDirectory: true)

    nonisolated struct Interpreter {
        let url: URL
        let major: Int
        let minor: Int

        var isSupported: Bool { major == 3 && minor >= 6 }
        var versionLabel: String { "\(major).\(minor)" }

        var homebrew: URL? {
            let path = url.resolvingSymlinksInPath().path
            for prefix in ["/opt/homebrew", "/usr/local"] where path.hasPrefix(prefix + "/Cellar/python") {
                let brew = URL(fileURLWithPath: prefix + "/bin/brew")
                if FileManager.default.isExecutableFile(atPath: brew.path) { return brew }
            }
            return nil
        }
    }

    enum Availability {
        case ready(URL)
        case update(Interpreter, brew: URL)
        case download
    }

    nonisolated static func executable(in directory: URL) -> URL {
        directory.appendingPathComponent("bin/python3")
    }

    static func probe(_ url: URL, in directory: URL) async -> Interpreter? {
        guard FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        let command = "import sys; print('%d.%d' % sys.version_info[:2])"
        guard let output = try? await V3IPAExport.runData(url, name: "Python version",
            arguments: ["-I", "-S", "-c", command], in: directory, captureLimit: 256, timeout: .seconds(4))
        else { return nil }
        let components = String(decoding: output, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".")
        guard components.count == 2, let major = Int(components[0]), let minor = Int(components[1]) else {
            return nil
        }
        return Interpreter(url: url, major: major, minor: minor)
    }

    static func update(using brew: URL) async throws -> URL {
        let files = FileManager.default
        let staging = files.temporaryDirectory.appendingPathComponent("FnMacAssistant-brew-python-\(UUID().uuidString)")
        try files.createDirectory(at: staging, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }
        // The old interpreter may belong to a versioned formula. Install Homebrew's current Python.
        _ = try await V3IPAExport.runData(brew, name: "Homebrew Python", arguments: ["install", "python"],
                                        in: staging, logOutput: true)
        let url = brew.deletingLastPathComponent().appendingPathComponent("python3")
        guard await probe(url, in: staging)?.isSupported == true else {
            throw V3IPAExport.Failure.invalidTool("Homebrew Python \(minimumVersionLabel) or later")
        }
        return url
    }

    static func availability(configuredPath: String) async throws -> Availability {
        let files = FileManager.default
        let staging = files.temporaryDirectory.appendingPathComponent("FnMacAssistant-python-\(UUID().uuidString)")
        try files.createDirectory(at: staging, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }

        let configured = (configuredPath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        let pathEntries = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":") ?? []
        let paths = [configured, "/opt/homebrew/bin/python3", "/usr/local/bin/python3",
                     "/Library/Frameworks/Python.framework/Versions/Current/bin/python3",
                     "/Library/Developer/CommandLineTools/usr/bin/python3"]
            + pathEntries.filter { $0.hasPrefix("/") }.map { String($0) + "/python3" }
            + [executable(in: managedDirectory).path]
        var seen = Set<URL>()
        var outdatedBrew: (Interpreter, URL)?
        for path in paths where path.hasPrefix("/") {
            try Task.checkCancellation()
            let url = URL(fileURLWithPath: path).standardizedFileURL
            let resolved = url.resolvingSymlinksInPath()
            // /usr/bin/python3 can prompt to install developer tools.
            guard resolved.path != "/usr/bin/python3", seen.insert(resolved).inserted,
                  let interpreter = await probe(url, in: staging) else { continue }
            if interpreter.isSupported { return .ready(url) }
            if let brew = interpreter.homebrew, outdatedBrew == nil {
                outdatedBrew = (interpreter, brew)
            }
        }
        try Task.checkCancellation()
        if let (interpreter, brew) = outdatedBrew { return .update(interpreter, brew: brew) }
        return .download
    }
}
