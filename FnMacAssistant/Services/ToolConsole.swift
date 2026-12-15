import Foundation
import Combine

@MainActor
final class ToolConsole: ObservableObject {
    static let shared = ToolConsole()
    struct Entry: Identifiable {
        let id = UUID()
        let date = Date()
        let tool: String
        let message: String
        let failed: Bool
        var text: String {
            let time = date.formatted(date: .omitted, time: .standard)
            return "\(time)  [\(tool)]  \(message)"
        }
    }

    @Published private(set) var entries: [Entry] = []
    func clear() { entries.removeAll() }

    // Only publish app-defined descriptions. Arguments and raw output can include credentials.
    nonisolated static func log(_ tool: String, _ message: String, failed: Bool = false) {
        DispatchQueue.main.async {
            shared.entries.append(Entry(tool: tool, message: message, failed: failed))
            if shared.entries.count > 500 { shared.entries.removeFirst(shared.entries.count - 500) }
        }
    }

    nonisolated static func output(_ tool: String, _ line: String) {
        let cleaned = line.replacingOccurrences(of: #"\x1B\[[0-?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
        if !cleaned.isEmpty { log(tool, String(cleaned.prefix(4096))) }
    }

    nonisolated static func command(_ tool: String, executable: URL?, arguments: [String]) {
        var hideNext = false
        let displayed = arguments.map { argument -> String in
            if hideNext {
                hideNext = false
                return "<redacted>"
            }
            let sensitive = ["--username", "-u", "--password", "-p", "--token", "--code"]
            hideNext = sensitive.contains(argument)
            if sensitive.contains(where: { argument.hasPrefix($0 + "=") }) { return "<redacted>" }
            return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        log(tool, "$ " + ([executable?.path ?? tool] + displayed).joined(separator: " "))
    }
}

extension Process {
    // Only capture streams that the caller does not already read.
    @discardableResult
    nonisolated func runLogged(_ tool: String, _ operation: String, captureStages: Bool = false,
                               onOutput: (@Sendable (String) -> Void)? = nil) throws -> DispatchGroup {
        let pipe = captureStages ? Pipe() : nil
        if let pipe {
            standardOutput = pipe
            standardError = pipe
        }
        let drained = DispatchGroup()
        if captureStages { drained.enter() }
        let previous = terminationHandler
        terminationHandler = { process in
            let status = process.terminationStatus
            let result = process.terminationReason == .uncaughtSignal
                ? "Stopped by signal \(status)" : "Exit \(status)"
            drained.notify(queue: .global(qos: .utility)) {
                ToolConsole.log(tool, "\(operation) · \(result)", failed: status != 0)
            }
            previous?(process)
        }
        ToolConsole.command(tool, executable: executableURL, arguments: arguments ?? [])
        do {
            try run()
        } catch {
            if captureStages { drained.leave() }
            ToolConsole.log(tool, "Could not start · \(operation)", failed: true)
            throw error
        }
        guard let reader = pipe?.fileHandleForReading else { return drained }
        DispatchQueue.global(qos: .utility).async {
            defer { drained.leave() }
            var pending = Data()
            func flush() {
                let line = String(decoding: pending, as: UTF8.self)
                ToolConsole.output(tool, line)
                onOutput?(line)
                pending.removeAll(keepingCapacity: true)
            }
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { flush(); break }
                for byte in chunk {
                    if byte == 10 || byte == 13 { flush() }
                    else if pending.count < 4096 { pending.append(byte) }
                }
            }
        }
        return drained
    }
}
