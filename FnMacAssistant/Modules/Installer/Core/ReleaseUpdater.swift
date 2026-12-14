import Foundation
import CryptoKit
import Darwin

nonisolated struct UpdateFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
nonisolated struct UpdatePayload: Codable {
    let name: String
    let size: Int
    let sha256: String
}
nonisolated struct UpdateManifest: Codable {
    let schema: Int
    let repository: String
    let version: String
    let build: Int
    let installer: UpdatePayload
    let compatibility: UpdatePayload
}
nonisolated struct ReleaseAsset: Decodable {
    let name: String
    let size: Int
    let browser_download_url: URL
}
nonisolated struct GitHubRelease: Decodable {
    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    let assets: [ReleaseAsset]
    func files(where match: (ReleaseAsset) -> Bool) -> [ReleaseAsset] { assets.filter(match) }
}
nonisolated enum BypassDownload {
    static let version = "44.14.0"
    static let name = "FnMacBypass-V44.14.0.dylib"
    static let dylibURL = URL(string: "https://github.com/AlexGRDev/FnMacInstaller/releases/download/bypass-V44.14.0/FnMacBypass-V44.14.0.dylib")!
    static let checksumURL = URL(string: "https://github.com/AlexGRDev/FnMacInstaller/releases/download/bypass-V44.14.0/FnMacBypass-V44.14.0.dylib.sha256")!
    static func digest(_ text: String) -> String? {
        let value = (text.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? "").lowercased()
        return value.count == 64 && value.allSatisfy({ $0.isHexDigit }) ? value : nil
    }
    static func matches(_ data: Data, digest expected: String) -> Bool {
        !data.isEmpty && ReleaseUpdater.hash(data) == expected.lowercased()
    }
}
nonisolated struct VerifiedUpdate {
    let manifest: UpdateManifest
    let release: GitHubRelease
    let publicKeys: [Data]
}

nonisolated enum ReleaseUpdater {
    static let repository = "JustPatrox/FnMacInstaller"
    static let fm = FileManager.default
    static let maximumPayload = 64*1024*1024
    static func fail(_ message: String) -> UpdateFailure { UpdateFailure(message: message) }
    static func prepareGamePrivacy(_ info:inout [String:Any]) {
        let key="NSMicrophoneUsageDescription"
        if let text=info[key] as? String,!text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {return}
        info[key]="Fortnite requests microphone access for voice chat. You can deny access and keep playing."
    }
    static func build(_ app: URL) -> Int {
        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String:Any] else { return 0 }
        return Int(info["CFBundleVersion"] as? String ?? "") ?? 0
    }
    static func key(_ app: URL) throws -> Data {
        let bytes = try Data(contentsOf: app.appendingPathComponent("Contents/Resources/UpdatePublicKey.bin"))
        guard bytes.count == 32 else { throw fail("The update verification key is missing or invalid.") }
        return bytes
    }
    static let additionalKeyFiles = ["UpdatePublicKey-macbook.bin"]
    static func keys(_ app: URL) throws -> [Data] {
        var result = [try key(app)]
        for name in additionalKeyFiles {
            let url = app.appendingPathComponent("Contents/Resources/"+name)
            guard fm.fileExists(atPath:url.path) else { continue }
            let bytes = try Data(contentsOf:url)
            guard bytes.count == 32 else { throw fail("The update verification key "+name+" is invalid.") }
            result.append(bytes)
        }
        return result
    }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format:"%02x",$0) }.joined() }
    static func verifyManifest(_ bytes: Data, signature: Data, key: Data) throws -> UpdateManifest {
        try verifyManifest(bytes,signature:signature,keys:[key])
    }
    static func verifyManifest(_ bytes: Data, signature: Data, keys: [Data]) throws -> UpdateManifest {
        guard bytes.count <= 128*1024, signature.count == 64, !keys.isEmpty else { throw fail("The update manifest signature is invalid.") }
        let trusted = keys.contains { key in
            guard let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation:key) else { return false }
            return publicKey.isValidSignature(signature, for:bytes)
        }
        guard trusted else { throw fail("The update manifest signature is invalid: it does not match any trusted update key.") }
        let manifest = try JSONDecoder().decode(UpdateManifest.self, from:bytes)
        guard manifest.schema == 1, manifest.repository == repository,
              manifest.build > 0, validVersion(manifest.version) else { throw fail("Unsupported update manifest.") }
        for payload in [manifest.installer, manifest.compatibility] {
            guard payload.name.hasSuffix(".zip"), !payload.name.contains("/"), !payload.name.contains("\\"),
                  !payload.name.contains(".."), payload.size > 0, payload.size <= maximumPayload,
                  payload.sha256.count == 64, payload.sha256.allSatisfy({ $0.isHexDigit }) else { throw fail("Invalid update payload metadata.") }
        }
        return manifest
    }
    static func allowed(_ url: URL) -> Bool {
        url.scheme == "https" && ["api.github.com","github.com","release-assets.githubusercontent.com","objects.githubusercontent.com"].contains(url.host?.lowercased() ?? "")
    }
    static func download(_ url: URL, limit: Int) throws -> Data {
        guard allowed(url) else { throw fail("Unexpected update server.") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 20
        let receiver = BoundedUpdateDownload(limit:limit)
        let session = URLSession(configuration:configuration,delegate:receiver,delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url:url)
        request.setValue("FnMacInstaller",forHTTPHeaderField:"User-Agent")
        request.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept")
        let task = session.dataTask(with:request);task.resume()
        guard receiver.completed.wait(timeout:.now()+22) == .success else { task.cancel();throw fail("Update request timed out.") }
        if let error = receiver.error { throw error }
        return receiver.bytes
    }
    static func acquireLock(_ target: URL) throws -> Int32 {
        let name = ".FnMacUpdate-"+String(hash(Data(target.standardizedFileURL.path.utf8)).prefix(12))+".lock"
        let path = target.deletingLastPathComponent().appendingPathComponent(name).path
        let descriptor = Darwin.open(path,O_RDWR|O_CREAT|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard descriptor >= 0 else { throw fail("The application folder is not writable.") }
        guard flock(descriptor,LOCK_EX|LOCK_NB) == 0 else { Darwin.close(descriptor);throw fail("Another update is already running.") }
        return descriptor
    }
    static func asset(_ release: GitHubRelease, name: String, limit: Int) throws -> ReleaseAsset {
        let matches = release.assets.filter { $0.name == name }
        guard matches.count == 1, let value = matches.first, value.size > 0, value.size <= limit,
              value.browser_download_url.absoluteString.lowercased().hasPrefix("https://github.com/"+repository.lowercased()+"/releases/download/") else { throw fail("The release is missing a valid update asset.") }
        return value
    }
    static func validVersion(_ version: String) -> Bool {
        version.count < 40 && version.range(of:"^[0-9]+\\.[0-9]+\\.[0-9]+$",options:.regularExpression) != nil
    }
    static func compatibleGameVersions(_ metadata:[String:Any]) throws -> Set<String> {
        let versions:[String]
        if let raw=metadata["SupportedGameVersions"] {
            guard let list=raw as? [String] else { throw fail("Invalid supported-game-version metadata.") }
            versions=list
        } else if let legacy=metadata["GameVersion"] as? String { versions=[legacy] }
        else { throw fail("Missing supported-game-version metadata.") }
        guard !versions.isEmpty,versions.count<=64,Set(versions).count==versions.count,
              versions.allSatisfy({$0.count<=32 && $0.range(of:"\\A[0-9]+(?:\\.[0-9]+){1,3}\\z",options:.regularExpression) != nil}) else {
            throw fail("Invalid supported-game-version metadata.")
        }
        return Set(versions)
    }
    static func release(for manifest: UpdateManifest) throws -> GitHubRelease {
        guard validVersion(manifest.version) else { throw fail("Invalid release version.") }
        let tag = "v"+manifest.version
        let prefix = "https://github.com/"+repository+"/releases/download/"+tag+"/"
        return GitHubRelease(tag_name:tag,draft:false,prerelease:false,assets:[manifest.installer,manifest.compatibility].map {
            ReleaseAsset(name:$0.name,size:$0.size,browser_download_url:URL(string:prefix+$0.name)!)
        })
    }
    static let automaticCheckInterval:TimeInterval=2*3600
    static func shouldCheck(last:TimeInterval,now:TimeInterval,force:Bool)->Bool {
        force || last<=0 || now<last || now-last>=automaticCheckInterval
    }
    static func latest(for app: URL, force: Bool = false, cache: UserDefaults = .standard,
                       now:Date = Date(),fetch:(URL,Int)throws->Data = download) throws -> VerifiedUpdate? {
        let cacheKey = "GitHubUpdateLastCheck."+repository
        let last = cache.double(forKey:cacheKey)
        guard shouldCheck(last:last,now:now.timeIntervalSince1970,force:force) else {return nil}
        let base = "https://github.com/"+repository+"/releases/"
        let bytes = try fetch(URL(string:base+"latest/download/update-manifest.json")!,128*1024)
        let unsigned = try JSONDecoder().decode(UpdateManifest.self,from:bytes)
        guard validVersion(unsigned.version) else { throw fail("Invalid release version.") }
        let signature = try fetch(URL(string:base+"download/v"+unsigned.version+"/update-manifest.sig")!,128)
        let publicKeys = try keys(app)
        let manifest = try verifyManifest(bytes,signature:signature,keys:publicKeys)
        let release = try release(for:manifest)
        cache.set(now.timeIntervalSince1970, forKey:cacheKey)
        guard manifest.build > build(app) else { return nil }
        return VerifiedUpdate(manifest:manifest,release:release,publicKeys:publicKeys)
    }
    static func payload(_ update: VerifiedUpdate, installer: Bool) throws -> (Data,UpdatePayload) {
        let expected = installer ? update.manifest.installer : update.manifest.compatibility
        let remote = try asset(update.release,name:expected.name,limit:maximumPayload)
        guard remote.size == expected.size else { throw fail("Update size metadata does not match.") }
        let data = try download(remote.browser_download_url,limit:expected.size)
        try verifyPayload(data,expected:expected)
        return (data,expected)
    }
    static func verifyPayload(_ data: Data, expected: UpdatePayload) throws {
        guard data.count == expected.size, hash(data) == expected.sha256.lowercased() else { throw fail("The downloaded update failed SHA-256 verification.") }
    }
    @discardableResult static func command(_ executable: String, _ arguments: [String]) throws -> String {
        let task = Process(); task.executableURL = URL(fileURLWithPath:executable); task.arguments = arguments
        let output = Pipe(); task.standardOutput = output; task.standardError = output
        try task.run()
        let data = output.fileHandleForReading.readDataToEndOfFile(); task.waitUntilExit()
        let log = String(decoding:data.prefix(8192),as:UTF8.self)
        guard task.terminationStatus == 0 else { throw fail("Update command failed: "+log) }
        return log
    }
    static func unpack(_ bytes: Data, under parent: URL) throws -> URL {
        let stage = parent.appendingPathComponent(".FnMacUpdate-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:stage,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        do {
            let archive = stage.appendingPathComponent("payload.zip");try bytes.write(to:archive)
            let expanded = stage.appendingPathComponent("Expanded",isDirectory:true)
            try fm.createDirectory(at:expanded,withIntermediateDirectories:false)
            try command("/usr/bin/tar",["-xkf",archive.path,"--safe-writes","--no-same-owner","--no-same-permissions","--no-acls","--no-fflags","-C",expanded.path])
            let keys: Set<URLResourceKey> = [.isSymbolicLinkKey,.isRegularFileKey,.isDirectoryKey,.linkCountKey]
            guard let iterator = fm.enumerator(at:expanded,includingPropertiesForKeys:Array(keys)) else { throw fail("Could not inspect the update archive.") }
            for case let item as URL in iterator {
                let v = try item.resourceValues(forKeys:keys)
                guard v.isSymbolicLink != true, v.isDirectory == true || (v.isRegularFile == true && (v.linkCount ?? 1) == 1) else { throw fail("The update contains a link or special file.") }
            }
            return stage
        } catch { try? fm.removeItem(at:stage); throw error }
    }
    static func plist(_ url: URL) throws -> [String:Any] {
        guard let info = try PropertyListSerialization.propertyList(from:Data(contentsOf:url),format:nil) as? [String:Any] else { throw fail("Invalid update property list.") }; return info
    }
    static func preserveQuarantine(from source: URL, to target: URL) throws {
        let attribute = "com.apple.quarantine"
        let size = getxattr(source.path,attribute,nil,0,0,0)
        if size < 0 && errno == ENOATTR { return }
        guard size >= 0 && size <= 65536 else { throw fail("Could not preserve application quarantine metadata.") }
        if size == 0 { return }
        var data = Data(count:size)
        guard data.withUnsafeMutableBytes({getxattr(source.path,attribute,$0.baseAddress,$0.count,0,0)}) == size,
              data.withUnsafeBytes({setxattr(target.path,attribute,$0.baseAddress,$0.count,0,XATTR_NOFOLLOW)}) == 0 else { throw fail("Could not preserve application quarantine metadata.") }
    }
    static func applyInstaller(_ data: Data, expected: UpdatePayload, manifest: UpdateManifest, to target: URL,
                               fault: (() throws -> Void)? = nil) throws {
        try verifyPayload(data,expected:expected)
        let descriptor = try acquireLock(target)
        defer { flock(descriptor,LOCK_UN);Darwin.close(descriptor) }
        guard manifest.build > build(target) else { throw fail("The application is already at this build or newer.") }
        let stage = try unpack(data,under:target.deletingLastPathComponent());defer { try? fm.removeItem(at:stage) }
        let candidate = stage.appendingPathComponent("Expanded/FnMacInstaller.app")
        let info = try plist(candidate.appendingPathComponent("Contents/Info.plist"))
        guard info["CFBundleIdentifier"] as? String == "local.fnmacinstaller.english", build(candidate) == manifest.build else { throw fail("The installer update has the wrong identity or build.") }
        _ = try keys(candidate)
        try command("/usr/bin/codesign",["--verify","--deep","--strict",candidate.path])
        try preserveQuarantine(from:target,to:candidate)
        let backup = stage.appendingPathComponent("Previous.app")
        try fm.moveItem(at:target,to:backup)
        do {
            try fault?()
            try fm.moveItem(at:candidate,to:target)
            try command("/usr/bin/codesign",["--verify","--deep","--strict",target.path])
        } catch {
            if fm.fileExists(atPath:target.path) { try? fm.removeItem(at:target) }
            try fm.moveItem(at:backup,to:target)
            throw error
        }
    }
    static func applyCompatibility(_ data: Data, expected: UpdatePayload, manifest: UpdateManifest, to target: URL,
                                   fault: (() throws -> Void)? = nil) throws {
        try verifyPayload(data,expected:expected)
        let descriptor = try acquireLock(target)
        defer { flock(descriptor,LOCK_UN);Darwin.close(descriptor) }
        guard manifest.build > build(target) else { throw fail("The application is already at this build or newer.") }
        let gameInfo = try plist(target.appendingPathComponent("Contents/Resources/Fortnite.app/Info.plist"))
        guard gameInfo["CFBundleIdentifier"] as? String == "com.epicgames.FortniteGame",
              let gameVersion=gameInfo["CFBundleShortVersionString"] as? String else { throw fail("This installation has no valid Fortnite game identity.") }
        let stage = try unpack(data,under:target.deletingLastPathComponent());defer { try? fm.removeItem(at:stage) }
        let folder = stage.appendingPathComponent("Expanded/FnMacCompatibility")
        let metadata = try plist(folder.appendingPathComponent("Metadata.plist"))
        guard metadata["Build"] as? Int == manifest.build else { throw fail("Compatibility update metadata does not match.") }
        guard try compatibleGameVersions(metadata).contains(gameVersion) else { throw fail("This signed compatibility payload has not been validated for Fortnite "+gameVersion+".") }
        let paths = ["Fortnite":"Contents/MacOS/Fortnite", "FnMacMemoryCompat.dylib":"Contents/Resources/FnMacMemoryCompat.dylib",
                     "FnMacFrameCompat.dylib":"Contents/Resources/FnMacFrameCompat.dylib", "FnMacAudioCompat.dylib":"Contents/Resources/FnMacAudioCompat.dylib",
                     "UpdatePublicKey.bin":"Contents/Resources/UpdatePublicKey.bin"]
        let allowedNames = Set(paths.keys).union(["Metadata.plist"])
        guard Set(try fm.contentsOfDirectory(atPath:folder.path)) == allowedNames,
              (try Data(contentsOf:folder.appendingPathComponent("UpdatePublicKey.bin"))).count == 32 else { throw fail("Unexpected compatibility payload contents.") }
        for file in paths.keys where file != "UpdatePublicKey.bin" {
            try command("/usr/bin/codesign",["--verify","--strict",folder.appendingPathComponent(file).path])
            try command("/usr/bin/lipo",["-verify_arch","arm64",folder.appendingPathComponent(file).path])
        }
        let candidate = stage.appendingPathComponent("Candidate.app")
        do { try command("/bin/cp",["-cR",target.path,candidate.path]) }
        catch { throw fail("Automatic patch updates need an APFS application folder. The installed game was left unchanged.") }
        for (file,path) in paths {
            let destination=candidate.appendingPathComponent(path)
            try Data(contentsOf:folder.appendingPathComponent(file)).write(to:destination,options:.atomic)
            if file != "UpdatePublicKey.bin" { try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:destination.path) }
        }
        let infoURL=candidate.appendingPathComponent("Contents/Info.plist");var info=try plist(infoURL)
        guard info["CFBundleIdentifier"] as? String == "local.fnmacinstaller.fortnite" else { throw fail("Wrong compatibility application identity.") }
        prepareGamePrivacy(&info)
        info["CFBundleVersion"]=String(manifest.build);info["CFBundleShortVersionString"]=manifest.version
        if let schema = metadata["CompatibilityProfilesSchema"] as? Int, (1...3).contains(schema) { info["FnMacCompatibilityProfilesSchema"] = schema }
        try PropertyListSerialization.data(fromPropertyList:info,format:.xml,options:0).write(to:infoURL,options:.atomic)
        try command("/usr/bin/codesign",["--force","--sign","-","--timestamp=none",candidate.path])
        try command("/usr/bin/codesign",["--verify","--deep","--strict",candidate.path])
        let backup=stage.appendingPathComponent("Previous.app")
        try fm.moveItem(at:target,to:backup)
        do {
            try fault?()
            try fm.moveItem(at:candidate,to:target)
            try command("/usr/bin/codesign",["--verify","--deep","--strict",target.path])
        } catch {
            if fm.fileExists(atPath:target.path) { try? fm.removeItem(at:target) }
            try fm.moveItem(at:backup,to:target)
            throw error
        }
    }
}

nonisolated private final class BoundedUpdateDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let limit: Int
    let completed = DispatchSemaphore(value:0)
    var bytes = Data()
    var error: Error?
    init(limit:Int) { self.limit=limit }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.flatMap { ReleaseUpdater.allowed($0) ? request : nil })
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let response=response as? HTTPURLResponse,response.statusCode==200,
              let url=response.url,ReleaseUpdater.allowed(url),response.expectedContentLength<=Int64(limit) else {
            error=ReleaseUpdater.fail("Invalid update response or download exceeds its size limit.")
            completionHandler(.cancel);return
        }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard data.count<=limit-bytes.count else { error=ReleaseUpdater.fail("Update download exceeded its size limit.");dataTask.cancel();return }
        bytes.append(data)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError failure: Error?) {
        if error==nil { error=failure };completed.signal()
    }
}
