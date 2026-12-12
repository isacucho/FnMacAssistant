import Foundation

nonisolated struct BuildValidationReceipt {
    let version: String
    let sha256: String
    let tested: Bool
    var report: String {
        tested ? "TESTED: matched Fortnite \(version) executable SHA-256 \(sha256)." :
            "EXPERIMENTAL: Fortnite \(version), SHA-256 \(sha256), was not on the tested-build list. Structural checks passed; runtime/gameplay compatibility is not validated."
    }
}

nonisolated struct ExperimentalIPAError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

nonisolated enum ExperimentalIPA {
    static func validVersion(_ version: String) -> Bool {
        version.count <= 32 && version.range(of: "\\A[0-9]+(?:\\.[0-9]+){1,3}\\z", options: .regularExpression) != nil
    }
    static func check(_ binary: Data, memoryOffset: Int, constantLength: Int) throws {
        func reject(_ message: String) -> ExperimentalIPAError { .init(message: message + " No patch was applied.") }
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
