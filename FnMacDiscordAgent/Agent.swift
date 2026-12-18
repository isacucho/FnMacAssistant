import AppKit
import Darwin
import OSLog

private let logger = Logger(subsystem: "local.FnMacDiscordRPC", category: "Presence")

private func report(_ message: String) {
    logger.notice("\(message, privacy: .public)")
}

private final class Session {
    let pid: pid_t
    let started: Date
    let log: FortnitePresenceLog
    let queue = DispatchQueue(label: "FnMacDiscordRPC.session", qos: .utility)
    var client: DiscordRPC?
    var previous: FortnitePresence.Context?
    var retry = Date.distantPast
    var sent = Date.distantPast
    let activity = ProcessInfo.processInfo.beginActivity(
        options: .userInitiatedAllowingIdleSystemSleep,
        reason: "Keep Discord presence current during Fortnite gameplay"
    )
    var observed: FortnitePresence.Phase?
    var lastPoll = Date()
    var ended = false

    init(app: NSRunningApplication, file: URL) {
        pid = app.processIdentifier
        started = app.launchDate ?? Date().addingTimeInterval(-15)
        let names = FortniteModeNames(cacheDirectory: nil)
        log = FortnitePresenceLog(started: started, logLocator: { file },
            experienceTitle: names.experienceTitle, playlistTitle: names.playlistTitle,
            festivalTrack: names.festivalTrack)
    }

    func poll() {
        guard !ended else { return }
        autoreleasepool {
            let now = Date()
            if now.timeIntervalSince(lastPoll) > 12 {
                report("Polling delayed by \(Int(now.timeIntervalSince(lastPoll))) seconds")
            }
            lastPoll = now
            _ = log.update()
            let context = log.context
            if observed != context.phase {
                observed = context.phase
                report("Detected \(context.phase.rawValue)")
            }
            let elapsed = now.timeIntervalSince(sent)
            guard now >= retry, elapsed >= 5, previous != context || elapsed >= 30 else { return }
            do {
                if client == nil {
                    let rpc = DiscordRPC()
                    try rpc.connectAvailable()
                    client = rpc
                }
                try client?.setActivity(pid: pid, activity: FortnitePresence.activity(context: context, started: started))
                if previous?.phase != context.phase {
                    report("Discord acknowledged \(context.phase.rawValue) for PID \(pid)")
                }
                retry = .distantPast
                sent = Date()
                previous = context
            } catch {
                if retry == .distantPast { report("Discord error \(error), retrying") }
                client = nil
                previous = nil
                retry = Date().addingTimeInterval(15)
            }
        }
        queue.asyncAfter(deadline: .now() + (log.inFestival || log.phase == .joining || log.phase == .loading ? 1 : 5)) { self.poll() }
    }

    func finish() {
        ended = true
        ProcessInfo.processInfo.endActivity(activity)
        if let client {
            do { try client.setActivity(pid: pid, activity: nil); report("Activity cleared") }
            catch { report("Discord disconnected during cleanup") }
            client.disconnect()
        }
        report("Game exited")
        exit(0)
    }
}

@main
enum Agent {
    static func main() {
        guard CommandLine.arguments.count == 2 else { exit(64) }
        let file = URL(fileURLWithPath: CommandLine.arguments[1])
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd >= 0 {
            close(fd)
            report("Wake: log readable")
        } else {
            report("Wake: log open errno \(errno)")
        }
        let deadline = Date().addingTimeInterval(8)
        func detect() {
            if let app = NSWorkspace.shared.runningApplications.first(where: {
                !$0.isTerminated && $0.executableURL?.lastPathComponent == "FortniteClient-IOS-Shipping"
            }) {
                let session = Session(app: app, file: file)
                let source = DispatchSource.makeProcessSource(identifier: session.pid, eventMask: .exit, queue: session.queue)
                source.setEventHandler { source.cancel(); session.finish() }
                source.resume()
                if app.isTerminated { exit(0) }
                session.queue.async { session.poll() }
                return
            }
            if Date() >= deadline { report("No active game, exiting"); exit(0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { detect() }
        }
        detect()
        RunLoop.main.run()
    }
}
