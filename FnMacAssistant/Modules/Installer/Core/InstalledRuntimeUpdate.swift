import AppKit
import Foundation

nonisolated struct InstalledRuntimeCheck {
    let app:URL
    let identity:InstallIdentity
    let stamp:String
    let version:String
    let build:Int
    let update:VerifiedUpdate?
}

nonisolated enum InstalledRuntimeUpdate {
    static func fail(_ text:String)->InstallTransactionError {InstallTransactionError(text)}
    static func stamp(_ app:URL)throws->String {
        var all=Data()
        for path in ["Contents/Info.plist","Contents/MacOS/Fortnite","Contents/_CodeSignature/CodeResources","Contents/Resources/UpdatePublicKey.bin"] {
            let file=app.appendingPathComponent(path)
            let v=try file.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey,.fileSizeKey])
            guard v.isSymbolicLink != true,v.isRegularFile==true,(v.fileSize ?? Int.max)<=16*1024*1024 else {throw fail("Invalid runtime metadata.")}
            all.append(Data(ReleaseUpdater.hash(try Data(contentsOf:file)).utf8));all.append(0)
        }
        return ReleaseUpdater.hash(all)
    }
    static func verify(_ app:URL)throws {
        try ReleaseUpdater.command("/usr/bin/codesign",["--verify","--deep","--strict",app.path])
    }
    static func check(_ app:URL,trustedKeys:[Data],lookup:(URL,Bool)throws->VerifiedUpdate? = {target,force in
        let cache=UserDefaults(suiteName:"local.fnmacinstaller.runtimeUpdateChecks") ?? .standard
        return try ReleaseUpdater.latest(for:target,force:force,cache:cache)
    })throws->InstalledRuntimeCheck {
        let app=app.standardizedFileURL
        guard let identity=try InstallTransaction.existing(at:app) else {throw fail("Choose a Fortnite.app installed by FnMacInstaller in Compatibility profile.")}
        for path in ["Contents","Contents/MacOS","Contents/Resources","Contents/_CodeSignature","Contents/Resources/Fortnite.app"] {
            let v=try app.appendingPathComponent(path).resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard v.isDirectory==true,v.isSymbolicLink != true else {throw fail("The runtime path contains a link or invalid folder.")}
        }
        let keys=try ReleaseUpdater.keys(app)
        guard !keys.isEmpty,keys.allSatisfy({trustedKeys.contains($0)}) else {throw fail("This installation uses a different update verification key.")}
        try verify(app)
        let initial=try stamp(app)
        let info=try ReleaseUpdater.plist(app.appendingPathComponent("Contents/Info.plist"))
        let build=ReleaseUpdater.build(app),version=info["CFBundleShortVersionString"] as? String ?? "Unknown"
        let update=try lookup(app,true)
        guard try stamp(app)==initial,try InstallTransaction.existing(at:app)==identity else {throw fail("Fortnite changed during the update check. Check again.")}
        return InstalledRuntimeCheck(app:app,identity:identity,stamp:initial,version:version,build:build,update:update)
    }
    static func apply(_ check:InstalledRuntimeCheck,
                      fetch:(VerifiedUpdate)throws->(Data,UpdatePayload) = {try ReleaseUpdater.payload($0,installer:false)},
                      ensureClosed:@escaping(URL)throws->Void = InstallTransaction.ensureClosed,
                      fault:(()throws->Void)? = nil)throws->URL {
        guard let update=check.update,update.manifest.build>check.build else {throw fail("No newer signed runtime is available.")}
        let target=check.app
        try ensureClosed(target)
        guard try stamp(target)==check.stamp,try InstallTransaction.existing(at:target)==check.identity else {throw fail("Fortnite changed after the update check. Check again.")}
        let (bytes,payload)=try fetch(update)
        guard payload.name==update.manifest.compatibility.name,payload.size==update.manifest.compatibility.size,payload.sha256==update.manifest.compatibility.sha256 else {throw fail("The selected payload is not the signed compatibility update.")}
        try ReleaseUpdater.verifyPayload(bytes,expected:payload)
        let stage=target.deletingLastPathComponent().appendingPathComponent(".FnMacRuntimeUpdate-"+UUID().uuidString+".noindex")
        try FileManager.default.createDirectory(at:stage,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? FileManager.default.removeItem(at:stage)}
        let candidate=stage.appendingPathComponent("Fortnite.app")
        try ReleaseUpdater.command("/bin/cp",["-cR",target.path,candidate.path])
        guard try stamp(candidate)==check.stamp else {throw fail("Fortnite changed while preparing the runtime update.")}
        try ReleaseUpdater.applyCompatibility(bytes,expected:payload,manifest:update.manifest,to:candidate)
        try verify(candidate)
        let backup=try InstallTransaction.commit(candidate,to:target,approved:check.identity,verify:verify,fault:fault,preserveBackup:true,beforeReplace:{
            try ensureClosed(target)
            try verify(target)
            guard try stamp(target)==check.stamp else {throw fail("Fortnite changed before replacement. Nothing was replaced.")}
        })
        guard let backup else {throw fail("The previous runtime backup was not retained.")}
        return backup
    }
}
