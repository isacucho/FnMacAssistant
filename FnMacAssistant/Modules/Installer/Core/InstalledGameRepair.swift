import AppKit
import Foundation

nonisolated struct InstalledGameRepairResult {
    let app:URL
    let backup:URL
    let version:String
    let sourceSHA256:String
}

nonisolated enum InstalledGameRepair {
    static let fm=FileManager.default
    static func fail(_ text:String)->InstallTransactionError {InstallTransactionError(text)}
    static func regular(_ url:URL,directory:Bool = false)throws {
        let v=try url.resourceValues(forKeys:[.isRegularFileKey,.isDirectoryKey,.isSymbolicLinkKey,.linkCountKey])
        guard v.isSymbolicLink != true,directory ? v.isDirectory==true : v.isRegularFile==true && (v.linkCount ?? 1)==1 else {
            throw fail("The selected installation contains a link or an invalid file: "+url.lastPathComponent)
        }
    }
    static func executable(_ app:URL)throws->URL {
        let info=try ReleaseUpdater.plist(app.appendingPathComponent("Info.plist"))
        guard let name=info["CFBundleExecutable"] as? String,!name.isEmpty,!name.contains("/"),!name.contains("\\"),
              name != ".",name != ".." else {throw fail("The embedded game has an invalid executable.")}
        return app.appendingPathComponent(name)
    }
    static func verify(_ app:URL)throws {
        try ReleaseUpdater.command("/usr/bin/codesign",["--verify","--deep","--strict",app.path])
    }
    static func bounded(_ file:URL,limit:Int)throws->Data {
        try regular(file)
        let h=try FileHandle(forReadingFrom:file);defer{try? h.close()}
        let d=try h.read(upToCount:limit+1) ?? Data()
        guard !d.isEmpty,d.count<=limit else {throw fail("Invalid installation metadata.")}
        return d
    }
    static func stamp(_ app:URL)throws->String {
        var data=Data()
        for path in ["Contents/Info.plist","Contents/_CodeSignature/CodeResources","Contents/MacOS/Fortnite"] {
            let bytes=try bounded(app.appendingPathComponent(path),limit:16*1024*1024)
            data.append(Data(ReleaseUpdater.hash(bytes).utf8));data.append(0)
        }
        return ReleaseUpdater.hash(data)
    }
    static func validate(_ app:URL,trustedKey:Data,supportedVersions:Set<String>,allowUntested:Bool)throws->URL {
        guard try InstallTransaction.existing(at:app) != nil else {throw fail("Choose a Fortnite.app installed by FnMacInstaller.")}
        try InstallTransaction.ensureClosed(app)
        for path in ["Contents","Contents/MacOS","Contents/Resources","Contents/_CodeSignature","Contents/Resources/Fortnite.app","Contents/Resources/Fortnite.app/Frameworks","Contents/Resources/Fortnite.app/_CodeSignature"] {
            try regular(app.appendingPathComponent(path),directory:true)
        }
        try regular(app.appendingPathComponent("Contents/Info.plist"))
        try regular(app.appendingPathComponent("Contents/MacOS/Fortnite"))
        try regular(app.appendingPathComponent("Contents/Resources/UpdatePublicKey.bin"))
        guard try ReleaseUpdater.key(app)==trustedKey else {throw fail("This installation uses a different update key.")}
        let game=app.appendingPathComponent("Contents/Resources/Fortnite.app",isDirectory:true)
        try regular(game.appendingPathComponent("Info.plist"))
        try regular(game.appendingPathComponent("_CodeSignature/CodeResources"))
        let info=try ReleaseUpdater.plist(game.appendingPathComponent("Info.plist"))
        guard info["CFBundleIdentifier"] as? String=="com.epicgames.FortniteGame",
              let version=info["CFBundleShortVersionString"] as? String,ExperimentalIPA.validVersion(version),
              allowUntested || supportedVersions.contains(version) else {throw fail("This game version has not been validated. Update the installer or enable Allow untested Fortnite IPAs in Settings.")}
        let main=try executable(game)
        try regular(main)
        guard AdapterLoader.isLinked(main) else {throw fail("This installation needs a one-time IPA reinstall to enable linked compatibility components.")}
        try regular(game.appendingPathComponent("Frameworks/"+Compatibility.bypassLinkedName))
        try verify(app)
        return game
    }
    static func repair(_ target:URL,trustedKey:Data,supportedVersions:Set<String>,allowUntested:Bool = false,
                       fetch:()throws->Compatibility.DownloadedBypass = {try Compatibility.downloadBypass()},
                       progress:(String)->Void = {_ in},fault:(()throws->Void)? = nil)throws->InstalledGameRepairResult {
        let target=target.standardizedFileURL
        progress("Checking the installed application…")
        _ = try validate(target,trustedKey:trustedKey,supportedVersions:supportedVersions,allowUntested:allowUntested)
        guard let identity=try InstallTransaction.existing(at:target) else {throw fail("The installation disappeared.")}
        let originalStamp=try stamp(target)
        progress("Downloading and verifying the base compatibility library…")
        let payload=try fetch()
        try OptionalDylibs.validate(payload.data)
        let stage=target.deletingLastPathComponent().appendingPathComponent(".FnMacRepair-"+UUID().uuidString+".noindex")
        try fm.createDirectory(at:stage,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? fm.removeItem(at:stage)}
        let candidate=stage.appendingPathComponent("Fortnite.app")
        progress("Preparing an APFS clone; game data stays in place…")
        try ReleaseUpdater.command("/bin/cp",["-cR",target.path,candidate.path])
        guard try stamp(candidate)==originalStamp else {throw fail("The installation changed while it was being copied. Try again.")}
        let game=candidate.appendingPathComponent("Contents/Resources/Fortnite.app")
        try Compatibility.installBypass(payload,into:game)
        let library=game.appendingPathComponent("Frameworks/"+Compatibility.bypassLinkedName)
        _ = try Compatibility.retarget(library)
        progress("Signing and verifying the repaired copy…")
        try ReleaseUpdater.command("/usr/bin/codesign",["--force","--sign","-","--timestamp=none",library.path])
        for app in [game,candidate] {
            try ReleaseUpdater.command("/usr/bin/codesign",["--force","--sign","-","--timestamp=none","--preserve-metadata=identifier,entitlements,flags,runtime",app.path])
        }
        try verify(candidate)
        progress("Replacing the application and keeping a backup…")
        let backup=try InstallTransaction.commit(candidate,to:target,approved:identity,verify:verify,fault:fault,preserveBackup:true,beforeReplace:{
            try verify(target)
            guard try stamp(target)==originalStamp else {throw fail("Fortnite changed during repair. Nothing was replaced; try again.")}
        })
        guard let backup else {throw fail("The previous application backup was not retained.")}
        return InstalledGameRepairResult(app:target,backup:backup,version:payload.version,sourceSHA256:payload.sha256)
    }
}
