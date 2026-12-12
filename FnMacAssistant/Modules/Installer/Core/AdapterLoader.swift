import Foundation

nonisolated struct AdapterLoaderError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

nonisolated enum AdapterLoader {
    static let paths = ["FnMacMemoryCompat.dylib", "FnMacFrameCompat.dylib", "FnMacAudioCompat.dylib"]
        .map { "@executable_path/../" + $0 }
    static func word(_ d: Data, _ at: Int) throws -> UInt32 {
        guard at >= 0, at <= d.count - 4 else { throw AdapterLoaderError("Truncated executable header.") }
        return (0..<4).reduce(UInt32(0)) { $0 | UInt32(d[at+$1]) << ($1*8) }
    }
    static func put(_ n: UInt32, _ d: inout Data, _ at: Int) {
        for i in 0..<4 { d[at+i] = UInt8(truncatingIfNeeded: n >> (i*8)) }
    }
    static func commands(_ d: Data) throws -> [Data] {
        guard try word(d,0) == 0xfeedfacf, try word(d,4) == 0x100000c,
              try word(d,8) & 0xffffff == 0 else { throw AdapterLoaderError("Expected a thin ARM64 executable.") }
        let count = Int(try word(d,16)), size = Int(try word(d,20))
        guard count > 0, count <= 8192, size <= 1024*1024, size <= d.count-32 else {
            throw AdapterLoaderError("Invalid executable command table.")
        }
        var at = 32, result = [Data]()
        for _ in 0..<count {
            let n = Int(try word(d,at+4))
            guard n >= 8, n % 8 == 0, at <= 32+size-n else { throw AdapterLoaderError("Invalid executable command.") }
            result.append(Data(d[at..<at+n])); at += n
        }
        guard at == 32+size else { throw AdapterLoaderError("Inconsistent executable commands.") }
        return result
    }
    static func dependencies(_ commands: [Data]) throws -> [String] {
        try commands.compactMap { c in
            guard [0xc,0x80000018,0x8000001f,0x80000023].contains(try word(c,0)) else { return nil }
            let at = Int(try word(c,8))
            guard at >= 24, at < c.count, let end = c[at...].firstIndex(of:0) else { throw AdapterLoaderError("Invalid dependency name.") }
            return String(decoding:c[at..<end],as:UTF8.self)
        }
    }
    static func isLinked(_ executable: URL) -> Bool {
        do {
            let f = try FileHandle(forReadingFrom:executable); defer { try? f.close() }
            let header = try f.read(upToCount:32) ?? Data()
            let size = Int(try word(header,20))
            guard size <= 1024*1024 else { return false }
            let table = try f.read(upToCount:size) ?? Data()
            let names = try dependencies(commands(header+table))
            return paths.allSatisfy { name in names.filter { $0 == name }.count == 1 }
        } catch { return false }
    }
    static func link(_ executable: URL, additionalPaths:[String] = []) throws {
        guard additionalPaths.count<=8,Set(additionalPaths).count==additionalPaths.count,
              additionalPaths.allSatisfy({ $0.hasPrefix("@executable_path/Frameworks/") && $0.lowercased().hasSuffix(".dylib") &&
                  !$0.contains("..") && !$0.contains(":") && !$0.contains("\\") &&
                  !$0.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) }) else {
            throw AdapterLoaderError("Invalid optional dylib dependencies.")
        }
        var data = try Data(contentsOf:executable)
        var table = try commands(data)
        let names = try dependencies(table)
        let required=paths+additionalPaths
        guard required.allSatisfy({name in names.filter{$0==name}.count<=1}) else {throw AdapterLoaderError("Duplicate dylib dependencies.")}
        guard paths.allSatisfy({names.contains($0)}) || !paths.contains(where:{names.contains($0)}) else {
            throw AdapterLoaderError("Incomplete adapter dependency set.")
        }
        let missing=required.filter{!names.contains($0)}
        if missing.isEmpty {return}
        var boundary = data.count
        for c in table {
            if try word(c,0) == 0x21 || word(c,0) == 0x2c {
                guard try word(c,16) == 0 else { throw AdapterLoaderError("Encrypted executable.") }
            }
            if try word(c,0) == 0x19 {
                let sections = Int(try word(c,64))
                guard sections <= 4096, c.count >= 72, sections <= (c.count-72)/80 else { throw AdapterLoaderError("Invalid executable sections.") }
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
        table.append(contentsOf:additions)
        let joined = table.reduce(into:Data()) { $0.append($1) }
        let oldEnd = 32+Int(try word(data,20)), newEnd = 32+joined.count
        guard boundary < data.count, newEnd <= boundary, newEnd <= data.count,
              data[oldEnd..<newEnd].allSatisfy({$0 == 0}) else {
            throw AdapterLoaderError("Not enough verified header padding for adapter dependencies.")
        }
        data.replaceSubrange(32..<newEnd,with:joined)
        put(UInt32(table.count),&data,16);put(UInt32(joined.count),&data,20)
        try data.write(to:executable,options:.atomic)
    }
}
