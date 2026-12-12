import Foundation
import Darwin

nonisolated struct OptionalDylib:Identifiable {
    let id=UUID()
    let name:String
    let source:String
    let data:Data
    var sha256:String {ReleaseUpdater.hash(data)}
    var sizeText:String {ByteCountFormatter.string(fromByteCount:Int64(data.count),countStyle:.file)}
}

nonisolated enum OptionalDylibs {
    static let maximumCount=8
    static let maximumFileSize=64*1024*1024
    static let maximumTotalSize=128*1024*1024
    static func fail(_ message:String)->UpdateFailure {UpdateFailure(message:message)}
    static func validName(_ name:String)->Bool {
        !name.hasPrefix(".") && !name.contains("..") && name.utf8.count<=180 && name.lowercased().hasSuffix(".dylib") &&
        !name.contains("/") && !name.contains("\\") && !name.contains(":") &&
        !name.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains)
    }
    static func arm64(_ bytes:Data)throws->Data {
        guard bytes.count>=32,bytes.count<=maximumFileSize else {throw fail("Choose a non-empty dylib smaller than 64 MB.")}
        if try AdapterLoader.word(bytes,0)==0xbebafeca {
            func big(_ offset:Int)throws->UInt32 {try AdapterLoader.word(bytes,offset).byteSwapped}
            let count=Int(try big(4))
            guard count>0,count<=32,bytes.count>=8+count*20 else {throw fail("Invalid universal dylib header.")}
            var selected:Data?
            for i in 0..<count {
                let at=8+i*20,cpu=try big(at),sub=try big(at+4)
                let offset=Int(try big(at+8)),size=Int(try big(at+12))
                guard offset>=8+count*20,size>=32,offset<=bytes.count,size<=bytes.count-offset else {throw fail("Invalid universal dylib slice.")}
                if cpu==0x100000c && sub & 0xffffff==0 {
                    guard selected==nil else {throw fail("Ambiguous ARM64 dylib slices.")}
                    selected=Data(bytes[offset..<offset+size])
                }
            }
            guard let selected else {throw fail("The dylib must include a generic ARM64 slice.")}
            return selected
        }
        return bytes
    }
    static func validate(_ bytes:Data)throws {
        let thin=try arm64(bytes)
        guard try AdapterLoader.word(thin,12)==6 else {throw fail("The selected file is not a Mach-O dynamic library.")}
        let commands=try AdapterLoader.commands(thin)
        var platform=false
        for c in commands {
            let kind=try AdapterLoader.word(c,0)
            if kind==0x32 {
                guard c.count>=24,[1,2,6].contains(try AdapterLoader.word(c,8)) else {throw fail("The dylib uses an unsupported platform.")}
                platform=true
            }
            if kind==0x24 || kind==0x25 {guard c.count>=16 else {throw fail("Invalid dylib platform metadata.")};platform=true}
            if kind==0x21 || kind==0x2c {
                guard c.count>=20,try AdapterLoader.word(c,16)==0 else {throw fail("Encrypted dylibs are not supported.")}
            }
        }
        guard platform else {throw fail("The dylib is missing platform metadata.")}
        _ = try AdapterLoader.dependencies(commands)
    }
    static func read(_ url:URL)throws->OptionalDylib {
        guard url.isFileURL,validName(url.lastPathComponent) else {throw fail("Choose a local .dylib file with a regular filename.")}
        let fd=Darwin.open(url.path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
        guard fd>=0 else {throw fail("Could not open \(url.lastPathComponent). Links are not accepted.")}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer {try? handle.close()}
        var info=stat()
        guard fstat(fd,&info)==0,info.st_mode & S_IFMT==S_IFREG,info.st_nlink==1,
              info.st_size>0,info.st_size<=maximumFileSize else {throw fail("Choose a regular dylib file smaller than 64 MB, not a link or folder.")}
        let bytes=try handle.read(upToCount:maximumFileSize+1) ?? Data()
        guard bytes.count==info.st_size else {throw fail("The dylib changed while it was being selected. Add it again.")}
        try validate(bytes)
        return OptionalDylib(name:url.lastPathComponent,source:"Local file",data:bytes)
    }
    static func validateSelection(_ entries:[OptionalDylib])throws {
        guard entries.count<=maximumCount else {throw fail("Select up to 8 optional dylibs.")}
        guard Set(entries.map{$0.name.precomposedStringWithCanonicalMapping.lowercased()}).count==entries.count else {throw fail("A dylib with that filename is already selected.")}
        var total=0
        for entry in entries {
            guard validName(entry.name),entry.data.count<=maximumTotalSize-total else {throw fail("The selected dylibs exceed 128 MB in total.")}
            try validate(entry.data);total+=entry.data.count
        }
    }
    static func install(_ entries:[OptionalDylib],into app:URL)throws->(paths:[String],report:[String]) {
        try validateSelection(entries)
        guard !entries.isEmpty else {return([], ["Optional dylibs: none selected; no user-added libraries are installed."])}
        let fm=FileManager.default
        let frameworks=app.appendingPathComponent("Frameworks",isDirectory:true)
        let folder=frameworks.appendingPathComponent("FnMacOptional",isDirectory:true)
        guard !fm.fileExists(atPath:folder.path) else {throw fail("The IPA already contains a FnMacOptional folder. Choose an original IPA.")}
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        var paths=[String](),report=[String]()
        for entry in entries {
            let relative="Frameworks/FnMacOptional/"+entry.name
            let target=app.appendingPathComponent(relative)
            try entry.data.write(to:target,options:.atomic)
            try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:target.path)
            paths.append("@executable_path/"+relative)
            report.append("Optional dylib: \(entry.name); source: \(entry.source); input SHA-256: \(entry.sha256); installed as \(relative).")
        }
        return(paths,report)
    }
}
