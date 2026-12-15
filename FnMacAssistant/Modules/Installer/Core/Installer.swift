import AppKit
import Darwin
import CryptoKit
import CoreServices
import UniformTypeIdentifiers

nonisolated struct InstallError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

nonisolated struct CommandResult {
    let status: Int32
    let log: String
}

nonisolated struct Installation {
    let app: URL
    let launcher: URL?
    let folder: URL
    let signature: CommandResult
    let platforms: [String]
    var experimental = false
    var backup:URL?
}

nonisolated enum SigningMetadata {
    static func clean(_ root: URL) throws {
        func cleanItem(_ item: URL) throws {
            var info = stat()
            guard lstat(item.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let type = info.st_mode & S_IFMT
            guard type == S_IFDIR || (type == S_IFREG && info.st_nlink == 1) else { return }
            for key in ["com.apple.FinderInfo", "com.apple.ResourceFork"] {
                if getxattr(item.path, key, nil, 0, 0, XATTR_NOFOLLOW) < 0 && errno == ENOATTR { continue }
                if removexattr(item.path, key, XATTR_NOFOLLOW) != 0 && errno != ENOATTR {
                    throw InstallError(message: "Could not remove \(key) from \(item.lastPathComponent): \(String(cString: strerror(errno)))")
                }
            }
        }
        try cleanItem(root)
        var failure: Error?
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [], errorHandler: { _, error in
            failure = error
            return false
        }) else { throw InstallError(message: "Cannot read staged application metadata.") }
        for case let file as URL in files { try cleanItem(file) }
        if let failure { throw failure }
    }
}

nonisolated enum Installer {
    static let fm = FileManager.default

    static func destination() throws -> URL {
        URL(fileURLWithPath: "/Applications", isDirectory: true)
    }

    static func command(_ executable: String, _ arguments: [String], log: URL) throws -> CommandResult {
        try Data().write(to: log)
        let logHandle = try FileHandle(forWritingTo: log)
        defer { try? logHandle.close() }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.standardOutput = logHandle
        task.standardError = logHandle
        try task.run()
        task.waitUntilExit()
        let reader = try FileHandle(forReadingFrom: log)
        defer { try? reader.close() }
        let bytes = try reader.read(upToCount: 4096) ?? Data()
        return CommandResult(status: task.terminationStatus, log: String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func preserveQuarantine(from source: URL, to app: URL) throws {
        let name = "com.apple.quarantine"
        let size = getxattr(source.path, name, nil, 0, 0, 0)
        if size < 0 && errno == ENOATTR { return }
        guard size >= 0, size <= 65536 else { throw InstallError(message: "Could not read the IPA security attributes.") }
        if size == 0 { return }
        var bytes = Data(count: size)
        let copied = bytes.withUnsafeMutableBytes { getxattr(source.path, name, $0.baseAddress, $0.count, 0, 0) }
        guard copied == size, bytes.withUnsafeBytes({ setxattr(app.path, name, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }) == 0 else {
            throw InstallError(message: "Could not preserve the original file quarantine attribute.")
        }
    }

    static func extract(_ input: URL, to out: URL, patch: Bool = false, replacement: InstallIdentity? = nil, register: Bool = true, allowUntested: Bool = false, optionalDylibs:[OptionalDylib] = [], keepPreviousApp:Bool = FnMacOptions.keepPreviousApp, progress: (String) -> Void) throws -> Installation {
        try OptionalDylibs.validateSelection(optionalDylibs)
        guard input.isFileURL, input.pathExtension.lowercased() == "ipa",
              try input.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw InstallError(message: "Choose a local .ipa file.")
        }

        let header = try FileHandle(forReadingFrom: input)
        let magic = try header.read(upToCount: 4)
        try header.close()
        guard magic == Data([0x50, 0x4b, 0x03, 0x04]) else {
            throw InstallError(message: "This file is not a valid IPA ZIP archive.")
        }

        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let scratch = out.appendingPathComponent(".FnMacInstaller-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: NSNumber(value: 0o700)])
        defer { try? fm.removeItem(at: scratch) }
        let expanded = scratch.appendingPathComponent("Expanded", isDirectory: true)
        try fm.createDirectory(at: expanded, withIntermediateDirectories: false)

        progress("Extracting the IPA…")
        let unpack = try command("/usr/bin/tar", [
            "-xkf", input.path, "--safe-writes", "--no-same-owner", "--no-same-permissions", "--no-acls", "--no-fflags",
            "-C", expanded.path
        ], log: scratch.appendingPathComponent("extraction.log"))
        guard unpack.status == 0 else {
            throw InstallError(message: "Extraction failed (exit code \(unpack.status)).\n\(unpack.log)")
        }

        progress("Checking the app bundle…")
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .linkCountKey]
        let payload = expanded.appendingPathComponent("Payload", isDirectory: true)
        let payloadValues = try? payload.resourceValues(forKeys: Set(keys))
        guard payloadValues?.isDirectory == true, payloadValues?.isSymbolicLink != true else {
            throw InstallError(message: "The IPA does not contain a valid Payload folder.")
        }
        let bundles = try fm.contentsOfDirectory(at: payload, includingPropertiesForKeys: keys)
            .filter { $0.pathExtension.lowercased() == "app" }
        guard bundles.count == 1, let bundle = bundles.first else {
            throw InstallError(message: "Expected exactly one .app inside Payload.")
        }
        let bundleValues = try bundle.resourceValues(forKeys: Set(keys))
        guard bundleValues.isDirectory == true, bundleValues.isSymbolicLink != true else {
            throw InstallError(message: "The IPA app bundle is not a regular directory.")
        }
        if let permission = try? fm.attributesOfItem(atPath: bundle.path)[.posixPermissions] as? NSNumber, permission.intValue & 0o7000 != 0 {
            throw InstallError(message: "The bundle contains unexpected permissions.")
        }
        var enumerationError: Error?
        guard let members = fm.enumerator(at: bundle, includingPropertiesForKeys: keys, errorHandler: { _, error in
            enumerationError = error
            return false
        }) else {
            throw InstallError(message: "Could not inspect the app bundle.")
        }
        for case let member as URL in members {
            let v = try member.resourceValues(forKeys: Set(keys))
            guard v.isSymbolicLink != true,
                  v.isDirectory == true || (v.isRegularFile == true && (v.linkCount ?? 1) == 1) else {
                throw InstallError(message: "The app contains a link or a special file.")
            }
        }
        if let enumerationError { throw enumerationError }

        let plist = bundle.appendingPathComponent("Info.plist")
        guard let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any],
              let executable = info["CFBundleExecutable"] as? String, !executable.isEmpty,
              executable != ".", executable != "..", !executable.contains("/"),
              (try? bundle.appendingPathComponent(executable).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw InstallError(message: "The app does not declare a valid executable.")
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
            throw InstallError(message: "The main executable is not a valid Mach-O file.")
        }
        if mode.intValue & 0o100 == 0 {
            try fm.setAttributes([.posixPermissions: NSNumber(value: (mode.intValue & 0o777) | 0o100)],
                                 ofItemAtPath: executableURL.path)
        }

        var validation: BuildValidationReceipt?
        if patch {
            progress("Refreshing tested IPA list…")
            _ = SupportedBuilds.refresh()
            validation = try Compatibility.patchKnownBuild(bundle, allowUntested:allowUntested)
            try Compatibility.prepare(bundle, scratch: scratch, validation:validation, optionalDylibs:optionalDylibs, progress:progress)
        }
        let signature = try command("/usr/bin/codesign", ["--verify", "--deep", "--strict", bundle.path], log: scratch.appendingPathComponent("signature.log"))
        if patch && signature.status != 0 {
            throw InstallError(message: "The prepared copy failed signature verification.\n" + signature.log)
        }
        try preserveQuarantine(from: input, to: bundle)
        let prepared = scratch.appendingPathComponent("Ready", isDirectory: true)
        try fm.createDirectory(at: prepared, withIntermediateDirectories: false)
        let stagedApp: URL
        if patch {
            stagedApp = try makeSingleApp(from: bundle, in: prepared, scratch: scratch)
            try preserveQuarantine(from: input, to: stagedApp)
        } else {
            stagedApp = prepared.appendingPathComponent(bundle.lastPathComponent, isDirectory: true)
            try fm.moveItem(at: bundle, to: stagedApp)
        }
        var finalApp: URL
        var backup:URL?
        if patch {
            finalApp = out.appendingPathComponent("Fortnite.app", isDirectory:true)
            backup = try InstallTransaction.commit(stagedApp,to:finalApp,approved:replacement,verify: { target in
                let check = try command("/usr/bin/codesign",["--verify","--deep","--strict",target.path],log:scratch.appendingPathComponent("installed-signature.log"))
                guard check.status == 0 else { throw InstallError(message:"The installed copy failed verification. " + check.log) }
            },preserveBackup:keepPreviousApp)
        } else {
            var suffix = 1
            let stem = stagedApp.deletingPathExtension().lastPathComponent
            while true {
                let name = suffix == 1 ? stagedApp.lastPathComponent : "\(stem) (\(suffix)).app"
                finalApp = out.appendingPathComponent(name,isDirectory:true)
                if !fm.fileExists(atPath:finalApp.path) && (try? fm.destinationOfSymbolicLink(atPath:finalApp.path)) == nil {
                    do { try fm.moveItem(at:stagedApp,to:finalApp);break }
                    catch let e as NSError where e.domain == NSCocoaErrorDomain && e.code == NSFileWriteFileExistsError {}
                }
                suffix += 1
                if suffix > 999 { throw InstallError(message:"Too many applications with the same name in the selected output folder.") }
            }
        }
        if patch && register { LSRegisterURL(finalApp as CFURL, true) }
        return Installation(app: finalApp, launcher: nil, folder: out, signature: signature,
                            platforms: patch ? ["MacOSX"] : (info["CFBundleSupportedPlatforms"] as? [String] ?? []),
                            experimental: validation?.tested == false,backup:backup)
    }

    static func makeSingleApp(from game: URL, in folder: URL, scratch: URL) throws -> URL {
        guard let resources = Bundle.main.resourceURL else { throw InstallError(message: "Installer resources are missing.") }
        let template = resources.appendingPathComponent("Fortnite.app")
        guard fm.fileExists(atPath: template.path) else { throw InstallError(message: "The bundled application template is missing. Re-extract the installer ZIP.") }
        let app = folder.appendingPathComponent("Fortnite.app")
        try fm.copyItem(at: template, to: app)
        try SigningMetadata.clean(app)
        let embedded = app.appendingPathComponent("Contents/Resources/Fortnite.app")
        try fm.moveItem(at: game, to: embedded)
        let entitlementFile = scratch.appendingPathComponent("launcher-entitlements.plist")
        let entitlements: [String:Bool] = [
            "com.apple.security.app-sandbox": true,
            "com.apple.security.network.client": true,
            "com.apple.security.network.server": true,
            "com.apple.security.cs.disable-library-validation": true
        ]
        try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
            .write(to: entitlementFile)
        let signed = try command("/usr/bin/codesign", ["--force", "--sign", "-", "--timestamp=none", "--entitlements", entitlementFile.path, app.path],
                                 log: scratch.appendingPathComponent("single-app-sign.log"))
        guard signed.status == 0 else { throw InstallError(message: "Application signing failed: " + signed.log) }
        let verified = try command("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path],
                                   log: scratch.appendingPathComponent("single-app-verify.log"))
        guard verified.status == 0 else { throw InstallError(message: "Application verification failed: " + verified.log) }
        try ("Open Fortnite.app directly from Finder or search for Fortnite in Spotlight.\n" +
             "The game, compatibility adapters and startup component are all inside that one app.\n" +
             "You can move Fortnite.app as a unit. There is no separate PlayFn / Play Fortnite app.\n" +
             "Local ad-hoc signing requires no Apple ID. This is still a sideloaded installation.\n" +
             "Microphone / voice chat are not enabled by the playback audio fix.\n")
            .write(to: folder.appendingPathComponent("READ ME.txt"), atomically: true, encoding: .utf8)
        return app
    }

}

nonisolated enum Compatibility {
    static let fm = FileManager.default
    static func fail(_ message: String) -> InstallError { InstallError(message: message) }
    static func memoryConstantOffset(_ binary: Data, old: Data) throws -> Int {
        guard !old.isEmpty, let match = binary.range(of: old),
              binary.range(of: old, in: match.upperBound..<binary.endIndex) == nil else {
            throw fail("The memory-configuration constant is missing or ambiguous. No patch was applied.")
        }
        return match.lowerBound
    }
    static func patchKnownBuild(_ app: URL, allowUntested: Bool = false) throws -> BuildValidationReceipt {
        let plist = app.appendingPathComponent("Info.plist")
        guard let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String:Any],
              info["CFBundleIdentifier"] as? String == "com.epicgames.FortniteGame",
              let version = info["CFBundleShortVersionString"] as? String,
              let name = info["CFBundleExecutable"] as? String,
              !name.isEmpty,name != ".",name != "..",!name.contains("/"),!name.contains("\\") else {
            throw fail("Choose an unprepared Fortnite IPA with a valid app identity and executable.")
        }
        guard SupportedBuilds.supportedVersions.contains(version) || allowUntested else {
            throw fail("Fortnite \(version) has not been validated by this installer. Tested versions: \(SupportedBuilds.versionDescription). Refresh the tested IPA list, or enable Allow untested Fortnite IPAs (experimental) in Settings to try this build. Your existing installation was not changed.")
        }
        guard ExperimentalIPA.validVersion(version) else { throw fail("Invalid Fortnite version metadata. No patch was applied.") }
        let executable = app.appendingPathComponent(name)
        let handle = try FileHandle(forReadingFrom: executable)
        defer { try? handle.close() }
        var digest = SHA256()
        while let data = try handle.read(upToCount: 1024*1024), !data.isEmpty { digest.update(data: data) }
        let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
        let tested = SupportedBuilds.accepts(hash,version:version)
        guard tested || allowUntested else {
            throw fail("Unverified Fortnite \(version) executable SHA-256: " + hash + "\nRefresh the IPA list, use a tested IPA or enable Allow untested Fortnite IPAs (experimental) in Settings. Your existing installation was not changed.")
        }
        let old = "RequiredEntitlements".data(using: .utf16LittleEndian)! + Data([0,0])
        let new = "OptionalEntitlements".data(using: .utf16LittleEndian)! + Data([0,0])
        var binary = try Data(contentsOf: executable)
        guard SHA256.hash(data:binary).map({String(format:"%02x",$0)}).joined() == hash else {
            throw fail("The executable changed during validation. No patch was applied.")
        }
        let offset = try memoryConstantOffset(binary, old: old)
        if !tested { try ExperimentalIPA.check(binary, memoryOffset:offset, constantLength:old.count) }
        binary.replaceSubrange(offset..<offset+old.count, with: new)
        try binary.write(to: executable, options: .atomic)
        return BuildValidationReceipt(version:version,sha256:hash,tested:tested)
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
    static func retarget(_ url: URL) throws -> String {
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
            if kind == 0x25 {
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
            if kind == 0x24 { foundVersion = true }
            if [0xc,0x80000018,0x8000001f,0x80000023].contains(kind) {
                let nameOffset = Int(try u32(command,8))
                guard nameOffset >= 24, nameOffset < command.count,
                      let zero = command[nameOffset...].firstIndex(of: 0) else { throw fail("Invalid library name.") }
                let name = String(decoding: command[nameOffset..<zero], as: UTF8.self)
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

    static let bypassLinkedName="FnMacBypass-V44.10.1.dylib"
    static let bypassMaximumSize=64*1024*1024

    struct DownloadedBypass {
        let name:String
        let version:String
        let data:Data
        var sha256:String {ReleaseUpdater.hash(data)}
    }

    static func downloadBypass(fetch:(URL,Int)throws->Data = {try ReleaseUpdater.download($0,limit:$1)})throws->DownloadedBypass {
        let name=BypassDownload.name
        guard BypassDownload.dylibURL.scheme=="https",BypassDownload.checksumURL.scheme=="https" else {
            throw fail("The base compatibility library download URL is not HTTPS.")
        }
        let checksum:Data
        do {checksum=try fetch(BypassDownload.checksumURL,1024)}
        catch {throw fail("Could not download \(name).sha256: \(error.localizedDescription)")}
        guard checksum.count<=1024,let expected=BypassDownload.digest(String(decoding:checksum,as:UTF8.self)) else {
            throw fail("\(name).sha256 does not contain a valid SHA-256 digest.")
        }
        let data:Data
        do {data=try fetch(BypassDownload.dylibURL,bypassMaximumSize)}
        catch {throw fail("Could not download \(name): \(error.localizedDescription)")}
        guard data.count<=bypassMaximumSize,BypassDownload.matches(data,digest:expected) else {
            throw fail("\(name) failed SHA-256 verification. The installation was stopped.")
        }
        try OptionalDylibs.validate(data)
        return DownloadedBypass(name:name,version:BypassDownload.version,data:data)
    }

    static func installBypass(_ bypass:DownloadedBypass,into app:URL)throws {
        try OptionalDylibs.validate(bypass.data)
        let keys:Set<URLResourceKey>=[.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey,.linkCountKey]
        let appValues=try app.resourceValues(forKeys:keys)
        guard appValues.isDirectory==true,appValues.isSymbolicLink != true else {throw fail("Invalid staged application folder.")}
        let frameworks=app.appendingPathComponent("Frameworks",isDirectory:true)
        if fm.fileExists(atPath:frameworks.path) || (try? frameworks.resourceValues(forKeys:keys).isSymbolicLink)==true {
            let values=try frameworks.resourceValues(forKeys:keys)
            guard values.isDirectory==true,values.isSymbolicLink != true else {throw fail("Invalid staged Frameworks folder.")}
        } else {try fm.createDirectory(at:frameworks,withIntermediateDirectories:false)}
        let target=frameworks.appendingPathComponent(bypassLinkedName)
        if fm.fileExists(atPath:target.path) || (try? target.resourceValues(forKeys:keys).isSymbolicLink)==true {
            let values=try target.resourceValues(forKeys:keys)
            guard values.isRegularFile==true,values.isSymbolicLink != true,(values.linkCount ?? 1)==1 else {
                throw fail("Invalid staged base compatibility library.")
            }
        }
        try bypass.data.write(to:target,options:.atomic)
        try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:target.path)
        let redundant = ["FnMacBypass-V44.10.2.dylib", "FnMacBypass-V44.12.0.dylib", bypass.name].filter { $0 != bypassLinkedName }
        let extras = try fm.contentsOfDirectory(at:frameworks,includingPropertiesForKeys:nil).filter { redundant.contains($0.lastPathComponent) }
        guard !extras.isEmpty else { return }
        for file in extras {
            let values = try file.resourceValues(forKeys:keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true, values.linkCount == 1 else {
                throw fail("Invalid extra library in Frameworks: \(file.lastPathComponent)")
            }
        }
        var scanFailed = false
        guard let files = fm.enumerator(at:app,includingPropertiesForKeys:Array(keys),errorHandler:{ _,_ in scanFailed=true; return false }) else {
            throw fail("Could not check library references.")
        }
        for case let file as URL in files {
            let values = try file.resourceValues(forKeys:keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  file.path != target.path, !extras.contains(where: { $0.path == file.path }) else { continue }
            let handle = try FileHandle(forReadingFrom:file)
            let magic = try handle.read(upToCount:4)
            try handle.close()
            guard let magic, [[0xcf,0xfa,0xed,0xfe],[0xca,0xfe,0xba,0xbe],[0xca,0xfe,0xba,0xbf]].contains(Array(magic)) else { continue }
            let binary = try Data(contentsOf:file,options:.alwaysMapped)
            if extras.contains(where: { blocksRemoval(binary,$0.lastPathComponent) }) {
                return
            }
        }
        guard !scanFailed else { throw fail("Could not check all library references.") }
        for extra in extras { try fm.removeItem(at:extra) }
    }

    static func machWord(_ data:Data,_ offset:Int,_ size:Int,big:Bool)->UInt64? {
        guard offset>=0,size>0,size<=8,data.count>=size,offset<=data.count-size else {return nil}
        var value:UInt64=0
        for index in 0..<size {
            value=value<<8|UInt64(data[data.startIndex+offset+(big ? index : size-1-index)])
        }
        return value
    }

    static func weakDylibNames(_ binary:Data)->[(range:Range<Int>,name:String)]? {
        guard let magic=machWord(binary,0,4,big:true) else {return nil}
        var slices=[(start:Int,size:Int)]()
        if magic==0xcffaedfe {
            slices=[(0,binary.count)]
        } else if magic==0xcafebabe || magic==0xcafebabf {
            let wide=magic==0xcafebabf
            let stride=wide ? 32 : 20
            guard let count=machWord(binary,4,4,big:true),count>0,count<=64 else {return nil}
            for index in 0..<Int(count) {
                let base=8+index*stride
                guard let offset=machWord(binary,base+8,wide ? 8 : 4,big:true),
                      let size=machWord(binary,base+(wide ? 16 : 12),wide ? 8 : 4,big:true),
                      offset<=UInt64(binary.count),size<=UInt64(binary.count)-offset else {return nil}
                slices.append((Int(offset),Int(size)))
            }
        } else {return nil}
        var names=[(range:Range<Int>,name:String)]()
        for slice in slices {
            guard slice.size>=32,machWord(binary,slice.start,4,big:true)==0xcffaedfe,
                  let ncmds=machWord(binary,slice.start+16,4,big:false),
                  let sizeofcmds=machWord(binary,slice.start+20,4,big:false),
                  sizeofcmds<=UInt64(slice.size-32) else {return nil}
            var cursor=slice.start+32
            let end=cursor+Int(sizeofcmds)
            for _ in 0..<Int(ncmds) {
                guard let cmd=machWord(binary,cursor,4,big:false),
                      let cmdsize=machWord(binary,cursor+4,4,big:false),
                      cmdsize>=8,cmdsize<=UInt64(end-cursor) else {return nil}
                if cmd==0x80000018 {
                    guard cmdsize>=24,let nameOffset=machWord(binary,cursor+8,4,big:false),
                          nameOffset>=24,nameOffset<cmdsize else {return nil}
                    let nameStart=binary.startIndex+cursor+Int(nameOffset)
                    let commandEnd=binary.startIndex+cursor+Int(cmdsize)
                    guard let terminator=binary[nameStart..<commandEnd].firstIndex(of:0),
                          let name=String(data:binary.subdata(in:nameStart..<terminator),encoding:.utf8) else {return nil}
                    names.append(((nameStart-binary.startIndex)..<(terminator-binary.startIndex),name))
                }
                cursor+=Int(cmdsize)
            }
        }
        return names
    }

    static func blocksRemoval(_ binary:Data,_ name:String)->Bool {
        let needle=Data(name.utf8)
        var hits=[Range<Int>]()
        var from=binary.startIndex
        while from<binary.endIndex,let found=binary.range(of:needle,in:from..<binary.endIndex) {
            hits.append((found.lowerBound-binary.startIndex)..<(found.upperBound-binary.startIndex))
            from=found.lowerBound+1
        }
        guard !hits.isEmpty else {return false}
        guard let weak=weakDylibNames(binary) else {return true}
        let covered=weak.filter { $0.name.split(separator:"/",omittingEmptySubsequences:false).last.map(String.init)==name }.map(\.range)
        return !hits.allSatisfy { hit in covered.contains { $0.lowerBound<=hit.lowerBound && hit.upperBound<=$0.upperBound } }
    }

    static func prepare(_ app: URL, scratch: URL, validation: BuildValidationReceipt? = nil, optionalDylibs:[OptionalDylib] = [], bypassFetcher:(URL,Int)throws->Data = {try ReleaseUpdater.download($0,limit:$1)}, progress:(String)->Void = {_ in}) throws {
        try OptionalDylibs.validateSelection(optionalDylibs)
        progress("Downloading and verifying base compatibility library…")
        let bypass=try downloadBypass(fetch:bypassFetcher)
        try installBypass(bypass,into:app)
        let optional=try OptionalDylibs.install(optionalDylibs,into:app)
        progress("Applying compatibility fixes and local signing…")
        guard let iterator = fm.enumerator(at: app, includingPropertiesForKeys: [.isRegularFileKey]) else {
            throw fail("Could not enumerate the bundle.")
        }
        var binaries = [URL]()
        var bundles = [URL]()
        var report = ["FnMacInstaller 2.2.1 — compatibility preparation", "Original IPA preserved. This copy uses local ad-hoc signing without an Apple ID.", "Compatibility adapters: memory estimate, landscape window, playback audio and UDP socket binding."]
        for case let item as URL in iterator {
            if ["app","appex","framework"].contains(item.pathExtension) { bundles.append(item) }
            guard (try item.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
            let handle = try FileHandle(forReadingFrom: item)
            let head = try handle.read(upToCount: 4) ?? Data()
            try handle.close()
            if headerIsMachO(head) { binaries.append(item) }
        }
        guard !binaries.isEmpty else { throw fail("The IPA contains no recognized binaries.") }
        report.append(validation?.report ?? "No tested-build receipt supplied.")
        report.append("Base compatibility library: \(bypass.name), version \(bypass.version), downloaded from \(BypassDownload.dylibURL.absoluteString); input SHA-256 \(bypass.sha256) verified; installed as Frameworks/\(bypassLinkedName).")
        report.append("The base library is managed independently of user-selected optional dylibs.")
        report.append(contentsOf:optional.report)
        report.append("Located the unique UTF-16 memory-configuration constant by content; RequiredEntitlements → OptionalEntitlements.")
        for binary in binaries {
            report.append(binary.path.replacingOccurrences(of: app.path+"/", with: "") + ": " + (try retarget(binary)))
        }
        let mainInfo = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Info.plist")), format: nil) as? [String:Any]
        guard let mainName = mainInfo?["CFBundleExecutable"] as? String else { throw fail("Missing main executable.") }
        try AdapterLoader.link(app.appendingPathComponent(mainName),additionalPaths:optional.paths)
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
                    if let resources = Bundle.main.resourceURL {
                        let icon = resources.appendingPathComponent("Fortnite.app/Contents/Resources/Fortnite.icns")
                        if fm.fileExists(atPath: icon.path) {
                            let installedIcon = app.appendingPathComponent("Fortnite.icns")
                            if fm.fileExists(atPath: installedIcon.path) { try fm.removeItem(at: installedIcon) }
                            try fm.copyItem(at: icon, to: installedIcon)
                            info["CFBundleIconFile"] = "Fortnite"
                        }
                    }
                    let landscape = ["UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight"]
                    for key in ["UISupportedInterfaceOrientations", "UISupportedInterfaceOrientations~ipad", "UISupportedInterfaceOrientations~iphone"] { info[key] = landscape }
                    info["UIDeviceFamily"] = [2]
                }
                try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: plist, options: .atomic)
            }
            let profile = bundle.appendingPathComponent("embedded.mobileprovision")
            if fm.fileExists(atPath: profile.path) { try fm.removeItem(at: profile) }
        }
        let entitlementFile = scratch.appendingPathComponent("local-entitlements.plist")
        let entitlements: [String:Bool] = [
            "com.apple.security.app-sandbox": true,
            "com.apple.security.network.client": true,
            "com.apple.security.network.server": true,
            "com.apple.security.cs.disable-library-validation": true
        ]
        try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
            .write(to: entitlementFile)
        func sign(_ path: URL, main: Bool = false) throws {
            var args = ["--force","--sign","-","--timestamp=none"]
            if main { args += ["--entitlements",entitlementFile.path] }
            args.append(path.path)
            let result = try Installer.command("/usr/bin/codesign",args,log: scratch.appendingPathComponent("signing.log"))
            guard result.status == 0 else { throw fail("Local signing failed for " + path.lastPathComponent + ":\n" + result.log) }
        }
        try SigningMetadata.clean(app)
        for binary in binaries { try sign(binary) }
        for bundle in bundles.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) { try sign(bundle) }
        report.append("Local entitlements: sandbox, network.client, network.server and disable-library-validation. No restricted iOS memory entitlements are added.")
        report.append("No ARM64 instructions, gameplay controls or global macOS settings were changed.")
        report.append("Reference: https://github.com/isacucho/FnMacAssistant/blob/main/FnMacAssistant/Services/PatchManager.swift")
        report.append("This installer does not generate provisioning profiles. Audio is playback-only; microphone and voice chat are not enabled.")
        try report.joined(separator: "\n").write(to: app.appendingPathComponent("FnMacInstaller-REPORT.txt"), atomically: true, encoding: .utf8)
        try sign(app, main: true)
    }
}
