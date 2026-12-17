import Darwin
import Foundation

enum V3IPATool {
    enum Discovery: Equatable {
        case found(URL)
        case outdated(URL, String)
        case missing
        case unavailable(String)
    }

    struct StoreVersion: Equatable {
        let externalVersionID: String
        let displayVersion: String
    }

    enum Failure: LocalizedError {
        case terminal
        case timeout
        case invalidInput
        case missingAccount
        case missingLicense
        case storefrontUnavailable
        case rejected(String)
        case invalidResponse
        case invalidDestination

        var errorDescription: String? {
            switch self {
            case .terminal:
                return "Couldn’t communicate with IPATool."
            case .timeout:
                return "IPATool stopped responding. Check for a macOS permission prompt, then retry."
            case .invalidInput:
                return "Enter a valid Apple Account email, password, or verification code."
            case .missingAccount:
                return "IPATool has no Apple Account session. Sign in and try again."
            case .storefrontUnavailable:
                return "IPATool couldn’t resolve your App Store country because the storefront request failed."
            case .missingLicense:
                return "Get Fortnite from the App Store using this Apple Account, then try the download again."
            case .rejected(let operation):
                return "IPATool couldn’t \(operation). Check the tool version and any macOS Keychain prompt, then retry."
            case .invalidResponse:
                return "IPATool returned an unexpected response. Select a compatible version of IPATool."
            case .invalidDestination:
                return "Choose a new IPA file in an existing writable folder."
            }
        }
    }

    private struct Response: Decodable {
        var success: Bool?
        var email: String?
        var error: String?
        var displayVersion: String?
    }

    static var localInstallURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/FnMacAssistant/Tools/ipatool")
    }

    static let minimumVersion = V3ToolDownload.ipatoolVersion

    static func classifyVersion(_ output: String, at url: URL) -> Discovery? {
        let pattern = #/(?i)\bipatool\s+(?:version\s+)?v?([0-9]+\.[0-9]+\.[0-9]+)(-[0-9a-z.-]+)?(?=\s|\+|$)/#
        guard let match = output.firstMatch(of: pattern) else { return nil }
        let version = String(match.1)
        let comparison = version.compare(minimumVersion, options: .numeric)
        if comparison == .orderedAscending || (comparison == .orderedSame && match.2 != nil) {
            return .outdated(url, version + String(match.2 ?? ""))
        }
        return .found(url)
    }

    static func discover(preferredURL: URL? = nil) async -> Discovery {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            preferredURL,
            localInstallURL,
            URL(fileURLWithPath: "/opt/homebrew/bin/ipatool"),
            URL(fileURLWithPath: "/usr/local/bin/ipatool"),
            home.appendingPathComponent(".local/bin/ipatool")
        ].compactMap { $0 }
        var issue: String?
        for candidate in candidates {
            if Task.isCancelled { return .unavailable("IPATool lookup was canceled.") }
            do {
                let values = try candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true || values.isSymbolicLink == true,
                      FileManager.default.isExecutableFile(atPath: candidate.path) else {
                    issue = "IPATool cannot be executed at \(candidate.path). Check its permissions or choose another binary."
                    continue
                }
                let result = try await run(candidate, ["--version"], timeout: .seconds(5))
                guard result.status == 0, let discovery = classifyVersion(result.output, at: candidate) else {
                    issue = "Couldn’t verify the IPATool version at \(candidate.path). Select IPATool \(minimumVersion) or later."
                    continue
                }
                return discovery
            } catch {
                let error = error as NSError
                if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
                    continue
                }
                issue = "Couldn’t check \(candidate.path). Check its permissions or choose another binary."
            }
        }
        return issue.map(Discovery.unavailable) ?? .missing
    }

    static func account(at executable: URL) async throws -> String? {
        let result = try await run(executable, ["auth", "info", "--format", "json", "--non-interactive"])
        let response = responses(in: result.output).last
        if result.status == 0, response?.success == true, let email = response?.email, !email.isEmpty {
            return email
        }
        let message = response?.error?.lowercased() ?? ""
        if message.contains("key not found") || message.contains("item not found")
            || message.contains("item could not be found") {
            return nil
        }
        throw Failure.rejected("read the Apple Account session")
    }

    static func login(
        at executable: URL,
        email: String,
        password: String,
        verificationCode: @MainActor @escaping () async throws -> String
    ) async throws -> String {
        guard email.contains("@"), validTerminalInput(email), validTerminalInput(password) else {
            throw Failure.invalidInput
        }
        let result = try await run(executable, ["auth", "login", "--format", "json"], answer: { prompt in
            switch prompt {
            case .email:
                return email
            case .password:
                return password
            case .verificationCode:
                let value = try await verificationCode()
                guard value.utf8.count == 6,
                      value.utf8.allSatisfy({ (48...57).contains($0) }) else {
                    throw Failure.invalidInput
                }
                return value
            case .keychain:
                throw Failure.rejected("access the macOS Keychain")
            }
        })

        guard result.status == 0, let response = responses(in: result.output).last,
              response.success == true, let confirmedEmail = response.email,
              confirmedEmail.caseInsensitiveCompare(email) == .orderedSame else {
            throw Failure.rejected("sign in with the supplied Apple Account")
        }
        guard let storedEmail = try await account(at: executable),
              storedEmail.caseInsensitiveCompare(confirmedEmail) == .orderedSame else {
            throw Failure.missingAccount
        }
        return storedEmail
    }

    enum SidelightFailure: LocalizedError {
        case exit(Int32, String)
        case http(Int, endpoint: String?)
        case keychain
        case accountFormat

        // Only expose the status and a recognized public endpoint, never the raw login transcript.
        static func httpError(in terminal: Data) -> Self? {
            let text = String(decoding: terminal, as: UTF8.self)
                .replacingOccurrences(of: #"\x1B\[[0-9;]*m"#, with: "", options: .regularExpression)
            let pattern = #/(?i)HTTP request error\s+([45][0-9]{2})\b(?:\s+attempting to connect to\s+(https://[^\s]+))?/#
            guard let match = text.matches(of: pattern).last, let status = Int(match.1) else { return nil }
            let knownEndpoint = "https://gsa.apple.com/grandslam/GsService2"
            let endpoint = match.2?.prefix(while: { $0 != "?" && $0 != "#" })
            return .http(status, endpoint: endpoint == Substring(knownEndpoint) ? knownEndpoint : nil)
        }

        var errorDescription: String? {
            switch self {
            case .exit(let status, let stage):
                return "Sidelight exited with status \(status) while \(stage)."
            case .http(let status, let endpoint):
                let message = "Sidelight: HTTP request error \(status)"
                guard let endpoint else { return message }
                return "\(message) attempting to connect to \(endpoint)"
            case .keychain:
                return "Sidelight couldn’t access its signing session in Keychain. Unlock your login keychain and try again."
            case .accountFormat:
                return "FnMacAssistant couldn’t read the Sidelight account list. Check the selected Sidelight version."
            }
        }
    }

    // Use fixed descriptions only. Terminal output can include private account details.
    static func sidelightMessage(for error: Error, checkingAccount: Bool) -> String {
        let stage = checkingAccount ? "checking the selected account" : "signing in"
        switch error {
        case is CancellationError:
            return "Sign-in canceled."
        case let failure as SidelightFailure:
            return failure.localizedDescription
        case Failure.invalidInput:
            return Failure.invalidInput.localizedDescription
        case Failure.timeout:
            return "Sidelight timed out while \(stage). Check for a macOS permission prompt and try again."
        case Failure.terminal:
            return "Lost communication with Sidelight while \(stage)."
        case Failure.invalidResponse:
            return "Sidelight returned an unexpected response while \(stage)."
        default:
            let code = (error as NSError).code
            return "Couldn’t run Sidelight while \(stage) (error \(code)). Check the selected executable."
        }
    }

    static func signOutOfSidelight(at executable: URL) async throws {
        let result = try await run(executable, ["account", "logout"], timeout: .seconds(30), sidelightPrompts: true)
        guard result.status == 0 else { throw SidelightFailure.exit(result.status, "signing out") }
    }

    static func selectedSidelightName(at executable: URL) async throws -> String? {
        let result = try await run(executable, ["account", "list"], timeout: .seconds(15), sidelightPrompts: true)
        guard result.status == 0 else { throw SidelightFailure.exit(result.status, "checking the selected account") }
        return try parseSelectedSidelightName(result.output)
    }

    static func parseSelectedSidelightName(_ output: String) throws -> String? {
        let lines = output
            .replacingOccurrences(of: #"\x1B\[[0-?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isNewline)
        let marker = " (selected)"
        let header = #"^\[[^\r\n\]]*\b(?:INFO|DEBUG|TRACE|WARN|ERROR)\s+sidelight_cli::[^\]]+\]\s*"#
        for line in lines {
            let entry = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard entry.hasSuffix(marker) else { continue }
            // Account identifiers can be masked by the CLI logger.
            let account = String(entry.dropLast(marker.count))
                .replacingOccurrences(of: header, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            guard !account.isEmpty else { continue }
            guard account.hasPrefix("["), let close = account.firstIndex(of: "]") else {
                return "Sidelight"
            }
            let name = account[account.index(after: account.startIndex)..<close]
                .trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? "Sidelight" : name
        }
        if lines.contains(where: { $0.contains("Saved accounts:") || $0.contains("No accounts found") }) {
            return nil
        }
        throw SidelightFailure.accountFormat
    }

    static func signInToSidelight(
        at executable: URL,
        email: String,
        password: String,
        verificationCode: @MainActor @escaping () async throws -> String
    ) async throws {
        guard email.contains("@"), validTerminalInput(email), validTerminalInput(password) else {
            throw Failure.invalidInput
        }
        let arguments = ["account", "login", "--username", email]
        var stage = "waiting for the password prompt"
        let result = try await run(executable, arguments, sidelightPrompts: true) { prompt in
            switch prompt {
            case .email: return email
            case .password:
                stage = "waiting for a response after password entry"
                return password
            case .verificationCode:
                let code = try await verificationCode()
                stage = "completing two-factor verification"
                guard code.utf8.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) }) else {
                    throw Failure.invalidInput
                }
                return code
            case .keychain: throw Failure.terminal
            }
        }
        guard result.status == 0 else { throw SidelightFailure.exit(result.status, stage) }
    }

    static func signOut(at executable: URL) async throws {
        let result = try await run(executable, ["auth", "revoke", "--format", "json", "--non-interactive"])
        guard result.status == 0, responses(in: result.output).last?.success == true else {
            throw Failure.rejected("sign out")
        }
    }

    static func latestVersion(at executable: URL, appID: Int64) async throws -> StoreVersion {
        let result = try await run(executable, ["mcp"], mcpAppID: appID)
        let envelope: MCPResponse? = result.output.split(whereSeparator: \.isNewline).lazy
            .compactMap { try? JSONDecoder().decode(MCPResponse.self, from: Data($0.utf8)) }
            .first { $0.id == 2 }
        guard let versions = envelope?.result?.structuredContent, versions.success,
              UInt64(versions.latestExternalVersionID) != nil else {
            throw Failure.rejected("check the latest iOS release for this account")
        }

        let versionID = versions.latestExternalVersionID
        let metadata = try await run(executable, [
            "get-version-metadata", "--app-id", String(appID), "--platform", "iphone",
            "--external-version-id", versionID, "--format", "json", "--non-interactive"
        ])
        guard metadata.status == 0, let response = responses(in: metadata.output).last,
              response.success == true, let version = response.displayVersion, !version.isEmpty else {
            throw Failure.rejected("read the latest iOS release metadata")
        }
        return StoreVersion(externalVersionID: versionID, displayVersion: version)
    }

    typealias DownloadProgress = (_ received: Int64, _ total: Int64?, _ fraction: Double?, _ speed: String?) -> Void

    static func download(
        at executable: URL,
        appID: Int64,
        bundleID: String? = nil,
        externalVersionID: String? = nil,
        to destination: URL,
        progress: DownloadProgress? = nil
    ) async throws {
        let fileManager = FileManager.default
        guard destination.isFileURL, destination.pathExtension.lowercased() == "ipa",
              fileManager.isWritableFile(atPath: destination.deletingLastPathComponent().path),
              !fileManager.fileExists(atPath: destination.path) else {
            throw Failure.invalidDestination
        }

        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".ipatool-\(UUID().uuidString)", isDirectory: true)
        if bundleID == nil {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
        }
        defer {
            if bundleID == nil { try? fileManager.removeItem(at: staging) }
        }

        let archive = bundleID == nil ? staging.appendingPathComponent("Download.ipa") : destination
        var arguments = ["download"]
        if let bundleID {
            arguments += ["-b", bundleID]
        } else {
            arguments += ["--app-id", String(appID), "--platform", "iphone", "--format", "json", "--non-interactive"]
        }
        arguments += ["--output", archive.path]
        if let externalVersionID {
            arguments += ["--external-version-id", externalVersionID]
        }

        func attempt() async throws -> (status: Int32, output: String) {
            try await run(executable, arguments, timeout: .seconds(7200), download: archive,
                          downloadProgress: progress, terminalDownload: bundleID != nil)
        }

        var result = try await attempt()
        var licenseTarget = bundleID.map { ["-b", $0] }
        if bundleID != nil, result.status != 0,
           result.output.localizedCaseInsensitiveContains("available storefronts request failed") {
            try Task.checkCancellation()
            ToolConsole.log("IPATool", "Storefront lookup failed. Retrying using the App Store ID.")
            if fileManager.fileExists(atPath: archive.path) { try fileManager.removeItem(at: archive) }
            let appTarget = ["--app-id", String(appID)]
            arguments.replaceSubrange(1...2, with: appTarget)
            licenseTarget = appTarget
            result = try await attempt()
        }
        if let licenseTarget, requiresLicense(result.output) {
            try Task.checkCancellation()
            let purchase = try await run(executable, ["purchase"] + licenseTarget + ["--format", "json", "--non-interactive"])
            guard purchase.status == 0, responses(in: purchase.output).last?.success == true else {
                throw Failure.rejected("obtain the App Store license")
            }
            try Task.checkCancellation()
            if fileManager.fileExists(atPath: archive.path) { try fileManager.removeItem(at: archive) }
            progress?(0, nil, nil, nil)
            result = try await attempt()
        }
        if result.status != 0, result.output.localizedCaseInsensitiveContains("available storefronts request failed") {
            throw Failure.storefrontUnavailable
        }
        if requiresLicense(result.output) { throw Failure.missingLicense }
        guard result.status == 0, bundleID != nil || responses(in: result.output).last?.success == true else {
            throw Failure.rejected("download the requested IPA")
        }
        let values = try archive.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, (values.fileSize ?? 0) > 0 else { throw Failure.invalidResponse }
        try Task.checkCancellation()
        if archive != destination { try fileManager.moveItem(at: archive, to: destination) }
        if let size = values.fileSize { progress?(Int64(size), Int64(size), 1, nil) }
    }

    static func requiresLicense(_ output: String) -> Bool {
        output.localizedCaseInsensitiveContains("license is required")
    }

    private enum Prompt: CaseIterable {
        case email
        case password
        case verificationCode
        case keychain

        func matchesSidelight(_ output: String) -> Bool {
            switch self {
            case .email: output.contains("enter apple id email:")
            case .password: output.contains("enter password:")
            case .verificationCode:
                output.contains("enter 2fa code:")
                    || output.contains("enter the code sent to your device")
                    || output.contains("enter the code sent via sms")
            case .keychain: false
            }
        }

        func matches(_ line: String) -> Bool {
            switch self {
            case .email:
                return line.hasSuffix("enter apple id (email address or phone number): ")
                    || line.hasSuffix("enter apple id: ")
            case .password:
                return line.hasSuffix("enter password: ")
            case .verificationCode:
                return line.hasSuffix("enter 2fa code: ")
            case .keychain:
                return line.contains("enter passphrase to unlock") && line.hasSuffix(": ")
            }
        }
    }

    private struct MCPResponse: Decodable {
        struct Result: Decodable {
            struct Versions: Decodable {
                let success: Bool
                let latestExternalVersionID: String
            }

            let structuredContent: Versions?
        }

        let id: Int
        let result: Result?
    }

    private static func writeMCP(_ message: [String: Any], to input: FileHandle) throws {
        var payload = try JSONSerialization.data(withJSONObject: message)
        payload.append(10)
        try input.write(contentsOf: payload)
    }

    private static func validTerminalInput(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count < 1024
            && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    static func downloadSizes(in line: String) -> (received: Int64, total: Int64, fraction: Double?, speed: String?)? {
        let plain = line.replacingOccurrences(of: #"\x1B\[[0-?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
        let pattern = #/(?i)\(([0-9]+(?:[.,][0-9]+)?)\s*([kmgt]i?b|b)?\s*\/\s*([0-9]+(?:[.,][0-9]+)?)\s*([kmgt]i?b|b)\s*[,)]/#
        guard let match = plain.firstMatch(of: pattern) else { return nil }
        let scales: [String: Double] = [
            "b": 1, "kb": 1e3, "mb": 1e6, "gb": 1e9, "tb": 1e12,
            "kib": 1024, "mib": 1_048_576, "gib": 1_073_741_824, "tib": 1_099_511_627_776
        ]
        guard let received = Double(match.1.replacingOccurrences(of: ",", with: ".")),
              let total = Double(match.3.replacingOccurrences(of: ",", with: ".")),
              let receivedScale = scales[(match.2 ?? match.4).lowercased()], let totalScale = scales[match.4.lowercased()],
              let receivedBytes = Int64(exactly: (received * receivedScale).rounded()),
              let totalBytes = Int64(exactly: (total * totalScale).rounded()), totalBytes > 0 else { return nil }
        let percent = plain.firstMatch(of: #/(?i)downloading\s+([0-9]{1,3})\s*%/#)
            .flatMap { Double($0.1) }
            .flatMap { (0...100).contains($0) ? $0 / 100 : nil }
        let speed = plain.firstMatch(of: #/(?i),\s*([0-9]+(?:[.,][0-9]+)?)\s*([kmgt]i?b|b)\s*/s\s*\)/#)
            .map { "\($0.1) \($0.2)/s" }
        return (receivedBytes, totalBytes, percent, speed)
    }

    private static func responses(in output: String) -> [Response] {
        output.split(whereSeparator: \.isNewline).compactMap {
            try? JSONDecoder().decode(Response.self, from: Data($0.utf8))
        }
    }

    private static func run(
        _ executable: URL,
        _ arguments: [String],
        timeout: Duration = .seconds(180),
        download: URL? = nil,
        downloadProgress: DownloadProgress? = nil,
        terminalDownload: Bool = false,
        mcpAppID: Int64? = nil,
        sidelightPrompts: Bool = false,
        answer: ((Prompt) async throws -> String)? = nil
    ) async throws -> (status: Int32, output: String) {
        var masterFD: Int32 = -1
        var terminalFD: Int32 = -1
        guard openpty(&masterFD, &terminalFD, nil, nil, nil) == 0 else { throw Failure.terminal }
        let master = FileHandle(fileDescriptor: masterFD, closeOnDealloc: true)
        let terminal = FileHandle(fileDescriptor: terminalFD, closeOnDealloc: true)
        let stdout = Pipe()
        let readFD = stdout.fileHandleForReading.fileDescriptor
        let mcpInput = mcpAppID.map { _ in Pipe() }
        guard fcntl(masterFD, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(masterFD, F_SETFL, O_NONBLOCK) == 0,
              fcntl(readFD, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.terminal }

        // Keep even the unmasked verification prompt from echoing input back to the app.
        var settings = termios()
        guard tcgetattr(terminalFD, &settings) == 0 else { throw Failure.terminal }
        settings.c_lflag &= ~tcflag_t(ECHO | ECHONL)
        guard tcsetattr(terminalFD, TCSANOW, &settings) == 0 else { throw Failure.terminal }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if sidelightPrompts {
            process.environment = V3Sideloading.environment(for: executable)
        }
        if let mcpInput {
            process.standardInput = mcpInput
        } else {
            process.standardInput = terminal
        }
        let usesTerminalOutput = sidelightPrompts || terminalDownload
        if terminalDownload, let download {
            var environment = ProcessInfo.processInfo.environment
            environment["TMPDIR"] = download.deletingLastPathComponent().path
            environment["TERM"] = "xterm"
            process.environment = environment
        }
        process.standardOutput = usesTerminalOutput ? terminal : stdout
        process.standardError = terminal
        let tool = sidelightPrompts ? "Sidelight" : "IPATool"
        let operation: String
        switch arguments.first {
        case "--help", "--version": operation = "Check executable"
        case "account", "auth":
            switch arguments.dropFirst().first {
            case "login": operation = "Sign in"
            case "logout", "revoke": operation = "Sign out"
            default: operation = "Check account"
            }
        case "download": operation = "Download IPA"
        case "purchase": operation = "Obtain App Store license"
        case "mcp": operation = "List app versions"
        default: operation = "Read version metadata"
        }
        // MCP is a server we stop after the response, so its exit signal is expected.
        if mcpInput != nil {
            ToolConsole.command(tool, executable: executable, arguments: arguments)
            try process.run()
        } else {
            try process.runLogged(tool, operation)
        }
        defer {
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
        }
        try terminal.close()
        if let input = mcpInput?.fileHandleForWriting {
            try writeMCP([
                "jsonrpc": "2.0", "id": 1, "method": "initialize",
                "params": ["protocolVersion": "2025-06-18", "capabilities": [String: Any](),
                           "clientInfo": ["name": "FnMacAssistant", "version": "3.0"]]
            ], to: input)
        }

        let clock = ContinuousClock()
        var deadline = clock.now.advanced(by: timeout)
        var output = Data()
        var promptLine = Data()
        let showOutput = answer == nil && (sidelightPrompts || arguments.first == "download")
        var consoleBytes = Data()
        var hasTerminalTotal = false
        defer {
            if !consoleBytes.isEmpty { ToolConsole.output(tool, String(decoding: consoleBytes, as: UTF8.self)) }
        }
        func logOutput(_ bytes: ArraySlice<UInt8>) {
            guard showOutput else { return }
            for byte in bytes {
                if byte == 10 || byte == 13 {
                    let line = String(decoding: consoleBytes, as: UTF8.self)
                    if !line.trimmingCharacters(in: .whitespaces).isEmpty { ToolConsole.output(tool, line) }
                    if terminalDownload, let sizes = downloadSizes(in: line) {
                        hasTerminalTotal = true
                        downloadProgress?(sizes.received, sizes.total, sizes.fraction, sizes.speed)
                    }
                    consoleBytes.removeAll(keepingCapacity: true)
                } else if consoleBytes.count < 4096 {
                    consoleBytes.append(byte)
                }
            }
        }
        var buffer = [UInt8](repeating: 0, count: 4096)
        var nextCheck = clock.now
        var lastBytes = 0
        var didSendMCPRequest = false
        while true {
            try Task.checkCancellation()
            guard clock.now < deadline else { throw Failure.timeout }
            if let download, clock.now >= nextCheck {
                nextCheck = clock.now.advanced(by: .seconds(3))
                if let size = try? download.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > lastBytes {
                    lastBytes = size
                    if !hasTerminalTotal { downloadProgress?(Int64(size), nil, nil, nil) }
                    ToolConsole.log(tool, "Downloaded " + ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                }
            }
            let outputCount = usesTerminalOutput ? 0 : buffer.withUnsafeMutableBytes { read(readFD, $0.baseAddress, $0.count) }
            if outputCount > 0 {
                output.append(contentsOf: buffer.prefix(outputCount))
                if output.count > 262_144 { throw Failure.invalidResponse }
                if let appID = mcpAppID, let input = mcpInput?.fileHandleForWriting,
                   output.last == 10 {
                    let lines = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline)
                    let envelopes = lines.compactMap { line in
                        try? JSONDecoder().decode(MCPResponse.self, from: Data(line.utf8))
                    }
                    if envelopes.contains(where: { $0.id == 2 }) {
                        ToolConsole.log(tool, "Received version response")
                        return (0, String(decoding: output, as: UTF8.self))
                    }
                    if !didSendMCPRequest, envelopes.contains(where: { $0.id == 1 }) {
                        try writeMCP(["jsonrpc": "2.0", "method": "notifications/initialized"], to: input)
                        try writeMCP([
                            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
                            "params": ["name": "list_app_versions", "arguments": [
                                "app_id": appID, "platform": "iphone"
                            ]]
                        ], to: input)
                        didSendMCPRequest = true
                    }
                }
            } else if outputCount < 0, errno != EINTR && errno != EAGAIN {
                throw Failure.terminal
            }
            let count = buffer.withUnsafeMutableBytes { read(masterFD, $0.baseAddress, $0.count) }
            if count > 0 {
                let bytes = buffer.prefix(count)
                logOutput(bytes)
                if terminalDownload {
                    output.append(contentsOf: bytes)
                    if output.count > 16_384 { output.removeFirst(output.count - 16_384) }
                } else if sidelightPrompts && answer == nil {
                    output.append(contentsOf: bytes)
                    if output.count > 262_144 { throw Failure.invalidResponse }
                }
                if let answer {
                    promptLine.append(contentsOf: bytes)
                    if !sidelightPrompts, let breakIndex = promptLine.lastIndex(of: 10) {
                        promptLine.removeSubrange(...breakIndex)
                    }
                    if promptLine.count > 1024 { promptLine.removeFirst(promptLine.count - 1024) }
                    let line = String(decoding: promptLine, as: UTF8.self).lowercased()
                    if let prompt = Prompt.allCases.first(where: {
                        sidelightPrompts ? $0.matchesSidelight(line) : $0.matches(line)
                    }) {
                        if prompt == .verificationCode {
                            ToolConsole.log(tool, "Waiting for verification code")
                        }
                        promptLine.removeAll(keepingCapacity: true)
                        let input = try await answer(prompt)
                        try Task.checkCancellation()
                        try master.write(contentsOf: Data((input + "\n").utf8))
                        deadline = clock.now.advanced(by: timeout)
                    }
                }
                continue
            }
            if count < 0, errno == EINTR { continue }
            if count < 0, errno != EAGAIN && errno != EIO { throw Failure.terminal }
            if outputCount > 0 { continue }
            if outputCount == 0, !process.isRunning {
                if sidelightPrompts, process.terminationStatus != 0 {
                    let diagnostic = answer == nil ? output : promptLine
                    if diagnostic.range(of: Data("Keychain ".utf8)) != nil {
                        throw SidelightFailure.keychain
                    }
                    if let failure = SidelightFailure.httpError(in: diagnostic) { throw failure }
                }
                return (process.terminationStatus, String(decoding: output, as: UTF8.self))
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
