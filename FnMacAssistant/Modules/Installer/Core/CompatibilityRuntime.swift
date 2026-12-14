import AppKit
import Foundation

nonisolated enum CompatibilityRuntime {
    static let schemaKey = "FnMacCompatibilityProfilesSchema"
    static let currentSchema = 3
    static let componentPaths = ["Contents/MacOS/Fortnite",
        "Contents/Resources/FnMacMemoryCompat.dylib",
        "Contents/Resources/FnMacFrameCompat.dylib",
        "Contents/Resources/FnMacAudioCompat.dylib"]
    static func supportsProfiles(_ app: URL) -> Bool {
        guard let info = try? ReleaseUpdater.plist(app.appendingPathComponent("Contents/Info.plist")) else { return false }
        return info[schemaKey] as? Int == currentSchema
    }
    static func needsUpdate(_ app:URL,from template:URL) -> Bool {
        let installed=ReleaseUpdater.build(app),shipped=ReleaseUpdater.build(template)
        guard installed<=shipped else {return false}
        if !supportsProfiles(app) || installed<shipped {return true}
        if let info=try? ReleaseUpdater.plist(app.appendingPathComponent("Contents/Info.plist")),
           (info["NSMicrophoneUsageDescription"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty != false {return true}
        for relative in componentPaths where relative.hasSuffix(".dylib") {
            guard let bundled=frameBytes(template.appendingPathComponent(relative)) else {continue}
            if frameBytes(app.appendingPathComponent(relative)) != bundled {return true}
        }
        return false
    }
    private static func frameBytes(_ url:URL) -> Data? {
        let fd=Darwin.open(url.path,O_RDONLY|O_NONBLOCK|O_CLOEXEC|O_NOFOLLOW)
        guard fd >= 0 else {return nil}
        let file=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer {try? file.close()}
        var st=stat()
        guard fstat(fd,&st)==0, (st.st_mode&S_IFMT)==S_IFREG, st.st_size>0,
              st.st_size<=2*1024*1024 else {return nil}
        guard let data=try? file.read(upToCount:Int(st.st_size)+1),
              data.count==Int(st.st_size) else {return nil}
        return data
    }
    static func enable(in target: URL, from template: URL, supportedGameVersions:Set<String> = ["44.00"], fault: (() throws -> Void)? = nil) throws {
        let fm = FileManager.default
        guard let identity = try InstallTransaction.existing(at: target) else {
            throw InstallTransactionError("Choose the Fortnite.app installed by FnMacInstaller.")
        }
        try InstallTransaction.ensureClosed(target)
        guard supportsProfiles(template) else { throw InstallTransactionError("This installer has no compatible profile runtime.") }
        guard ReleaseUpdater.build(target) <= ReleaseUpdater.build(template) else {
            throw InstallTransactionError("This game has newer compatibility components. Update FnMacInstaller first.")
        }
        guard try ReleaseUpdater.key(target) == ReleaseUpdater.key(template) else {
            throw InstallTransactionError("The installed game and this installer use different update keys.")
        }
        let game = target.appendingPathComponent("Contents/Resources/Fortnite.app")
        let info = try ReleaseUpdater.plist(game.appendingPathComponent("Info.plist"))
        guard info["CFBundleIdentifier"] as? String == "com.epicgames.FortniteGame",
              let gameVersion=info["CFBundleShortVersionString"] as? String,supportedGameVersions.contains(gameVersion),
              let executable = info["CFBundleExecutable"] as? String,
              !executable.isEmpty, ![".", ".."].contains(executable), !executable.contains("/"),
              AdapterLoader.isLinked(game.appendingPathComponent(executable)) else {
            throw InstallTransactionError("Profiles need a supported Fortnite installation with linked compatibility components.")
        }
        for app in [target, template] {
            try ReleaseUpdater.command("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        }
        let stage = target.deletingLastPathComponent().appendingPathComponent(".FnMacProfiles-" + UUID().uuidString + ".noindex")
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let candidate = stage.appendingPathComponent("Fortnite.app")
        try ReleaseUpdater.command("/bin/cp", ["-cR", target.path, candidate.path])
        for path in componentPaths {
            let source = template.appendingPathComponent(path)
            let properties = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard properties.isRegularFile == true, properties.isSymbolicLink != true else {
                throw InstallTransactionError("A bundled compatibility component is missing or invalid.")
            }
            try Data(contentsOf: source).write(to: candidate.appendingPathComponent(path), options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: candidate.appendingPathComponent(path).path)
        }
        let url = candidate.appendingPathComponent("Contents/Info.plist")
        var outer = try ReleaseUpdater.plist(url)
        let shipped = try ReleaseUpdater.plist(template.appendingPathComponent("Contents/Info.plist"))
        ReleaseUpdater.prepareGamePrivacy(&outer)
        outer[schemaKey] = currentSchema
        for key in ["CFBundleVersion", "CFBundleShortVersionString"] { outer[key] = shipped[key] }
        try PropertyListSerialization.data(fromPropertyList: outer, format: .xml, options: 0).write(to: url, options: .atomic)
        try ReleaseUpdater.command("/usr/bin/codesign", ["--force", "--sign", "-", "--timestamp=none", candidate.path])
        let verify: (URL) throws -> Void = {
            try ReleaseUpdater.command("/usr/bin/codesign", ["--verify", "--deep", "--strict", $0.path])
        }
        try verify(candidate)
        try InstallTransaction.commit(candidate, to: target, approved: identity, verify: verify, fault: fault)
    }
}
