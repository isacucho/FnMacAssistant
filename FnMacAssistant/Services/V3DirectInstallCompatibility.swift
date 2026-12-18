import Foundation
import Darwin
import CryptoKit

// V3Compatibility helpers adapted from FnMacInstaller.

nonisolated struct V3AdapterLoaderError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

nonisolated struct V3CompatibilitySelection: Sendable {
    static let memory = "FnMacMemoryCompat.dylib"
    static let frame = "FnMacFrameCompat.dylib"
    static let audio = "FnMacAudioCompat.dylib"

    let frameEnabled: Bool
    let audioEnabled: Bool

    var optionalNames: [String] {
        (frameEnabled ? [Self.frame] : []) + (audioEnabled ? [Self.audio] : [])
    }

    var directNames: [String] { [Self.memory] + optionalNames }
}

// Normal executable dependencies keep the executable at dyld image index zero.
// No game instructions or third-party library implementation is changed here.
nonisolated enum V3AdapterLoader {
    static let names = V3CompatibilitySelection(frameEnabled: true, audioEnabled: true).directNames
    static let optionalPrefix = "@executable_path/Frameworks/FnMacOptional/"
    static let paths = names.map { "@executable_path/Frameworks/" + $0 }
    static func word(_ d: Data, _ at: Int) throws -> UInt32 {
        guard at >= 0, at <= d.count - 4 else { throw V3AdapterLoaderError("Truncated executable header.") }
        return (0..<4).reduce(UInt32(0)) { $0 | UInt32(d[at+$1]) << ($1*8) }
    }
    static func put(_ n: UInt32, _ d: inout Data, _ at: Int) {
        for i in 0..<4 { d[at+i] = UInt8(truncatingIfNeeded: n >> (i*8)) }
    }
    static func commands(_ d: Data) throws -> [Data] {
        guard try word(d,0) == 0xfeedfacf, try word(d,4) == 0x100000c,
              try word(d,8) & 0xffffff == 0 else { throw V3AdapterLoaderError("Expected a thin ARM64 executable.") }
        let count = Int(try word(d,16)), size = Int(try word(d,20))
        guard count > 0, count <= 8192, size <= 1024*1024, size <= d.count-32 else {
            throw V3AdapterLoaderError("Invalid executable command table.")
        }
        var at = 32, result = [Data]()
        for _ in 0..<count {
            let n = Int(try word(d,at+4))
            guard n >= 8, n % 8 == 0, at <= 32+size-n else { throw V3AdapterLoaderError("Invalid executable command.") }
            result.append(Data(d[at..<at+n])); at += n
        }
        guard at == 32+size else { throw V3AdapterLoaderError("Inconsistent executable commands.") }
        return result
    }
    static func dependencies(_ commands: [Data]) throws -> [String] {
        try commands.compactMap { c in
            guard [0xc,0x20,0x80000018,0x8000001f,0x80000023].contains(try word(c,0)) else { return nil }
            let at = Int(try word(c,8))
            guard at >= 24, at < c.count, let end = c[at...].firstIndex(of:0) else { throw V3AdapterLoaderError("Invalid dependency name.") }
            return String(decoding:c[at..<end],as:UTF8.self)
        }
    }
    static func removeOptionalLinks(from executable: URL, names: Set<String>) throws {
        var data = try Data(contentsOf: executable)
        var table = try commands(data)
        let dependencies = try dependencies(table)
        let managed = dependencies.filter { $0.hasPrefix(optionalPrefix) }
        // A pre-tweaked IPA can have the three adapters appended after the tweaks.
        // Only allow this exact tail so original dependency ordinals stay unchanged.
        let adapters = dependencies.filter { paths.contains($0) }
        let tweaksFirst = managed + adapters
        let safeOrder = dependencies.suffix(managed.count).elementsEqual(managed) ||
            (dependencies.suffix(tweaksFirst.count).elementsEqual(tweaksFirst) &&
             adapters == paths.filter { adapters.contains($0) })
        guard managed.count == names.count, Set(managed) == names,
              safeOrder else {
            var details = [String]()
            let missing = names.subtracting(managed).sorted()
            let unexpected = Set(managed).subtracting(names).sorted()
            let duplicates = Dictionary(grouping: managed, by: { $0 })
                .filter { $0.value.count > 1 }.keys.sorted()
            if !missing.isEmpty {
                details.append("Missing recorded dependencies: \(missing.joined(separator: ", ")).")
            }
            if !unexpected.isEmpty {
                details.append("Unexpected dependencies: \(unexpected.joined(separator: ", ")).")
            }
            if !duplicates.isEmpty {
                details.append("Duplicate dependencies: \(duplicates.joined(separator: ", ")).")
            }
            if !safeOrder {
                details.append("Managed dependencies are interleaved with other executable dependencies.")
            }
            throw V3AdapterLoaderError(
                (["The installed tweak dependencies could not be safely separated from the game’s original dependencies."] + details)
                    .joined(separator: "\n")
            )
        }
        guard !managed.isEmpty else { return }
        table = try table.filter { command in
            let linked = try self.dependencies([command])
            return linked.first.map { !names.contains($0) } ?? true
        }
        let bytes = table.reduce(into: Data()) { $0.append($1) }
        let oldSize = Int(try word(data,20))
        data.replaceSubrange(32..<32+oldSize, with: bytes + Data(count: oldSize - bytes.count))
        put(UInt32(table.count), &data, 16)
        put(UInt32(bytes.count), &data, 20)
        try data.write(to: executable, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    }

    static func link(_ executable: URL, additionalPaths: [String], adapters: V3CompatibilitySelection?) throws {
        guard additionalPaths.count<=8,Set(additionalPaths).count==additionalPaths.count,
              additionalPaths.allSatisfy({ $0.hasPrefix("@executable_path/Frameworks/") && $0.lowercased().hasSuffix(".dylib") &&
                  !$0.contains("..") && !$0.contains(":") && !$0.contains("\\") &&
                  !$0.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) }) else {
            throw V3AdapterLoaderError("Invalid optional dylib dependencies.")
        }
        var data = try Data(contentsOf:executable)
        var table = try commands(data)
        var names = try dependencies(table)
        let selected = adapters?.directNames.map { "@executable_path/Frameworks/" + $0 } ?? []
        let existing = names.filter { paths.contains($0) }
        if adapters != nil, !existing.isEmpty, existing != selected {
            // Only replace the known adapter tail after optional tweaks have been removed.
            guard existing.first == paths.first, existing == paths.filter({ existing.contains($0) }),
                  names.suffix(existing.count).elementsEqual(existing) else {
                throw V3AdapterLoaderError("The installed compatibility adapters cannot be safely replaced.")
            }
            table = try table.filter { command in
                try dependencies([command]).first.map { !existing.contains($0) } ?? true
            }
            names.removeLast(existing.count)
        }
        let required = selected + additionalPaths
        guard required.allSatisfy({name in names.filter{$0==name}.count<=1}) else {throw V3AdapterLoaderError("Duplicate dylib dependencies.")}
        let missing = required.filter { !names.contains($0) }
        if missing.isEmpty { return }
        var boundary = data.count
        for c in table {
            if try word(c,0) == 0x21 || word(c,0) == 0x2c {
                guard try word(c,16) == 0 else { throw V3AdapterLoaderError("Encrypted executable.") }
            }
            if try word(c,0) == 0x19 {
                let sections = Int(try word(c,64))
                guard sections <= 4096, c.count >= 72, sections <= (c.count-72)/80 else { throw V3AdapterLoaderError("Invalid executable sections.") }
                for i in 0..<sections {
                    let offset = Int(try word(c,72+i*80+48))
                    if offset > 0 { boundary = min(boundary,offset) }
                }
            }
        }
        let additions = missing.map { name -> Data in
            let bytes = Data(name.utf8)+Data([0]); let size = (24+bytes.count+7) & ~7
            var c = Data(count:size); put(0xc,&c,0);put(UInt32(size),&c,4);put(24,&c,8)
            c.replaceSubrange(24..<24+bytes.count,with:bytes);return c
        }
        // Append: existing bind opcodes use dependency ordinals. Prepending a
        // dependency would silently redirect the executable's existing imports.
        table.append(contentsOf:additions)
        let joined = table.reduce(into:Data()) { $0.append($1) }
        let oldEnd = 32+Int(try word(data,20)), newEnd = 32+joined.count
        guard boundary < data.count, newEnd <= boundary, newEnd <= data.count,
              data[min(oldEnd, newEnd)..<newEnd].allSatisfy({$0 == 0}) else {
            throw V3AdapterLoaderError("Not enough verified header padding for adapter dependencies.")
        }
        data.replaceSubrange(32..<max(oldEnd, newEnd), with: joined + Data(count: max(0, oldEnd - newEnd)))
        put(UInt32(table.count),&data,16);put(UInt32(joined.count),&data,20)
        try data.write(to:executable,options:.atomic)
    }
}


nonisolated struct ExecutableUndo: Codable {
    struct Range: Codable {
        let offset: Int
        let original: Data
    }

    static let maximumEncodedBytes = 20 * 1_048_576
    private static let maximumOriginalBytes = 2 * 1_073_741_824
    let originalSize: Int
    let patchedDigest: String
    // A nil range list refers to a complete backup for unusually large changes.
    let ranges: [Range]?

    static func make(original: Data, patched: Data) throws -> Self {
        let pageSize = 4096
        let budget = min(16 * 1_048_576, max(pageSize, original.count / 4))
        let ranges = try original.withUnsafeBytes { before in
            try patched.withUnsafeBytes { after -> [Range]? in
                var result: [Range] = []
                var used = 0
                for offset in stride(from: 0, to: before.count, by: pageSize) {
                    try Task.checkCancellation()
                    let end = min(offset + pageSize, before.count)
                    let sharedEnd = min(end, after.count)
                    if sharedEnd == end, let a = before.baseAddress, let b = after.baseAddress,
                       memcmp(a + offset, b + offset, end - offset) == 0 { continue }
                    var first = offset
                    while first < sharedEnd && before[first] == after[first] { first += 1 }
                    var last = end
                    while last > first && last <= after.count && before[last - 1] == after[last - 1] {
                        last -= 1
                    }
                    guard last > first else { continue }
                    used += last - first + 32
                    guard used <= budget else { return nil }
                    result.append(Range(offset: first, original: Data(before[first..<last])))
                }
                return result
            }
        }
        return Self(originalSize: original.count, patchedDigest: V3DirectInstallFiles.hash(patched), ranges: ranges)
    }

    func restore(_ ranges: [Range], in file: URL) throws {
        guard (1...Self.maximumOriginalBytes).contains(originalSize) else { throw invalidUndo() }
        var end = 0
        for range in ranges {
            guard range.offset >= end, range.offset <= originalSize, !range.original.isEmpty,
                  range.original.count <= originalSize - range.offset else { throw invalidUndo() }
            end = range.offset + range.original.count
        }

        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        for range in ranges {
            try Task.checkCancellation()
            try handle.seek(toOffset: UInt64(range.offset))
            try handle.write(contentsOf: range.original)
        }
        try handle.truncate(atOffset: UInt64(originalSize))
    }

    private func invalidUndo() -> V3AdapterLoaderError {
        V3AdapterLoaderError("The binary undo file has invalid offsets or length.")
    }
}

nonisolated struct V3BuildValidationReceipt {
    let version: String
    let sha256: String
    var report: String {
        "Fortnite \(version) executable SHA-256 \(sha256). Structural checks passed. Gameplay compatibility is unverified."
    }
}

nonisolated struct V3IPAValidationError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

nonisolated enum V3IPAValidation {
    static func validVersion(_ version: String) -> Bool {
        version.count <= 32 && version.range(of: "\\A[0-9]+(?:\\.[0-9]+){1,3}\\z", options: .regularExpression) != nil
    }
    static func check(_ binary: Data, memoryOffset: Int, constantLength: Int) throws {
        func reject(_ message: String) -> V3IPAValidationError { .init(message: message + " No patch was applied.") }
        func u32(_ at: Int) throws -> UInt32 {
            guard at >= 0, at <= binary.count - 4 else { throw reject("Truncated executable.") }
            return (0..<4).reduce(0) { $0 | UInt32(binary[at+$1]) << ($1*8) }
        }
        func u64(_ at: Int) throws -> UInt64 { UInt64(try u32(at)) | UInt64(try u32(at+4)) << 32 }
        func name(_ at: Int) throws -> String {
            guard at >= 0, at <= binary.count - 16 else { throw reject("Truncated section name.") }
            return String(decoding: binary[at..<at+16].prefix { $0 != 0 }, as: UTF8.self)
        }
        guard binary.count >= 32, try u32(0) == 0xfeedfacf, try u32(4) == 0x100000c,
              try u32(8) & 0xffffff == 0, try u32(12) == 2 else {
            throw reject("Experimental installation requires an unprepared generic ARM64 iOS executable.")
        }
        let count = Int(try u32(16)), bytes = Int(try u32(20))
        guard count > 0, count <= 8192, bytes <= binary.count-32, bytes < 1024*1024,
              memoryOffset >= 0, memoryOffset % 2 == 0, constantLength > 0,
              memoryOffset <= binary.count, constantLength <= binary.count-memoryOffset else {
            throw reject("Invalid executable layout.")
        }
        let end = 32 + bytes
        var at = 32, iosCommands = 0, matchingReadOnlySections = 0
        for _ in 0..<count {
            guard at <= end-8 else { throw reject("Truncated load-command table.") }
            let command = try u32(at), size = Int(try u32(at+4))
            guard size >= 8, size % 8 == 0, size <= end-at else { throw reject("Invalid load command.") }
            if command == 0x21 || command == 0x2c {
                guard size >= 20, try u32(at+16) == 0 else { throw reject("Encrypted executables are not supported.") }
            }
            if command == 0x32 {
                guard size >= 24, try u32(at+8) == 2 else { throw reject("Expected original iOS platform metadata, not an already prepared app.") }
                let tools = Int(try u32(at+20))
                guard tools <= (size-24)/8 else { throw reject("Invalid platform tool table.") }
                iosCommands += 1
            }
            if command == 0x25 {
                guard size == 16 else { throw reject("Invalid legacy iOS platform metadata.") }
                iosCommands += 1
            }
            if command == 0x24 { throw reject("Already prepared macOS executables are not supported.") }
            if command == 0x19 {
                guard size >= 72 else { throw reject("Incomplete segment table.") }
                let sections = Int(try u32(at+64))
                guard sections <= (size-72)/80 else { throw reject("Invalid section table.") }
                let segment = try name(at+8), writable = try u32(at+60) & 2 != 0
                for index in 0..<sections {
                    let section = at+72+index*80, start = Int(try u32(section+48)), length = try u64(section+40)
                    if try name(section) == "__ustring", try name(section+16) == "__TEXT", segment == "__TEXT", !writable {
                        guard start <= binary.count, length <= UInt64(binary.count-start) else { throw reject("Invalid UTF-16 section range.") }
                        if start <= memoryOffset, UInt64(memoryOffset-start+constantLength) <= length { matchingReadOnlySections += 1 }
                    }
                }
            }
            at += size
        }
        guard at == end, iosCommands == 1, matchingReadOnlySections == 1 else {
            throw reject("Expected one iOS platform command and one read-only UTF-16 section containing the unique memory constant.")
        }
    }
}


nonisolated struct V3OptionalDylib {
    let name:String
    let source:String
    let data:Data
    var sha256:String {V3DirectInstallFiles.hash(data)}
}

nonisolated enum V3OptionalDylibs {
    static let maximumCount=8
    static let maximumFileSize=64*1024*1024
    static let maximumTotalSize=128*1024*1024
    static func fail(_ message:String)->V3UpdateFailure {V3UpdateFailure(message:message)}
    static func validName(_ name:String)->Bool {
        !name.hasPrefix(".") && !name.contains("..") && name.utf8.count<=180 && name.lowercased().hasSuffix(".dylib") &&
        !name.contains("/") && !name.contains("\\") && !name.contains(":") &&
        !name.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains)
    }
    static func arm64(_ bytes:Data)throws->Data {
        guard bytes.count>=32,bytes.count<=maximumFileSize else {throw fail("Choose a non-empty dylib smaller than 64 MB.")}
        if try V3AdapterLoader.word(bytes,0)==0xbebafeca {
            func big(_ offset:Int)throws->UInt32 {try V3AdapterLoader.word(bytes,offset).byteSwapped}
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
        guard try V3AdapterLoader.word(thin,12)==6 else {throw fail("The selected file is not a Mach-O dynamic library.")}
        let commands=try V3AdapterLoader.commands(thin)
        var platform=false
        for c in commands {
            let kind=try V3AdapterLoader.word(c,0)
            if kind==0x32 {
                guard c.count>=24,[1,2,6].contains(try V3AdapterLoader.word(c,8)) else {throw fail("The dylib uses an unsupported platform.")}
                platform=true
            }
            if kind==0x24 || kind==0x25 {guard c.count>=16 else {throw fail("Invalid dylib platform metadata.")};platform=true}
            if kind==0x21 || kind==0x2c {
                guard c.count>=20,try V3AdapterLoader.word(c,16)==0 else {throw fail("Encrypted dylibs are not supported.")}
            }
        }
        guard platform else {throw fail("The dylib is missing platform metadata.")}
        _ = try V3AdapterLoader.dependencies(commands)
    }
    static func read(_ url:URL)throws->V3OptionalDylib {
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
        return V3OptionalDylib(name:url.lastPathComponent,source:"Local file",data:bytes)
    }
    static func validateSelection(_ entries:[V3OptionalDylib])throws {
        guard entries.count<=maximumCount else {throw fail("Select up to 8 optional dylibs.")}
        guard Set(entries.map{$0.name.precomposedStringWithCanonicalMapping.lowercased()}).count==entries.count else {throw fail("A dylib with that filename is already selected.")}
        var total=0
        for entry in entries {
            guard validName(entry.name),entry.data.count<=maximumTotalSize-total else {throw fail("The selected dylibs exceed 128 MB in total.")}
            try validate(entry.data);total+=entry.data.count
        }
    }
    static let relativeFolder = "Frameworks/FnMacOptional"

    static func install(_ entries:[V3OptionalDylib],into app:URL)throws->(paths:[String],report:[String]) {
        try validateSelection(entries)
        guard !entries.isEmpty else {return([], ["Optional dylibs: none selected; no user-added libraries are installed."])}
        let fm=FileManager.default
        let frameworks=app.appendingPathComponent("Frameworks",isDirectory:true)
        let folder=frameworks.appendingPathComponent("FnMacOptional",isDirectory:true)
        guard !fm.fileExists(atPath:folder.path) else {throw fail("The IPA already contains a FnMacOptional folder. Choose an original IPA.")}
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        var paths=[String](),report=[String]()
        for entry in entries {
            let relative=relativeFolder+"/"+entry.name
            let target=app.appendingPathComponent(relative)
            try entry.data.write(to:target,options:.atomic)
            try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:target.path)
            paths.append("@executable_path/"+relative)
            report.append("Optional dylib: \(entry.name); source: \(entry.source); input SHA-256: \(entry.sha256); installed as \(relative).")
        }
        return(paths,report)
    }
}

nonisolated struct V3UpdateFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}


nonisolated enum V3DirectInstallFiles {
    static func fail(_ message: String) -> V3UpdateFailure { V3UpdateFailure(message: message) }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format:"%02x",$0) }.joined() }
    static func acquireLock(_ target: URL) throws -> Int32 {
        let name = ".FnMacUpdate-"+String(hash(Data(target.standardizedFileURL.path.utf8)).prefix(12))+".lock"
        let path = target.deletingLastPathComponent().appendingPathComponent(name).path
        let descriptor = Darwin.open(path,O_RDWR|O_CREAT|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard descriptor >= 0 else { throw fail("The application folder is not writable.") }
        guard flock(descriptor,LOCK_EX|LOCK_NB) == 0 else { Darwin.close(descriptor);throw fail("Another update is already running.") }
        return descriptor
    }
}
