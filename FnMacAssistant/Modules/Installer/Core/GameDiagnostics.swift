import Foundation
import Darwin

nonisolated struct DiagnosticTarget {
    let pid: pid_t
    let role: String
}

nonisolated enum DiagnosticMetrics {
    static let nanosecondsPerTick: Double? = {
        var value=mach_timebase_info_data_t()
        guard mach_timebase_info(&value)==KERN_SUCCESS,value.denom>0 else{return nil}
        return Double(value.numer)/Double(value.denom)
    }()
    static func usage(_ pid: pid_t) -> rusage_info_v2? {
        var value = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &value) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        return status == 0 ? value : nil
    }
    static func scalar<T>(_ name: String, _ initial: T) -> T? {
        var value = initial, count = MemoryLayout<T>.size
        return withUnsafeMutablePointer(to: &value) { sysctlbyname(name, $0, &count, nil, 0) } == 0 ? value : nil
    }
    static func system() -> [String: Any] {
        var result: [String: Any] = ["thermal_state": ProcessInfo.processInfo.thermalState.rawValue]
        if let pressure = scalar("kern.memorystatus_vm_pressure_level", Int32(0)) { result["memory_pressure"] = pressure }
        if let swap = scalar("vm.swapusage", xsw_usage()) { result["swap_used_bytes"] = swap.xsu_used }
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var vm = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
        let rc = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        if rc == KERN_SUCCESS {
            result["system_pageouts"] = vm.pageouts
            result["system_compressions"] = vm.compressions
            result["system_swapouts"] = vm.swapouts
            result["compressed_pages"] = vm.compressor_page_count
        }
        var cpu = host_cpu_load_info_data_t()
        count = mach_msg_type_number_t(MemoryLayout.size(ofValue: cpu) / MemoryLayout<integer_t>.size)
        let cpuRC = withUnsafeMutablePointer(to: &cpu) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        if cpuRC == KERN_SUCCESS {
            result["cpu_ticks"] = [cpu.cpu_ticks.0, cpu.cpu_ticks.1, cpu.cpu_ticks.2, cpu.cpu_ticks.3]
        }
        return result
    }
    static func delta(_ new: UInt64, _ old: UInt64) -> UInt64 { new >= old ? new - old : 0 }
    static func process(_ target: DiagnosticTarget, value: rusage_info_v2, previous: rusage_info_v2?, seconds: Double) -> [String: Any] {
        var result: [String: Any] = ["pid": target.pid, "role": target.role,
            "resident_bytes": value.ri_resident_size, "footprint_bytes": value.ri_phys_footprint]
        if let old = previous, old.ri_proc_start_abstime == value.ri_proc_start_abstime, seconds > 0 {
            let user = delta(value.ri_user_time, old.ri_user_time)
            let kernel = delta(value.ri_system_time, old.ri_system_time)
            if let timebase=nanosecondsPerTick {
                result["cpu_percent_one_core"] = (Double(user) + Double(kernel)) * timebase / (seconds * 1e9) * 100
            }
            result["disk_read_bytes"] = delta(value.ri_diskio_bytesread, old.ri_diskio_bytesread)
            result["disk_write_bytes"] = delta(value.ri_diskio_byteswritten, old.ri_diskio_byteswritten)
            result["pageins"] = delta(value.ri_pageins, old.ri_pageins)
        }
        return result
    }
}

nonisolated enum DiagnosticStack {
    static func categories(_ text: String) -> [String: Int] {
        let patterns: [(String, [String])] = [
            ("gpu_present", ["metal", "mtl", "iogpu", "agx", "presentdrawable"]),
            ("shader_compile", ["shader", "pipeline", "compilefunction", "compilergl"]),
            ("asset_io", ["pread", "__read", "iostore", "pakfile", "asyncload", "bulkdata"]),
            ("video", ["avplayer", "videotoolbox", "movieplayer"]),
            ("window_drawable", ["resize", "layoutsubviews", "setcontentscale", "viewwilltransition", "drawable"]),
            ("compatibility_runtime", ["fnmac", "framecompat", "sessioncompat", "pointercompat", "moviecompat"]),
            ("keychain", ["secitem", "securityd", "keychain"]),
            ("network", ["recv", "connect", "cfnetwork", "nsurlsession"]),
            ("synchronization", ["semaphore_wait", "__psynch", "__ulock_wait", "mach_msg"])]
        var active = false, result: [String: Int] = [:]
        for line in text.split(separator: "\n") {
            if line.contains("Call graph:") { active = true; continue }
            if line.contains("Binary Images:") { break }
            guard active else { continue }
            let lower = line.lowercased()
            for (category, needles) in patterns where needles.contains(where: lower.contains) {
                result[category, default: 0] += 1
            }
        }
        return result
    }
    static func capture(pid: pid_t, expectedStart: UInt64) -> [String: Any] {
        guard DiagnosticMetrics.usage(pid)?.ri_proc_start_abstime == expectedStart else { return ["status": "process_changed"] }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FnMacStack-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent("sample.txt")
            let fd = Darwin.open(file.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { return ["status": "unavailable"] }; Darwin.close(fd)
            let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            process.arguments = [String(pid), "1", "10", "-file", file.path]
            process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
            try process.run()
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 8, execute: timeout)
            process.waitUntilExit(); timeout.cancel()
            guard process.terminationStatus == 0 else { return ["status": "unavailable", "tool_exit": process.terminationStatus] }
            let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
            let data = try handle.read(upToCount: 2 * 1024 * 1024) ?? Data()
            return ["status": "captured", "categories": categories(String(decoding: data, as: UTF8.self)),
                    "duration_seconds": 1, "interval_ms": 10, "possibly_truncated": data.count == 2 * 1024 * 1024]
        } catch { return ["status": "unavailable"] }
    }
}

nonisolated final class GameDiagnostics {
    static let interval: Double = 2
    static let maximumSamples = 600
    static let maximumBytes = 2 * 1024 * 1024
    let directory: URL
    private let queue = DispatchQueue(label: "FnMacInstaller.diagnostics", qos: .utility)
    private let stackQueue = DispatchQueue(label: "FnMacInstaller.diagnostics.stack", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var handle: FileHandle?
    private var bytes = 0, samples = 0, marks = 0, pressureWarnings = 0, observedThermal = 0
    private var previous: [pid_t: rusage_info_v2] = [:]
    private var previousSystem: [String: Any] = [:]
    private var previousTime: Double?
    private let started = Date()
    private let lifecycleLog: URL?
    private var lastStack = -Double.infinity
    private var sawGame = false, stopped = false, captureBusy = false
    private var maxInterval: Double = 0, monitorCPU: Double = 0, peakFootprint: UInt64 = 0
    private var initialSwap: UInt64?, latestSwap: UInt64?
    private var targetProvider: () -> [DiagnosticTarget]
    private var notify: (Bool, String) -> Void
    private var observedPIDs = Set<pid_t>()
    init(parent: URL, metadata: [String: Any], lifecycleLog: URL? = nil, targets: @escaping () -> [DiagnosticTarget], notify: @escaping (Bool, String) -> Void) throws {
        self.targetProvider = targets; self.notify = notify; self.lifecycleLog = lifecycleLog
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        directory = parent.appendingPathComponent("FnMac-Diagnostic-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent("timeline.jsonl")
        let fd = Darwin.open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try append(["type": "metadata", "schema": 1, "started_utc": ISO8601DateFormatter().string(from: started),
                    "sample_interval_seconds": Self.interval, "maximum_minutes": 20, "configuration": metadata])
    }
    func start() {
        queue.async { [self] in
            guard self.timer == nil, !self.stopped else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: Self.interval, leeway: .milliseconds(200))
            timer.setEventHandler { [weak self] in self?.tick() }; self.timer = timer; timer.resume()
        }
    }
    func event(_ code: String) { queue.async { self.recordEvent(code) } }
    private func recordEvent(_ code: String) {
        guard !stopped else { return }
        do { try append(["type": "event", "elapsed_seconds": Date().timeIntervalSince(started), "code": code]) }
        catch { finish("write_failed") }
    }
    private func append(_ object: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]); data.append(10)
        guard bytes + data.count <= Self.maximumBytes else { throw NSError(domain: "FnMacDiagnosticLimit", code: 1) }
        try handle?.write(contentsOf: data); bytes += data.count
    }
    private func tick() {
        guard !stopped else { return }
        if Date().timeIntervalSince(started) >= 20 * 60 { finish("time_limit"); return }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = previousTime.map { now - $0 } ?? 0
        maxInterval = max(maxInterval, elapsed)
        let targets = Array(targetProvider().prefix(2))
        if targets.contains(where: { $0.role == "game" }) { sawGame = true }
        if sawGame && !targets.contains(where: { $0.role == "game" }) { finish("game_exit_detected"); return }
        if !sawGame && Date().timeIntervalSince(started) > 90 { finish("game_not_observed"); return }
        var processes: [[String: Any]] = [], next: [pid_t: rusage_info_v2] = [:]
        for target in targets + [DiagnosticTarget(pid: getpid(), role: "monitor")] {
            guard let value = DiagnosticMetrics.usage(target.pid) else { continue }
            let record = DiagnosticMetrics.process(target, value: value, previous: previous[target.pid], seconds: elapsed)
            processes.append(record); next[target.pid] = value
            if target.role == "game" { peakFootprint = max(peakFootprint, value.ri_phys_footprint) }
            if target.role == "monitor" { monitorCPU += record["cpu_percent_one_core"] as? Double ?? 0 }
            else { observedPIDs.insert(target.pid) }
        }
        var system = DiagnosticMetrics.system()
        if let ticks = system["cpu_ticks"] as? [UInt32], let old = previousSystem["cpu_ticks"] as? [UInt32] {
            let differences = zip(ticks, old).map { Double($0 &- $1) }, total = zip(ticks, old).map { Double($0 &- $1) }.reduce(0, +)
            if total > 0 { system["cpu_busy_percent"] = (1 - differences[2] / total) * 100 }
        }
        if (system["memory_pressure"] as? Int32 ?? 1) > 1 { pressureWarnings += 1 }
        observedThermal = max(observedThermal, system["thermal_state"] as? Int ?? 0)
        if let swap = system["swap_used_bytes"] as? UInt64 { if initialSwap == nil { initialSwap = swap }; latestSwap = swap }
        do {
            try append(["type": "sample", "elapsed_seconds": Date().timeIntervalSince(started),
                        "interval_seconds": elapsed, "processes": processes, "system": system])
            previous = next; previousTime = now; previousSystem = system; samples += 1
            if samples >= Self.maximumSamples { finish("time_limit"); return }
            let status = "Recording · \(Int(Date().timeIntervalSince(started)))s · \(marks) stutter marks"
            DispatchQueue.main.async { self.notify(false, status) }
        } catch { finish("write_failed_or_size_limit") }
    }
    func markStutter() {
        queue.async {
            guard !self.stopped, self.marks < 60 else { return }
            self.marks += 1; self.recordEvent("stutter_mark")
            let now = ProcessInfo.processInfo.systemUptime
            guard !self.captureBusy, now - self.lastStack >= 15, self.marks <= 16,
                  let target = self.targetProvider().first(where: { $0.role == "game" }),
                  let start = DiagnosticMetrics.usage(target.pid)?.ri_proc_start_abstime else { return }
            self.captureBusy = true; self.lastStack = now
            let mark = self.marks
            self.stackQueue.async {
                let result = DiagnosticStack.capture(pid: target.pid, expectedStart: start)
                self.queue.async {
                    self.captureBusy = false
                    guard !self.stopped else { return }
                    do { try self.append(["type": "stack_categories", "stutter_mark": mark, "result": result]) }
                    catch { self.finish("write_failed") }
                }
            }
        }
    }
    func stop(reason: String = "user_stopped") { queue.sync { finish(reason) } }
    private func finish(_ reason: String) {
        guard !stopped else { return }; stopped = true; timer?.cancel(); timer = nil
        if let log = lifecycleLog {
            for record in Self.lifecycleEvents(log, since: started.timeIntervalSince1970, pids: observedPIDs) {
                try? append(record)
            }
        }
        try? append(["type": "finished", "reason": reason, "samples": samples, "stutter_marks": marks])
        try? handle?.synchronize(); try? handle?.close(); handle = nil
        let swapGrowth = DiagnosticMetrics.delta(latestSwap ?? 0, initialSwap ?? 0)
        let summary = """
        FnMacInstaller diagnostic report
        Result: \(reason)
        Samples: \(samples), every ~2 seconds; stutter marks: \(marks).
        Game peak physical footprint: \(peakFootprint) bytes.
        Memory-pressure warning samples: \(pressureWarnings).
        System swap growth: \(swapGrowth) bytes (system-wide; not Fortnite attribution).
        Highest thermal state: \(observedThermal) (0 nominal, 1 fair, 2 serious, 3 critical).
        Longest monitor interval: \(String(format: "%.3f", maxInterval)) seconds.
        Monitor mean CPU: \(String(format: "%.3f", monitorCPU / Double(max(samples - 1, 1))))% of one core (excludes the optional sample tool).

        How to investigate timeline.jsonl:
        Correlate stutter_mark timestamps with neighboring samples and stack_categories.
        Rising compression/pageouts/swap plus pressure warnings supports memory pressure.
        Read/page-in bursts plus asset_io samples suggest loading or streaming work.
        shader_compile indicates pipeline/shader compilation in sampled stacks.
        window_drawable and compatibility_runtime help correlate window/adapter work with pauses.
        gpu_present or synchronization can be normal frame pacing, not proof of GPU overload.
        High system CPU with low game CPU can mean contention from other apps.
        A >6-second sample interval can reflect system scheduling pressure or sleep, not game FPS.
        game_exit_detected does not distinguish quitting from a crash.
        No FPS/GPU-time capture is available here; this report does not establish a root cause alone.

        Only Mark Stutter requests a 1-second stack sample (10 ms interval, at most every 15s).
        Marking from the installer can background the game; account for that when reading stacks.
        Sampling may briefly add overhead. Raw stacks are discarded; only categories are exported.
        Recording does not change game settings, signing, RPC, log verbosity or account storage.
        No raw game logs, process arguments, tokens, credentials or upload are collected.
        The installer must remain open. Recording stops at game exit or after ~20 minutes.
        Add a NOTE.txt with the time of the stutter, mode, VSync state, resolution and FPS cap.
        """
        do {
            try Data((summary + "\n").utf8).write(to: directory.appendingPathComponent("REPORT.txt"), options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: directory.appendingPathComponent("REPORT.txt").path)
        } catch {
            DispatchQueue.main.async { self.notify(true, "Recording stopped. Report write failed; partial timeline may be available.") }; return
        }
        DispatchQueue.main.async { self.notify(true, "Report saved locally · \(self.samples) samples · \(self.marks) stutter marks") }
    }
    static func lifecycleEvents(_ url: URL, since: Double, pids: Set<pid_t>) -> [[String: Any]] {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return [] }; defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid() else { return [] }
        var data = Data(count: 64 * 1024)
        let n = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, max(0, info.st_size - off_t($0.count))) }
        guard n > 0 else { return [] }; data.count = n
        let allowed: Set<String> = ["BOOTSTRAP_START", "GAME_OPEN_CALLBACK", "BROKER_READY", "BROKER_FAILED",
            "BROKER_CHILD_TERMINATED", "BROKER_CONTAINER_NOT_FOUND", "REUSED_GAME_WITHOUT_NEW_BRIDGE"]
        return String(decoding: data, as: UTF8.self).split(separator: "\n").suffix(128).compactMap { line in
            let fields = line.split(separator: " ")
            guard fields.count >= 3, let timestamp = Double(fields[0]), timestamp >= since,
                  fields[1].hasPrefix("PID="), let pid = pid_t(fields[1].dropFirst(4)), pids.contains(pid),
                  allowed.contains(String(fields[2])) else { return nil }
            return ["type": "lifecycle", "elapsed_seconds": timestamp - since, "pid": pid, "code": String(fields[2])]
        }
    }
    deinit { timer?.cancel(); try? handle?.close() }
}
