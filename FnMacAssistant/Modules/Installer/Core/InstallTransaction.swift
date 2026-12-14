import AppKit
import Foundation
import Darwin

nonisolated struct InstallTransactionError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
nonisolated struct InstallIdentity: Equatable {
    let device: Int32
    let inode: UInt64
    var external = false
}

nonisolated enum InstallTransaction {
    static let fm = FileManager.default
    static func entry(_ path: URL) throws -> InstallIdentity? {
        var s = stat()
        guard lstat(path.path,&s) == 0 else {
            if errno == ENOENT { return nil }
            throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno))
        }
        guard s.st_mode & S_IFMT == S_IFDIR else { throw InstallTransactionError("The destination is a link or is not an application folder.") }
        return InstallIdentity(device:s.st_dev,inode:s.st_ino)
    }
    static func existing(at target: URL, allowExternal:Bool = false) throws -> InstallIdentity? {
        guard let id = try entry(target) else { return nil }
        let url = target.appendingPathComponent("Contents/Info.plist")
        let flat = target.appendingPathComponent("Info.plist")
        let message = "Fortnite.app already exists here but is not a FnMacInstaller installation. Replace it or choose another output folder."
        for path in [url,flat] {
            guard (try? path.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])).map({$0.isRegularFile == true && $0.isSymbolicLink != true}) == true,
                  let data=try? Data(contentsOf:path),
                  let info=try? PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any] else {continue}
            if path == url,info["CFBundleIdentifier"] as? String == "local.fnmacinstaller.fortnite" {return id}
            if allowExternal,info["CFBundleIdentifier"] as? String == "com.epicgames.FortniteGame",
               let executable=info["CFBundleExecutable"] as? String,!executable.isEmpty,!executable.contains("/"),executable != ".",executable != ".." {
                if path == url {
                    guard (try? entry(target.appendingPathComponent("Contents"))) != nil,
                          (try? entry(target.appendingPathComponent("Contents/MacOS"))) != nil else {continue}
                }
                let binary=path == flat ? target.appendingPathComponent(executable) : target.appendingPathComponent("Contents/MacOS/"+executable)
                if let values=try? binary.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),values.isRegularFile == true,values.isSymbolicLink != true {
                    var approved=id;approved.external=true;return approved
                }
            }
        }
        throw InstallTransactionError(message)
    }
    static func ensureClosed(_ target: URL) throws {
        let root = target.standardizedFileURL.path
        let running = NSWorkspace.shared.runningApplications.contains { app in
            guard !app.isTerminated, let path = app.bundleURL?.standardizedFileURL.path else { return false }
            return path == root || path.hasPrefix(root+"/")
        }
        if running { throw InstallTransactionError("Quit Fortnite before replacing this installation, then try again.") }
    }
    @discardableResult
    static func commit(_ staged: URL, to target: URL, approved: InstallIdentity?,
                       verify: (URL) throws -> Void, fault: (() throws -> Void)? = nil,
                       preserveBackup:Bool = false, beforeReplace:(()throws->Void)? = nil) throws -> URL? {
        let lock = try ReleaseUpdater.acquireLock(target)
        defer { flock(lock,LOCK_UN); Darwin.close(lock) }
        let current = try existing(at:target,allowExternal:approved?.external == true)
        guard current == approved else { throw InstallTransactionError("The destination changed or replacement was not confirmed. Start installation again.") }
        try ensureClosed(target)
        try beforeReplace?()
        guard let candidateID = try existing(at:staged) else { throw InstallTransactionError("The prepared application is missing.") }
        let backupFolder = target.deletingLastPathComponent().appendingPathComponent(".FnMacPrevious-"+UUID().uuidString+".noindex")
        let backup = backupFolder.appendingPathComponent("Previous.app")
        if current != nil { try fm.createDirectory(at:backupFolder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]) }
        var movedPrevious = false, installed = false
        do {
            if current != nil { try fm.moveItem(at:target,to:backup);movedPrevious = true }
            try fault?()
            try fm.moveItem(at:staged,to:target);installed = true
            try verify(target)
        } catch {
            do {
                if installed {
                    guard try entry(target) == candidateID else { throw InstallTransactionError("The destination changed during installation.") }
                    try fm.removeItem(at:target)
                }
                if movedPrevious { try fm.moveItem(at:backup,to:target) }
                try? fm.removeItem(at:backupFolder)
            } catch {
                throw InstallTransactionError("Replacement failed. The previous application is retained at \(backup.path). \(error.localizedDescription)")
            }
            throw error
        }
        if preserveBackup,movedPrevious {return backup}
        try? fm.removeItem(at:backupFolder)
        return nil
    }
}
