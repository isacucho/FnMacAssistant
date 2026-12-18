import AppKit
import Combine

enum V3InstallMethod: String, CaseIterable, Identifiable {
    case sideloading
    case directInstall
    case exportIPA

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sideloading: "Sideload"
        case .directInstall: "Direct Install"
        case .exportIPA: "Export IPA"
        }
    }

    var detail: String {
        switch self {
        case .sideloading:
            "Signs and installs Fortnite on this Mac with Sidelight. Free Apple Personal Team profiles expire after seven days. Reinstall Fortnite when the profile expires."
        case .directInstall:
            "Prepares Fortnite for this Mac and signs it locally. App Store downloads use IPATool and UnfairPlay. You can also import a decrypted IPA."
        case .exportIPA:
            "Exports a decrypted and patched IPA for use with external signing services. Not recommended"
        }
    }
}

@MainActor
final class V3SetupModel: ObservableObject {
    static let shared = V3SetupModel()

    var needsEnrollment: Bool {
        guard let method else { return false }
        if method == .exportIPA { return true }
        return !email.isEmpty
    }

    var hasVerifiedEnrollment: Bool {
        unfairPlay != nil && verifiedEnrollment
    }

    var needsSidelightSession: Bool {
        method == .sideloading && !sidelightSignedIn
    }

    enum SetupRequirement: String {
        case method = "choose an installation method"
        case appleAccount = "Apple Account needed"
        case enrollment = "UnfairPlay enrollment needed"
        case sidelight = "Sidelight sign-in needed"
    }

    var pendingRequirement: SetupRequirement? {
        guard let method else { return .method }
        if method == .exportIPA && email.isEmpty { return .appleAccount }
        if needsEnrollment && !hasVerifiedEnrollment { return .enrollment }
        if needsSidelightSession { return .sidelight }
        return nil
    }

    var completed: Bool { pendingRequirement == nil }

    var setupStatusSummary: String {
        guard let pendingRequirement else { return "Setup complete" }
        return "Setup incomplete: " + pendingRequirement.rawValue
    }

    func refreshSetupStatus() async {
        await validateStoredUnfairPlay()
        await refreshEnrollment()
        if method == .sideloading { await checkSidelightSession() }
        acknowledgeSetupIfComplete()
    }

    private static let acknowledgedSetupKey = "v3SetupAcknowledgedComplete"

    var setupFingerprint: String? {
        guard let method else { return nil }
        return [method.rawValue, email.lowercased(), unfairPlay?.standardizedFileURL.path ?? "",
                method == .sideloading ? sidelight?.standardizedFileURL.path ?? "" : ""].joined(separator: "|")
    }

    var setupAcknowledged: Bool {
        guard let fingerprint = setupFingerprint else { return false }
        return UserDefaults.standard.string(forKey: Self.acknowledgedSetupKey) == fingerprint
    }

    var durableRequirementsMet: Bool {
        guard let method else { return false }
        if method == .exportIPA && email.isEmpty { return false }
        if needsEnrollment && (unfairPlay == nil || enrollmentPresence == .missing) { return false }
        if method == .sideloading && sidelight == nil { return false }
        return true
    }

    var needsSetupAtLaunch: Bool {
        if completed { return false }
        return !(setupAcknowledged && durableRequirementsMet)
    }

    func acknowledgeSetupIfComplete() {
        guard completed, let fingerprint = setupFingerprint else { return }
        UserDefaults.standard.set(fingerprint, forKey: Self.acknowledgedSetupKey)
    }

    func waitUntilIdle() async {
        var attempts = 0
        while busy && attempts < 300 {
            attempts += 1
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
    @Published private(set) var verifiedEnrollment = UserDefaults.standard.url(forKey: "v3VerifiedUnfairPlayURL") != nil
    @Published var installationTask: Task<Void, Never>?
    @Published var installationStatus: String?
    @Published var installationProgress: Double?
    @Published private(set) var sidelight = V3Sideloading.locateCLI()
    @Published private(set) var sidelightStatus: String?
    @Published private(set) var sidelightName: String?
    var sidelightSignedIn: Bool { sidelightName != nil }
    @Published private(set) var sidelightValidated = false
    @Published private(set) var checkingSidelightSession = false
    @Published private(set) var downloadingSidelight = false
    @Published private(set) var sidelightProgress: Double?
    private var sidelightDownloadTask: Task<Void, Never>?
    @Published private(set) var lastSideloadSource: URL?
    @Published private(set) var installedMethodLabel = "Installation method unknown"
    @Published private(set) var method = UserDefaults.standard.string(forKey: "v3InstallMethod")
        .flatMap(V3InstallMethod.init(rawValue:))
    @Published private(set) var email = UserDefaults.standard.string(forKey: "v3IPAToolEmail") ?? ""
    @Published private(set) var ipaTool: URL?
    @Published private(set) var outdatedIPATool: URL?
    @Published private(set) var ipaAccountError: String?
    @Published private(set) var toolStatus = "Check for IPATool to continue."
    @Published private(set) var ipaToolChecked = false
    @Published private(set) var busy = false
    @Published var verificationRequested = false
    @Published private(set) var verificationTool = "IPATool"
    @Published private(set) var publicVersion: String?
    @Published private(set) var checkingRelease = false
    @Published private(set) var releaseStatus: String?
    @Published private(set) var toolMissing = false
    @Published private(set) var enrollmentStatus: String?
    @Published private(set) var enrollmentPresence = EnrollmentPresence.checking
    @Published private(set) var enrollmentProgress: String?
    private var temporaryWeather: V3UnfairPlaySetup.InstalledApp?
    @Published private(set) var unfairPlay = UserDefaults.standard.url(forKey: "v3UnfairPlayURL")
    private var validatedUnfairPlayPath: String?
    static let fortniteStoreID: Int64 = 6483539426
    private var verification: CheckedContinuation<String, Error>?

    private struct ManagedDownload: Codable {
        let version: String
        let digest: String
    }

    private static let managedDownloadsKey = "v3ManagedToolDownloads"
    @Published private var managedDownloads: [String: ManagedDownload] = {
        guard let data = UserDefaults.standard.data(forKey: managedDownloadsKey) else { return [:] }
        return (try? JSONDecoder().decode([String: ManagedDownload].self, from: data)) ?? [:]
    }()
    @Published private(set) var updatingTool: V3Tool?
    @Published private(set) var toolUpdateMessages: [V3Tool: String] = [:]

    func toolURL(_ tool: V3Tool) -> URL? {
        switch tool {
        case .ipaTool: ipaTool ?? outdatedIPATool
        case .unfairPlay: unfairPlay
        case .sidelight: sidelight
        }
    }

    @Published private(set) var ipaToolBrew: URL?

    func canUpdateTool(_ tool: V3Tool) -> Bool {
        guard let url = toolURL(tool) else { return false }
        if tool == .ipaTool, ipaToolBrew != nil { return true }
        return managedDownloads[url.standardizedFileURL.path] != nil
    }

    func checkDownloadOwnership(_ tool: V3Tool) async {
        guard let url = toolURL(tool) else { return }
        let key = url.standardizedFileURL.path
        if let record = managedDownloads[key] {
            if let actualDigest = try? await V3ToolDownload().executableDigest(at: url),
               actualDigest != record.digest, !busy, toolURL(tool) == url,
               managedDownloads[key]?.digest == record.digest {
                setManagedDownload(nil, at: url)
            }
            return
        }

        // Earlier builds used dedicated local paths. Recognize only their unchanged release binaries.
        let managedURL: URL
        let digest: String
        switch tool {
        case .ipaTool:
            managedURL = V3IPATool.localInstallURL
            digest = V3ToolDownload.ipaToolSHA256
        case .unfairPlay:
            managedURL = V3UnfairPlaySetup.managedExecutable
            digest = V3ToolDownload.unfairPlaySHA256
        case .sidelight:
            managedURL = managedSidelight
            digest = V3ToolDownload.sidelightSHA256
        }
        guard url.standardizedFileURL.path == managedURL.standardizedFileURL.path,
              (try? await V3ToolDownload().executableDigest(at: url)) == digest, toolURL(tool) == url,
              !canUpdateTool(tool) else { return }
        setManagedDownload(ManagedDownload(version: tool.bundledVersion, digest: digest), at: url)
    }

    private func setManagedDownload(_ record: ManagedDownload?, at url: URL) {
        managedDownloads[url.standardizedFileURL.path] = record
        if let encoded = try? JSONEncoder().encode(managedDownloads) {
            UserDefaults.standard.set(encoded, forKey: Self.managedDownloadsKey)
        }
    }

    func updateTool(_ tool: V3Tool) async {
        guard !busy, !downloadingSidelight, !checkingSidelightSession, installationTask == nil,
              let url = toolURL(tool) else { return }
        busy = true
        updatingTool = tool
        toolUpdateMessages[tool] = nil
        defer {
            updatingTool = nil
            busy = false
        }
        if tool == .ipaTool, let brew = ipaToolBrew {
            guard IPAToolHomebrew.owner(of: url) == brew else {
                toolUpdateMessages[tool] = "IPATool changed. Check the executable again in IPATool Setup."
                return
            }
            do {
                let linked = try await IPAToolHomebrew.run(.upgrade, using: brew)
                await refreshIPATool(selection: linked)
                if ipaTool != nil {
                    toolUpdateMessages[tool] = "IPATool is up to date through Homebrew."
                }
            } catch {
                toolUpdateMessages[tool] = "Homebrew couldn’t update IPATool. Run “brew upgrade ipatool” in Terminal for details."
            }
            return
        }
        guard let record = managedDownloads[url.standardizedFileURL.path] else { return }
        do {
            let result = try await V3ToolDownload().update(tool, at: url, installedDigest: record.digest,
                                                            version: record.version)
            if let digest = result.installedDigest {
                setManagedDownload(ManagedDownload(version: result.version, digest: digest), at: url)
                if tool == .ipaTool {
                    await refreshIPATool(selection: url)
                    guard ipaTool != nil else { return }
                }
                toolUpdateMessages[tool] = "Updated \(tool.name) to \(result.version)."
            } else {
                toolUpdateMessages[tool] = "\(tool.name) \(result.version) is up to date."
            }
        } catch {
            toolUpdateMessages[tool] = error.localizedDescription
        }
    }

    func checkTool(selection: URL? = nil) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        await refreshIPATool(selection: selection)
    }

    var ipaToolSignedIn: Bool { ipaTool != nil && !email.isEmpty }

    func ensureIPAToolChecked() async {
        guard ipaTool == nil else { return }
        await waitUntilIdle()
        guard ipaTool == nil, !busy else { return }
        await checkTool()
    }

    private func refreshIPATool(selection: URL?) async {
        defer { ipaToolChecked = true }
        ipaAccountError = nil
        outdatedIPATool = nil
        let stored = UserDefaults.standard.url(forKey: "v3IPAToolURL")
        toolMissing = false
        ipaToolBrew = nil
        toolUpdateMessages[.ipaTool] = nil
        switch await V3IPATool.discover(preferredURL: selection ?? stored) {
        case .found(let url):
            ipaToolBrew = IPAToolHomebrew.owner(of: url)
            ipaTool = url
            UserDefaults.standard.set(url, forKey: "v3IPAToolURL")
            do {
                saveEmail(try await V3IPATool.account(at: url) ?? "")
                toolStatus = "IPATool is installed."
            } catch {
                ipaAccountError = error.localizedDescription
                toolStatus = error.localizedDescription
            }
        case .outdated(let url, let version):
            ipaTool = nil
            outdatedIPATool = url
            ipaToolBrew = IPAToolHomebrew.owner(of: url)
            toolStatus = "IPATool \(version) is installed. Update to \(V3IPATool.minimumVersion) or later to continue."
        case .missing:
            toolMissing = true
            ipaTool = nil
            toolStatus = "IPATool was not found in the standard locations."
        case .unavailable(let reason):
            ipaTool = nil
            toolStatus = reason
        }
    }

    func signIn(email: String, password: String) async {
        guard let ipaTool, !busy else { return }
        busy = true
        ipaAccountError = nil
        toolUpdateMessages[.ipaTool] = nil
        defer { busy = false }
        do {
            saveEmail(try await V3IPATool.login(at: ipaTool, email: email, password: password) {
                try await self.requestVerificationCode(for: "IPATool")
            })
            toolStatus = "Signed in to IPATool."
        } catch is CancellationError {
            toolStatus = "Sign-in canceled."
        } catch {
            ipaAccountError = error.localizedDescription
            toolStatus = error.localizedDescription
        }
    }

    private func requestVerificationCode(for tool: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            verification = continuation
            verificationTool = tool
            verificationRequested = true
        }
    }

    func checkSidelightSession() async {
        guard !checkingSidelightSession, !busy else { return }
        guard let sidelight else {
            sidelightName = nil
            return
        }
        sidelightValidated = false
        checkingSidelightSession = true
        defer { checkingSidelightSession = false }
        do {
            let name = try await V3IPATool.selectedSidelightName(at: sidelight)
            guard self.sidelight == sidelight, !Task.isCancelled else { return }
            sidelightValidated = true
            sidelightName = name
            sidelightStatus = nil
        } catch {
            guard self.sidelight == sidelight, !Task.isCancelled else { return }
            sidelightName = nil
            sidelightStatus = V3IPATool.sidelightMessage(for: error, checkingAccount: true)
        }
    }

    func signInToSidelight(email: String, password: String) async {
        guard let sidelight, sidelightValidated, !busy, !checkingSidelightSession else { return }
        sidelightName = nil
        busy = true
        sidelightStatus = "Signing in to Sidelight…"
        defer { busy = false }
        do {
            try await V3IPATool.signInToSidelight(at: sidelight, email: email, password: password) {
                try await self.requestVerificationCode(for: "Sidelight")
            }
        } catch {
            sidelightStatus = V3IPATool.sidelightMessage(for: error, checkingAccount: false)
            return
        }

        sidelightStatus = "Checking the selected Sidelight account…"
        do {
            sidelightName = try await V3IPATool.selectedSidelightName(at: sidelight)
            sidelightStatus = sidelightSignedIn ? nil : "Choose an active signing account in Sidelight."
        } catch {
            sidelightStatus = V3IPATool.sidelightMessage(for: error, checkingAccount: true)
        }
    }

    func signOutOfSidelight() async {
        guard let sidelight, !busy, !checkingSidelightSession else { return }
        busy = true
        defer { busy = false }
        do {
            try await V3IPATool.signOutOfSidelight(at: sidelight)
            sidelightName = nil
            sidelightStatus = "Signed out."
        } catch {
            sidelightStatus = "Sidelight couldn’t sign out. Check Keychain access and try again."
        }
    }

    func respondToVerification(_ code: String?) {
        let pending = verification
        verification = nil
        verificationRequested = false
        if let code {
            pending?.resume(returning: code)
        } else {
            pending?.resume(throwing: CancellationError())
        }
    }

    func signOut() async {
        guard let ipaTool, !busy else { return }
        busy = true
        ipaAccountError = nil
        toolUpdateMessages[.ipaTool] = nil
        defer { busy = false }
        do {
            try await V3IPATool.signOut(at: ipaTool)
            saveEmail("")
            verifiedEnrollment = false
            UserDefaults.standard.removeObject(forKey: "v3VerifiedUnfairPlayURL")
            toolStatus = "Signed out."
        } catch {
            ipaAccountError = error.localizedDescription
            toolStatus = error.localizedDescription
        }
    }

    private var releaseCheck: Task<Void, Never>?

    func checkRelease() async {
        if let releaseCheck {
            await releaseCheck.value
            return
        }
        let task = Task { await self.refreshRelease() }
        releaseCheck = task
        await task.value
        releaseCheck = nil
    }

    private func refreshRelease() async {
        checkingRelease = true
        defer { checkingRelease = false }
        do {
            let version = try await FortniteCatalogService().latestRelease(storefront: "us")?.version
            try Task.checkCancellation()
            publicVersion = version
            releaseStatus = version == nil ? "Fortnite isn’t listed in the U.S. App Store." : nil
            if let version {
                let defaults = UserDefaults.standard
                let key = "v3LastPublicFortniteVersion"
                let previous = defaults.string(forKey: key)
                defaults.set(version, forKey: key)
                if let previous, previous != version,
                   defaults.object(forKey: "notificationsEnabled") as? Bool ?? true {
                    NotificationHelper.shared.post(title: "Fortnite update available",
                                                   body: "Version \(version) is listed in the U.S. App Store.")
                }
            }
        } catch is CancellationError {
        } catch {
            releaseStatus = publicVersion == nil
                ? "The App Store check failed. Try again shortly."
                : "Couldn’t refresh the U.S. listing."
        }
    }

    @Published private(set) var ipaDownload: Task<Void, Never>?
    @Published private(set) var ipaProgress: Double?

    @Published private(set) var installingWithBrew = false

    struct IPAInstallPlan {
        let brew: URL?
        let package: IPAToolHomebrew.Package?
        let bytes: Int64?
    }

    func prepareIPAInstall(brew: URL?) async -> IPAInstallPlan? {
        guard !busy else { return nil }
        busy = true
        let previous = toolStatus
        toolStatus = "Checking download size…"
        defer {
            busy = false
            toolStatus = previous
        }
        if let brew {
            let package = try? await IPAToolHomebrew.package(using: brew)
            return IPAInstallPlan(brew: brew, package: package, bytes: package?.bytes)
        }
        let bytes = try? await V3ToolDownload().ipaDownloadSize()
        return IPAInstallPlan(brew: nil, package: nil, bytes: bytes)
    }

    func installIPATool(_ plan: IPAInstallPlan) {
        if let brew = plan.brew {
            Task { await installGlobalIPATool(using: brew, package: plan.package) }
        } else {
            installLocalIPATool()
        }
    }

    private func installLocalIPATool() {
        guard !busy else { return }
        busy = true
        toolStatus = "Downloading IPATool…"
        ipaDownload = Task { [self] in
            do {
                let installed = try await V3ToolDownload().installIPATool(to: V3IPATool.localInstallURL) { [weak self] value in
                    Task { @MainActor [weak self] in
                        guard let self, self.ipaDownload != nil, let value,
                              value >= (self.ipaProgress ?? 0) + 0.0001 || value == 1 else { return }
                        self.ipaProgress = value
                    }
                }
                setManagedDownload(ManagedDownload(version: V3Tool.ipaTool.bundledVersion,
                                                   digest: V3ToolDownload.ipaToolSHA256), at: installed)
                ipaDownload = nil
                ipaProgress = nil
                busy = false
                await checkTool(selection: installed)
            } catch {
                ipaDownload = nil
                ipaProgress = nil
                busy = false
                toolStatus = Task.isCancelled ? "Download canceled." : error.localizedDescription
            }
        }
    }

    private func installGlobalIPATool(using brew: URL, package: IPAToolHomebrew.Package?) async {
        guard !busy else { return }
        busy = true
        installingWithBrew = true
        toolStatus = "Installing IPATool with Homebrew…"
        let monitor = Task {
            guard let package else { return }
            while !Task.isCancelled {
                ipaProgress = package.progress()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        let installed = try? await IPAToolHomebrew.run(.install, using: brew)
        monitor.cancel()
        ipaProgress = nil
        installingWithBrew = false
        busy = false
        if let installed {
            await checkTool(selection: installed)
        } else {
            toolStatus = "Homebrew couldn’t install IPATool. Run “brew install ipatool” in Terminal for details or install locally."
        }
    }

    func setUnfairPlay(_ url: URL) {
        if unfairPlay != url {
            verifiedEnrollment = false
            UserDefaults.standard.removeObject(forKey: "v3VerifiedUnfairPlayURL")
        }
        unfairPlay = url
        UserDefaults.standard.set(url, forKey: "v3UnfairPlayURL")
    }

    @discardableResult
    func selectUnfairPlay(_ url: URL) async -> Bool {
        guard !busy, installationTask == nil else { return false }
        busy = true
        enrollmentStatus = nil
        enrollmentProgress = "Checking UnfairPlay…"
        defer {
            busy = false
            enrollmentProgress = nil
        }
        do {
            try await V3UnfairPlaySetup.validateExecutable(at: url)
        } catch {
            enrollmentStatus = error.localizedDescription
            return false
        }
        setUnfairPlay(url)
        validatedUnfairPlayPath = url.standardizedFileURL.path
        return true
    }

    func validateStoredUnfairPlay() async {
        guard let current = unfairPlay, !busy, installationTask == nil,
              validatedUnfairPlayPath != current.standardizedFileURL.path else { return }
        if (try? await V3UnfairPlaySetup.validateExecutable(at: current)) != nil {
            if unfairPlay == current { validatedUnfairPlayPath = current.standardizedFileURL.path }
            return
        }
        guard unfairPlay == current, !busy, installationTask == nil else { return }
        let managed = V3UnfairPlaySetup.managedExecutable
        if current.standardizedFileURL.path != managed.standardizedFileURL.path,
           FileManager.default.isExecutableFile(atPath: managed.path),
           (try? await V3UnfairPlaySetup.validateExecutable(at: managed)) != nil,
           unfairPlay == current, !busy, installationTask == nil {
            setUnfairPlay(managed)
            validatedUnfairPlayPath = managed.standardizedFileURL.path
            enrollmentStatus = "The selected file isn’t UnfairPlay, so FnMacAssistant switched to the downloaded UnfairPlay."
            return
        }
        guard unfairPlay == current else { return }
        unfairPlay = nil
        validatedUnfairPlayPath = nil
        clearEnrollmentVerification()
        UserDefaults.standard.removeObject(forKey: "v3UnfairPlayURL")
        enrollmentStatus = V3UnfairPlaySetup.Failure.notUnfairPlay.localizedDescription
    }

    enum EnrollmentPresence: Sendable {
        case checking, found, missing, unavailable
    }

    nonisolated private static var enrollmentDirectory: URL {
        V3UnfairPlayReadiness.modelDirectory
    }

    nonisolated private static func enrollmentFiles(in directory: URL) throws -> [URL] {
        guard directory.standardizedFileURL.path == directory.resolvingSymlinksInPath().path else {
            throw CocoaError(.fileReadNoPermission)
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        do {
            return try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
            ).filter { entry in
                guard entry.pathExtension.lowercased() == "bin" else { return false }
                let attributes = try entry.resourceValues(forKeys: keys)
                return attributes.isRegularFile == true && attributes.isSymbolicLink == false
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return []
        }
    }

    nonisolated static func findEnrollment() async -> EnrollmentPresence {
        do {
            return try enrollmentFiles(in: enrollmentDirectory).isEmpty ? .missing : .found
        } catch {
            return .unavailable
        }
    }

    nonisolated static func removeSavedEnrollment(in directory: URL) throws -> Int {
        let files = try enrollmentFiles(in: directory)
        return try files.reduce(into: 0) { count, url in
            try FileManager.default.removeItem(at: url)
            count += 1
        }
    }

    func refreshEnrollment() async {
        enrollmentPresence = await Self.findEnrollment()
        if enrollmentPresence == .found, let unfairPlay {
            markEnrollmentVerified(for: unfairPlay)
        } else {
            clearEnrollmentVerification()
        }
    }

    var hasUnfairPlayExecutable: Bool {
        guard let unfairPlay else { return false }
        return FileManager.default.isExecutableFile(atPath: unfairPlay.path)
    }

    func downloadUnfairPlay() async {
        guard !busy, installationTask == nil else { return }
        busy = true
        enrollmentStatus = nil
        enrollmentProgress = "Downloading UnfairPlay…"
        defer {
            busy = false
            enrollmentProgress = nil
        }
        do {
            let url = try await V3ToolDownload().installUnfairPlay(to: V3UnfairPlaySetup.managedExecutable)
            setManagedDownload(ManagedDownload(version: V3Tool.unfairPlay.bundledVersion,
                                               digest: V3ToolDownload.unfairPlaySHA256), at: url)
            setUnfairPlay(url)
            await refreshEnrollment()
        } catch {
            enrollmentStatus = error.localizedDescription
        }
    }

    func enrollUsingInstalledApp(at url: URL, confirmCustomBuild: @escaping (URL) -> Bool) async {
        guard let unfairPlay, !busy, installationTask == nil else { return }
        guard let app = V3UnfairPlaySetup.installedApp(at: url) else {
            enrollmentStatus = "The detected app is no longer eligible. Reopen setup to scan again or use Weather."
            return
        }
        await performEnrollment(using: unfairPlay, confirmCustomBuild: confirmCustomBuild) { app }
    }

    func enrollUsingWeather(confirmCustomBuild: @escaping (URL) -> Bool) async {
        guard let unfairPlay, !busy, installationTask == nil else { return }
        await performEnrollment(using: unfairPlay, confirmCustomBuild: confirmCustomBuild) {
            let installed = await V3UnfairPlaySetup.installedWeatherApps()
            if installed.count == 1, let weather = installed.first { return weather }
            guard installed.isEmpty else { throw V3UnfairPlaySetup.Failure.weatherAlreadyInstalled }
            guard let ipaTool = self.ipaTool, !self.email.isEmpty else {
                throw V3IPATool.Failure.missingAccount
            }
            self.enrollmentProgress = "Downloading Weather from the App Store…"
            let app = try await V3UnfairPlaySetup.downloadWeather(using: ipaTool) {
                self.enrollmentProgress = "Waiting for macOS to install Weather…"
            }
            self.temporaryWeather = app
            return app
        }
    }

    private func performEnrollment(
        using executable: URL,
        confirmCustomBuild: ((URL) -> Bool)?,
        app: () async throws -> V3UnfairPlaySetup.InstalledApp
    ) async {
        busy = true
        enrollmentStatus = nil
        enrollmentProgress = "Checking UnfairPlay…"
        defer {
            busy = false
            enrollmentProgress = nil
        }
        do {
            let build = try await V3UnfairPlaySetup.prepareBuild(at: executable)
            let expectedDigest = managedDownloads[executable.standardizedFileURL.path]?.digest
            guard build.digest == expectedDigest || confirmCustomBuild?(build.url) == true else { return }
            let installed = try await app()
            enrollmentProgress = "Waiting for administrator approval and enrollment…"
            try await V3UnfairPlaySetup.enroll(using: build, app: installed, modelDirectory: Self.enrollmentDirectory,
                                              temporaryWeather: temporaryWeather)
            if let weather = temporaryWeather, weather == installed {
                if await V3UnfairPlaySetup.finishWeatherCleanup(weather) {
                    temporaryWeather = nil
                    enrollmentStatus = "Setup complete. The temporary Weather app was removed."
                } else {
                    enrollmentStatus = "Setup complete. The temporary Weather app couldn’t be removed. You can remove it from Applications."
                }
            }
            await refreshEnrollment()
            guard enrollmentPresence == .found else { throw V3UnfairPlaySetup.Failure.missingModel }
        } catch {
            enrollmentStatus = error.localizedDescription
        }
    }

    private func clearEnrollmentVerification() {
        verifiedEnrollment = false
        UserDefaults.standard.removeObject(forKey: "v3VerifiedUnfairPlayURL")
    }

    func resetEnrollment() async {
        guard !busy, installationTask == nil else { return }
        busy = true
        defer { busy = false }
        verifiedEnrollment = false
        UserDefaults.standard.removeObject(forKey: "v3VerifiedUnfairPlayURL")
        do {
            let count = try await Task.detached {
                try Self.removeSavedEnrollment(in: Self.enrollmentDirectory)
            }.value
            await refreshEnrollment()
            enrollmentStatus = count == 0 ? "No saved enrollment files found." : "Saved enrollment deleted."
        } catch {
            await refreshEnrollment()
            enrollmentStatus = "Couldn’t finish deleting the saved enrollment. \(error.localizedDescription)"
        }
    }

    var hasManagedUnfairPlay: Bool { unfairPlay == V3UnfairPlaySetup.managedExecutable }

    func clearUnfairPlayExecutable() async {
        guard !busy, installationTask == nil else { return }
        busy = true
        defer { busy = false }
        if hasManagedUnfairPlay, let unfairPlay {
            do {
                try await Task.detached {
                    if FileManager.default.fileExists(atPath: unfairPlay.path) {
                        try FileManager.default.trashItem(at: unfairPlay, resultingItemURL: nil)
                    }
                }.value
                setManagedDownload(nil, at: unfairPlay)
            } catch {
                enrollmentStatus = "Couldn’t move UnfairPlay to the Trash. \(error.localizedDescription)"
                return
            }
        }
        unfairPlay = nil
        validatedUnfairPlayPath = nil
        enrollmentStatus = nil
        clearEnrollmentVerification()
        UserDefaults.standard.removeObject(forKey: "v3UnfairPlayURL")
    }

    func markEnrollmentVerified(for url: URL) {
        guard unfairPlay == url else { return }
        verifiedEnrollment = true
        UserDefaults.standard.set(url, forKey: "v3VerifiedUnfairPlayURL")
    }

    func rememberSideloadSource(_ url: URL) {
        if let lastSideloadSource { try? FileManager.default.removeItem(at: lastSideloadSource) }
        lastSideloadSource = url
    }

    func recordSideload(_ installed: V3Sideloading.Installation) {
        if let provisioningDate = installed.provisioningDate {
            UserDefaults.standard.set([
                "version": installed.version,
                "path": installed.url.path,
                "provisioningDate": provisioningDate
            ], forKey: "v3LastSideloadReceipt")
        }
        reconcileInstalledMethod()
    }

    func reconcileInstalledMethod() {
        let receipt = UserDefaults.standard.dictionary(forKey: "v3LastSideloadReceipt")
        let installed = V3Sideloading.installed()
        let matches = installed?.provisioningDate != nil
            && installed?.provisioningDate == receipt?["provisioningDate"] as? Date
            && installed?.version == receipt?["version"] as? String
            && installed?.url.path == receipt?["path"] as? String
        if let installed, V3DirectInstall.isStandalone(at: installed.url) || V3DirectInstall.isWrapper(at: installed.url) {
            installedMethodLabel = "Direct Install"
        } else {
            installedMethodLabel = matches ? "Sideloading" : "Installation method unknown"
        }
    }

    func setSidelight(_ url: URL) {
        UserDefaults.standard.set(url, forKey: "v3SidelightExecutable")
        sidelight = url
        sidelightValidated = false
        sidelightName = nil
        sidelightStatus = nil
    }

    private var managedSidelight: URL {
        V3Sideloading.managedCLI
    }

    var canDeleteSidelight: Bool {
        sidelight?.standardizedFileURL.path == managedSidelight.standardizedFileURL.path
    }

    func deleteSidelight() async {
        guard canDeleteSidelight, !busy, !downloadingSidelight, !checkingSidelightSession,
              installationTask == nil else { return }
        let url = managedSidelight
        busy = true
        defer { busy = false }
        do {
            try await Task.detached {
                let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard attributes.isRegularFile == true, attributes.isSymbolicLink == false else {
                    throw CocoaError(.fileWriteNoPermission)
                }
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }.value
            setManagedDownload(nil, at: url)
            UserDefaults.standard.removeObject(forKey: "v3SidelightExecutable")
            sidelightValidated = false
            sidelight = V3Sideloading.locateCLI()
            sidelightName = nil
            sidelightStatus = "Sidelight moved to the Trash."
        } catch {
            sidelightStatus = error.localizedDescription
        }
    }

    func downloadSidelight() {
        guard !busy, !downloadingSidelight else { return }
        downloadingSidelight = true
        sidelightProgress = nil
        sidelightStatus = nil
        sidelightDownloadTask = Task { [self] in
            defer {
                downloadingSidelight = false
                sidelightDownloadTask = nil
                sidelightProgress = nil
            }
            do {
                let url = try await V3ToolDownload().installSidelight(to: V3Sideloading.managedDirectory) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.downloadingSidelight, let progress,
                              progress >= (self.sidelightProgress ?? 0) + 0.01 || progress == 1 else { return }
                        self.sidelightProgress = progress
                    }
                }
                setManagedDownload(ManagedDownload(version: V3Tool.sidelight.bundledVersion,
                                                   digest: V3ToolDownload.sidelightSHA256), at: url)
                setSidelight(url)
            } catch let error as URLError where error.code == .cancelled && Task.isCancelled {
                sidelightStatus = "Download canceled."
            } catch is CancellationError {
                sidelightStatus = "Download canceled."
            } catch {
                sidelightStatus = error.localizedDescription
            }
        }
    }

    func cancelSidelightDownload() {
        sidelightDownloadTask?.cancel()
    }

    func setMethod(_ method: V3InstallMethod) {
        self.method = method
        UserDefaults.standard.set(method.rawValue, forKey: "v3InstallMethod")
    }

    private func saveEmail(_ email: String) {
        if self.email.caseInsensitiveCompare(email) != .orderedSame {
            releaseStatus = nil
            verifiedEnrollment = false
            UserDefaults.standard.removeObject(forKey: "v3VerifiedUnfairPlayURL")
        }
        self.email = email
        UserDefaults.standard.set(email, forKey: "v3IPAToolEmail")
    }
}

extension V3InstallMethod {
    var framePreferenceKey: String { "v3Compatibility.\(rawValue).frame" }
    var audioPreferenceKey: String { "v3Compatibility.\(rawValue).audio" }

    var compatibilitySelection: V3CompatibilitySelection {
        let defaults = UserDefaults.standard
        return V3CompatibilitySelection(
            frameEnabled: defaults.object(forKey: framePreferenceKey) as? Bool ?? (self == .directInstall),
            audioEnabled: defaults.object(forKey: audioPreferenceKey) as? Bool ?? (self == .directInstall)
        )
    }
}
