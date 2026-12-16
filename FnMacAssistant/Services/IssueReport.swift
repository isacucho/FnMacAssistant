import Foundation

enum IssueReportCategory: String, CaseIterable, Identifiable {
    case game
    case tweak

    var id: String { rawValue }

    var title: String {
        switch self {
        case .game: "FnMacInstaller game issue"
        case .tweak: "FnMacTweak"
        }
    }

    var subtitle: String {
        switch self {
        case .game: "Installing, updating, launching or playing Fortnite."
        case .tweak: "A tweak that fails to apply, crashes or misbehaves in game."
        }
    }

    var systemImage: String {
        switch self {
        case .game: "gamecontroller"
        case .tweak: "puzzlepiece.extension"
        }
    }

    var titleTag: String {
        switch self {
        case .game: "FnMacInstaller"
        case .tweak: "FnMacTweak"
        }
    }

    var labels: [String] {
        switch self {
        case .game: []
        case .tweak: ["tweak"]
        }
    }
}

@MainActor
enum IssueReport {
    typealias Prepared = IssueReportCollector.Prepared

    static let consoleLineLimit = IssueReportCollector.consoleLineLimit
    static let zipMegabyteLimit = IssueReportCollector.zipByteLimit / 1_000_000

    static func prepare(_ category: IssueReportCategory, date: Date = Date()) async throws -> Prepared {
        let snapshot = snapshot(category, date: date)
        return try await Task.detached(priority: .userInitiated) {
            try IssueReportCollector.build(snapshot)
        }.value
    }

    static func snapshot(_ category: IssueReportCategory, date: Date) -> IssueReportCollector.Snapshot {
        let entries = ToolConsole.shared.entries
        let lines = entries.map { ($0.failed ? "! " : "  ") + $0.text }
        return IssueReportCollector.Snapshot(
            categoryKey: category.rawValue,
            titleTag: category.titleTag,
            labels: category.labels,
            date: date,
            header: header(for: category, date: date),
            summary: summary(),
            consoleLines: lines,
            appReportsFolder: AppTempDirectory.subdirectory("reports")
        )
    }

    static func header(for category: IssueReportCategory, date: Date) -> String {
        let setup = V3SetupModel.shared
        let controller = V3InstallController.shared
        let installer = InstallerService.shared
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info?["CFBundleVersion"] as? String ?? "unknown"
        let fortniteVersion = controller.installation?.version ?? installer.installedVersion ?? "not installed"
        let tweaks = controller.selectedTweaks
        let tweakLines = tweaks.isEmpty
            ? ["- none"]
            : tweaks.map { "- \($0.name) (\($0.id)) \($0.version ?? $0.revision ?? "unknown")" }
        let timestamp = ISO8601DateFormatter().string(from: date)
        return ([
            "Category: \(category.title)",
            "Generated: \(timestamp)",
            "FnMacAssistant: \(version) (\(build))",
            "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Architecture: \(IssueReportCollector.architecture)",
            "Install method: \(setup.method?.title ?? "not chosen")",
            "Fortnite version: \(fortniteVersion)",
            "Fortnite state: \(controller.stateTitle)",
            "Fortnite install: \(installer.installKind.title)",
            "Setup: \(setup.setupStatusSummary)",
            "Enabled tweaks:"
        ] + tweakLines).joined(separator: "\n")
    }

    static func summary() -> String {
        let setup = V3SetupModel.shared
        let controller = V3InstallController.shared
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let fortnite = controller.installation.map { "Fortnite \($0.version)" } ?? "Fortnite not installed"
        let method = setup.method?.title ?? "no install method"
        return "\(fortnite) · \(method) · macOS \(os.majorVersion).\(os.minorVersion)"
    }
}

nonisolated enum IssueReportCollector {
    struct Prepared: Sendable {
        let fileURL: URL
        let issueURL: URL
    }

    struct Snapshot: Sendable {
        let categoryKey: String
        let titleTag: String
        let labels: [String]
        let date: Date
        let header: String
        let summary: String
        let consoleLines: [String]
        let appReportsFolder: URL
    }

    enum Kind: Sendable {
        case appLog
        case gameLog
        case crash
    }

    struct Item: Sendable {
        let path: String
        let data: Data
        let modified: Date
        let kind: Kind
        let note: String?
    }

    struct Collection: Sendable {
        var items: [Item] = []
        var notFound: [String] = []
        var skipped: [String] = []
        var total = 0
    }

    enum ReportError: LocalizedError {
        case invalidURL

        var errorDescription: String? {
            switch self {
            case .invalidURL: "The GitHub issue link could not be created."
            }
        }
    }

    static let newIssueURL = "https://github.com/isacucho/FnMacAssistant/issues/new"
    static let appBundleID = "com.isacucho.FnMacAssistant"
    static let fortniteBundleID = "com.epicgames.FortniteGame"
    static let consoleLineLimit = 300
    static let excerptLimit = 4000
    static let urlLimit = 7000
    static let appReportLimit = 5
    static let fortniteSavedLogLimit = 6
    static let fortniteDocumentLogLimit = 12
    static let crashReportLimit = 10
    static let fileByteLimit = 4 * 1024 * 1024
    static let totalByteLimit = 60 * 1024 * 1024
    static let zipByteLimit = 25_000_000
    static let zipByteTarget = 24_500_000
    static let crashPrefixes = ["fortnite", "fnmac"]
    static let crashExtensions: Set<String> = ["ips", "crash", "diag", "hang", "spin", "panic"]

    static var userHome: URL {
        if let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    static func containerData(_ bundleID: String) -> URL {
        userHome.appending(path: "Library/Containers/\(bundleID)/Data", directoryHint: .isDirectory)
    }

    static var reportsFolder: URL {
        containerData(appBundleID).appending(path: "Documents/IssueReports", directoryHint: .isDirectory)
    }

    static var fortniteDocuments: URL {
        containerData(fortniteBundleID).appending(path: "Documents", directoryHint: .isDirectory)
    }

    static var diagnosticReports: URL {
        userHome.appending(path: "Library/Logs/DiagnosticReports", directoryHint: .isDirectory)
    }

    static var architecture: String {
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: &system.machine) { buffer in
            String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        var translated: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let rosetta = sysctlbyname("sysctl.proc_translated", &translated, &size, nil, 0) == 0 && translated == 1
        return rosetta ? "\(machine) (Rosetta)" : machine
    }

    static func displayPath(_ url: URL) -> String {
        redact(url.path)
    }

    static func redact(_ text: String) -> String {
        var result = text
        let homes = Set([NSHomeDirectory(), userHome.path]).filter { $0.hasPrefix("/Users/") }.sorted { $0.count < $1.count }
        for home in homes {
            result = result.replacingOccurrences(of: home, with: "~")
        }
        let rules: [(String, String)] = [
            (#"(?<=^|[\s'"])(--username|--password|--token|--code)('?)(=|\s+)('[^']*'|"[^"]*"|\S+)"#, "$1$2$3<redacted>"),
            (#"/Users/[^/\s'"]+"#, "~"),
            (#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, "<email>")
        ]
        for (pattern, template) in rules {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: template)
        }
        return result
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    static func build(_ snapshot: Snapshot) throws -> Prepared {
        let fm = FileManager.default
        let stamp = timestamp(snapshot.date)
        let baseName = "FnMacAssistant-feedback-\(snapshot.categoryKey)-\(stamp)"
        let reportName = "FnMacAssistant-report-\(snapshot.categoryKey)-\(stamp).txt"
        let folder = reportsFolder
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let console = consoleSection(snapshot.consoleLines)
        var collection = collect(snapshot)
        var dropped: [Item] = []
        let staging = folder.appending(path: ".staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: staging) }
        let zipURL = folder.appending(path: baseName + ".zip", directoryHint: .notDirectory)
        var zipped = false
        while true {
            try? fm.removeItem(at: staging)
            let root = staging.appending(path: baseName, directoryHint: .isDirectory)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let report = reportText(snapshot: snapshot, console: console, collection: collection, dropped: dropped)
            try Data(report.utf8).write(to: root.appending(path: reportName, directoryHint: .notDirectory))
            for item in collection.items where !isMetadataName(item.path) {
                let target = root.appending(path: item.path, directoryHint: .notDirectory)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try item.data.write(to: target)
            }
            try? fm.removeItem(at: zipURL)
            guard zip(root, to: zipURL) else { break }
            let size = (try? zipURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            if size <= zipByteTarget {
                zipped = true
                break
            }
            guard let index = dropCandidate(in: collection.items) else {
                zipped = true
                break
            }
            dropped.append(collection.items.remove(at: index))
        }
        let fileURL: URL
        let note: String
        if zipped {
            fileURL = zipURL
            note = "Attach the file \(zipURL.lastPathComponent) from the folder that just opened by dragging it into this issue."
        } else {
            try? fm.removeItem(at: zipURL)
            let report = reportText(snapshot: snapshot, console: console, collection: collection, dropped: dropped)
            fileURL = folder.appending(path: reportName, directoryHint: .notDirectory)
            try Data(report.utf8).write(to: fileURL, options: .atomic)
            note = "Attach the file \(reportName) from the folder that just opened by dragging it into this issue."
        }
        guard let issueURL = issueURL(snapshot: snapshot, excerpt: redact(console), note: note) else {
            throw ReportError.invalidURL
        }
        return Prepared(fileURL: fileURL, issueURL: issueURL)
    }

    static func dropCandidate(in items: [Item]) -> Int? {
        let logs = items.indices.filter { items[$0].kind == .gameLog || (items[$0].kind == .appLog && items[$0].path != consolePath) }
        let pool = logs.isEmpty ? items.indices.filter { items[$0].kind == .crash } : logs
        return pool.min { items[$0].modified < items[$1].modified }
    }

    static let consolePath = "logs/FnMacAssistant/console.log"

    static func collect(_ snapshot: Snapshot) -> Collection {
        var collection = Collection()
        let console = redact(snapshot.consoleLines.isEmpty ? "(console is empty)\n" : snapshot.consoleLines.joined(separator: "\n") + "\n")
        add(Item(path: consolePath, data: Data(console.utf8), modified: snapshot.date, kind: .appLog, note: nil), to: &collection)

        let appReports = files(in: snapshot.appReportsFolder, limit: appReportLimit, collection: &collection) { url in
            ["txt", "log"].contains(url.pathExtension.lowercased())
        }
        for file in appReports {
            addText(file, path: "logs/FnMacAssistant/reports/" + file.url.lastPathComponent, kind: .appLog, to: &collection)
        }

        let savedLogs = fortniteDocuments.appending(path: "FortniteGame/Saved/Logs", directoryHint: .isDirectory)
        for file in files(in: savedLogs, limit: fortniteSavedLogLimit, collection: &collection, where: isLogFile) {
            addText(file, path: "logs/Fortnite/Saved/Logs/" + file.url.lastPathComponent, kind: .gameLog, to: &collection)
        }

        for file in files(in: fortniteDocuments, limit: fortniteDocumentLogLimit, collection: &collection, where: isLogFile) {
            addText(file, path: "logs/Fortnite/Documents/" + file.url.lastPathComponent, kind: .gameLog, to: &collection)
        }

        var crashes = files(in: diagnosticReports, limit: nil, collection: &collection, where: isRelatedCrash).map { ($0, "crashes/") }
        let retired = diagnosticReports.appending(path: "Retired", directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: retired.path) {
            var ignored = Collection()
            crashes += files(in: retired, limit: nil, collection: &ignored, where: isRelatedCrash).map { ($0, "crashes/Retired/") }
        }
        crashes.sort { $0.0.modified > $1.0.modified }
        for (file, prefix) in crashes.prefix(crashReportLimit) {
            addText(file, path: prefix + file.url.lastPathComponent, kind: .crash, to: &collection)
        }
        if crashes.isEmpty {
            collection.notFound.append("\(displayPath(diagnosticReports)) (no Fortnite or FnMac crash reports)")
        }
        return collection
    }

    struct FileEntry {
        let url: URL
        let modified: Date
    }

    static func files(in folder: URL, limit: Int?, collection: inout Collection, where accept: (URL) -> Bool) -> [FileEntry] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            collection.notFound.append(displayPath(folder))
            return []
        }
        let entries = items.compactMap { url -> FileEntry? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  !isMetadataName(url.lastPathComponent), accept(url) else { return nil }
            return FileEntry(url: url, modified: values.contentModificationDate ?? .distantPast)
        }.sorted { $0.modified > $1.modified }
        if let limit { return Array(entries.prefix(limit)) }
        return entries
    }

    static func isMetadataName(_ path: String) -> Bool {
        path.split(separator: "/").contains { $0.hasPrefix("._") || $0 == ".DS_Store" }
    }

    static func isLogFile(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "log"
    }

    static func isRelatedCrash(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        let ids = [fortniteBundleID.lowercased(), appBundleID.lowercased()]
        if crashPrefixes.contains(where: { name.hasPrefix($0) }) || ids.contains(where: { name.contains($0) }) {
            return true
        }
        guard crashExtensions.contains(url.pathExtension.lowercased()),
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4096) else { return false }
        let text = String(decoding: head, as: UTF8.self).lowercased()
        return ids.contains(where: { text.contains($0) })
    }

    static func addText(_ file: FileEntry, path: String, kind: Kind, to collection: inout Collection) {
        let shown = displayPath(file.url)
        guard let handle = try? FileHandle(forReadingFrom: file.url) else {
            collection.skipped.append("\(shown) (not readable)")
            return
        }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else {
            collection.skipped.append("\(shown) (not readable)")
            return
        }
        let offset = size > UInt64(fileByteLimit) ? size - UInt64(fileByteLimit) : 0
        guard (try? handle.seek(toOffset: offset)) != nil, let data = try? handle.readToEnd() else {
            collection.skipped.append("\(shown) (not readable)")
            return
        }
        if data.prefix(8192).contains(0) {
            collection.skipped.append("\(shown) (binary file)")
            return
        }
        var text = String(decoding: data, as: UTF8.self)
        var note: String?
        if offset > 0 {
            if let newline = text.firstIndex(where: \.isNewline) {
                text = String(text[text.index(after: newline)...])
            }
            note = "last 4 MB of \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))"
        }
        let item = Item(path: path, data: Data(redact(text).utf8), modified: file.modified, kind: kind, note: note)
        if collection.total + item.data.count > totalByteLimit {
            collection.skipped.append("\(shown) (over the 60 MB total limit)")
            return
        }
        add(item, to: &collection)
    }

    static func add(_ item: Item, to collection: inout Collection) {
        collection.items.append(item)
        collection.total += item.data.count
    }

    static func consoleSection(_ lines: [String]) -> String {
        let recent = lines.suffix(consoleLineLimit)
        let body = recent.isEmpty ? "(console is empty)" : recent.joined(separator: "\n")
        return "Console (last \(recent.count) of up to \(consoleLineLimit) lines):\n" + body
    }

    static func reportText(snapshot: Snapshot, console: String, collection: Collection, dropped: [Item]) -> String {
        func size(_ item: Item) -> String {
            ByteCountFormatter.string(fromByteCount: Int64(item.data.count), countStyle: .file)
        }
        var sections = [snapshot.header, console]
        let attached = collection.items.map { item in
            "- \(item.path) (\(size(item))\(item.note.map { ", \($0)" } ?? ""))"
        }
        sections.append((["Attached files:"] + (attached.isEmpty ? ["- none"] : attached)).joined(separator: "\n"))
        if !dropped.isEmpty {
            let lines = dropped.map { "- \($0.path) (\(size($0)))" }
            sections.append((["Dropped to keep the zip under \(zipByteLimit / 1_000_000) MB (oldest first):"] + lines).joined(separator: "\n"))
        }
        if !collection.skipped.isEmpty {
            sections.append((["Skipped:"] + collection.skipped.map { "- \($0)" }).joined(separator: "\n"))
        }
        if !collection.notFound.isEmpty {
            sections.append((["Not found:"] + collection.notFound.map { "- \($0)" }).joined(separator: "\n"))
        }
        return redact(sections.joined(separator: "\n\n") + "\n")
    }

    static func zip(_ folder: URL, to destination: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--norsrc", "--noextattr", "--noqtn", "--noacl", "--keepParent", folder.path, destination.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0 && FileManager.default.fileExists(atPath: destination.path)
    }

    static func issueURL(snapshot: Snapshot, excerpt: String, note: String) -> URL? {
        let title = "[\(snapshot.titleTag)] " + snapshot.summary
        let header = redact(snapshot.header)
        var limit = min(excerptLimit, excerpt.count)
        while true {
            let clipped = String(excerpt.suffix(limit))
            let prefix = limit < excerpt.count ? "… (truncated)\n" : ""
            let body = """
            \(note)

            ## What happened


            ## Steps to reproduce
            1.
            2.

            ## Environment
            ```
            \(header)
            ```

            ## Console excerpt
            ```
            \(prefix)\(clipped)
            ```
            """
            var components = URLComponents(string: newIssueURL)
            var items = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "body", value: body)]
            if !snapshot.labels.isEmpty {
                items.append(URLQueryItem(name: "labels", value: snapshot.labels.joined(separator: ",")))
            }
            components?.queryItems = items
            let encodedQuery = components?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            components?.percentEncodedQuery = encodedQuery
            guard let url = components?.url else { return nil }
            if url.absoluteString.count <= urlLimit || limit == 0 { return url }
            limit = max(0, limit - 500)
        }
    }
}
