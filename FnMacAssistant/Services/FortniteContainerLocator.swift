//
//  FortniteContainerLocator.swift
//  FnMacAssistant
//
//  Created by Isacucho on 14/11/25.
//

import Foundation
import Darwin
import AppKit
import Combine   

final class FortniteContainerLocator: ObservableObject {
    static let requestAutoDetectionNotification = Notification.Name("FnMacAssistantRequestContainerAutoDetection")
    static let requestAutoDetectionWorkflowKey = "workflow"

    static let containerAccessGuidance = """
Choose the Fortnite folder inside ~/Library/Containers. Its name may be a UUID. If the folder is empty, launch Fortnite once and try again.
"""

    static let containerAccessFailureMessage = """
FnMacAssistant couldn't access Fortnite's container.
\(containerAccessGuidance)
"""

    struct ContainerCandidate: Identifiable, Hashable {
        let path: String
        let dataSize: UInt64
        let modified: Date

        var id: String { path }
    }

    nonisolated enum PreviousInstallation: Sendable {
        case direct, sideloaded

        func includes(_ name: String) -> Bool {
            switch self {
            case .sideloaded:
                return UUID(uuidString: name) != nil
            case .direct:
                return ["com.epicgames.fortnitegame", "com.epicgames.fortnitegame.notifservice",
                        "com.epicgames.fortnitegame.backgroundinstaller"].contains(name.lowercased())
            }
        }
    }

    struct ReviewCandidate: Identifiable, Sendable {
        let path: String
        let size: UInt64?
        var id: String { path }
    }

    struct ContainerReview: Sendable {
        let candidates: [ReviewCandidate]
        let needsFolderAccess: Bool
    }

    struct RemovalResult: Sendable {
        let removed: Set<String>
        let emptied: Set<String>
        let permissionDenied: Set<String>
        let failures: [String]

        var message: String {
            var lines = failures
            if !removed.isEmpty {
                let noun = removed.count == 1 ? "container" : "containers"
                lines.insert("Moved \(removed.count) \(noun) to the Trash.", at: 0)
            }
            if !emptied.isEmpty {
                let noun = emptied.count == 1 ? "container" : "containers"
                lines.append("Emptied \(emptied.count) \(noun). The folders remain, but the old game data no longer uses disk space.")
            }
            return lines.joined(separator: "\n")
        }
    }

    nonisolated static func missingReviewedContainers(_ paths: Set<String>) -> Set<String> {
        Set(paths.filter { path in
            do {
                _ = try FileManager.default.attributesOfItem(atPath: path)
                return false
            } catch {
                return isMissingFile(error)
            }
        })
    }

    nonisolated static func trashReviewedContainers(
        _ requested: Set<String>, from previous: PreviousInstallation
    ) async -> RemovalResult {
        var removed = Set<String>()
        var emptied = Set<String>()
        var permissionDenied = Set<String>()
        var failures: [String] = []
        for path in requested.sorted() {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            do {
                let identity = try containerIdentity(at: url)
                guard previous.includes(url.lastPathComponent), try isFortniteContainer(url) else {
                    failures.append("Couldn’t verify \(url.lastPathComponent) for removal.")
                    continue
                }
                guard await !FortniteContainerWriteGuard.isFortniteRunning() else {
                    failures.append("Fortnite started running. Quit it before retrying the remaining containers.")
                    break
                }
                do {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    removed.insert(path)
                } catch {
                    if isMissingFile(error) {
                        removed.insert(path)
                        continue
                    }
                    guard await !FortniteContainerWriteGuard.isFortniteRunning() else {
                        failures.append("Fortnite started running. Quit it before retrying the remaining containers.")
                        break
                    }
                    do {
                        try emptyReviewedContainer(url, identity: identity)
                        emptied.insert(path)
                    } catch {
                        if isContainerPermissionError(error) { permissionDenied.insert(path) }
                        failures.append("Couldn’t finish emptying \(url.lastPathComponent). \(error.localizedDescription)")
                    }
                }
            } catch {
                if isContainerPermissionError(error) {
                    permissionDenied.insert(path)
                } else {
                    failures.append("\(url.lastPathComponent) · \(error.localizedDescription)")
                }
            }
        }
        return RemovalResult(removed: removed, emptied: emptied, permissionDenied: permissionDenied, failures: failures)
    }

    nonisolated private static let containerMetadataName = ".com.apple.containermanagerd.metadata.plist"

    nonisolated static func retryTrashEmptiedContainers(
        _ paths: Set<String>, from previous: PreviousInstallation
    ) async -> Set<String> {
        var removed = missingReviewedContainers(paths)
        for path in paths.subtracting(removed) {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            guard url.deletingLastPathComponent().standardizedFileURL.path == containersFolder.path,
                  previous.includes(url.lastPathComponent),
                  (try? containerIdentity(at: url)) != nil,
                  let entries = try? FileManager.default.contentsOfDirectory(atPath: path),
                  entries.allSatisfy({ $0 == containerMetadataName }),
                  await !FortniteContainerWriteGuard.isFortniteRunning() else { continue }
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                removed.insert(path)
            } catch {}
        }
        return removed
    }

    nonisolated private static func containerIdentity(at url: URL) throws -> stat {
        var value = stat()
        guard lstat(url.path, &value) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard value.st_mode & S_IFMT == S_IFDIR else { throw CocoaError(.fileReadInvalidFileName) }
        return value
    }

    nonisolated private static func emptyReviewedContainer(_ url: URL, identity: stat) throws {
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(descriptor) }

        var opened = stat()
        guard fstat(descriptor, &opened) == 0, opened.st_dev == identity.st_dev,
              opened.st_ino == identity.st_ino else { throw CocoaError(.fileReadInvalidFileName) }

        let files = FileManager.default
        let metadata = containerMetadataName
        let entries = try files.contentsOfDirectory(atPath: url.path)
        // Keep the identifying plist until the data is gone, so a partial failure can be retried.
        let ordered = entries.filter { $0 != metadata } + entries.filter { $0 == metadata }
        for name in ordered {
            try Task.checkCancellation()
            if removefileat(descriptor, name, nil, removefile_flags_t(REMOVEFILE_RECURSIVE)) != 0 && errno != ENOENT {
                let error = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                if name != metadata || !isContainerPermissionError(error) { throw error }
            }
        }
        let remaining = try files.contentsOfDirectory(atPath: url.path)
        let current = try containerIdentity(at: url)
        guard current.st_dev == identity.st_dev, current.st_ino == identity.st_ino,
              remaining.allSatisfy({ $0 == metadata }) else { throw CocoaError(.fileWriteUnknown) }
    }

    nonisolated static var containersFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Containers", directoryHint: .isDirectory)
            .resolvingSymlinksInPath().standardizedFileURL
    }

    nonisolated static let primaryContainerIdentifier = "com.epicgames.FortniteGame"
    nonisolated static let secondaryAppContainerIdentifiers = ["local.fnmacinstaller.fortnite"]

    nonisolated static var primaryContainerURL: URL {
        containersFolder.appendingPathComponent(primaryContainerIdentifier, isDirectory: true)
    }

    nonisolated static func isPrimaryContainer(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        return url.lastPathComponent.lowercased() == primaryContainerIdentifier.lowercased()
            && url.deletingLastPathComponent().path == containersFolder.path
    }

    nonisolated static func primaryContainerExists() -> Bool {
        (try? isRealDirectory(primaryContainerURL)) == true
    }

    nonisolated static func containerRoleLabel(for path: String) -> String {
        isPrimaryContainer(path)
            ? "Primary container (\(primaryContainerIdentifier)) — recommended"
            : "Secondary container"
    }

    nonisolated static func canDeleteDetectedContainer(_ path: String) -> Bool {
        (try? isFortniteContainer(URL(fileURLWithPath: path), allowDataFallback: false)) == true
    }

    nonisolated static var primaryContainerSuggestion: String? {
        guard primaryContainerExists() else { return nil }
        return "The primary Fortnite container is ~/Library/Containers/\(primaryContainerIdentifier). Select it instead."
    }

    nonisolated private static func isSecondaryAppContainer(_ name: String) -> Bool {
        secondaryAppContainerIdentifiers.contains { $0.lowercased() == name.lowercased() }
    }

    nonisolated static func reviewContainers(
        in folder: URL, from previous: PreviousInstallation, authorized: [URL] = []
    ) -> ContainerReview {
        var directories: [URL]
        var needsFolderAccess = false
        do {
            directories = try FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            )
        } catch {
            directories = []
            needsFolderAccess = isContainerPermissionError(error)
        }
        let listed = Set(directories.map(\.path))
        directories += authorized.filter { !listed.contains($0.path) }

        var candidates: [ReviewCandidate] = []
        for entry in directories {
            guard previous.includes(entry.lastPathComponent) else { continue }
            do {
                guard try isFortniteContainer(entry, in: folder) else { continue }
            } catch {
                needsFolderAccess = needsFolderAccess || isContainerPermissionError(error)
                continue
            }

            let size: UInt64?
            do {
                size = try reviewSize(of: entry)
            } catch {
                size = nil
                needsFolderAccess = needsFolderAccess || isContainerPermissionError(error)
            }
            candidates.append(ReviewCandidate(path: entry.path, size: size))
        }
        return ContainerReview(candidates: candidates.sorted {
            let lhsPrimary = isPrimaryContainer($0.path)
            if lhsPrimary != isPrimaryContainer($1.path) { return lhsPrimary }
            return ($0.size ?? 0, $0.path) > ($1.size ?? 0, $1.path)
        }, needsFolderAccess: needsFolderAccess)
    }

    nonisolated static func isFortniteContainer(
        _ entry: URL, in folder: URL = containersFolder, allowDataFallback: Bool = true
    ) throws -> Bool {
        let entry = entry.standardizedFileURL
        guard entry.deletingLastPathComponent().path == folder.standardizedFileURL.path,
              entry.resolvingSymlinksInPath().path == entry.path else { return false }

        let values = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink == false else { return false }
        let name = entry.lastPathComponent
        if isFortniteIdentifier(name) { return true }
        guard UUID(uuidString: name) != nil else { return false }

        var denied: Error?
        do {
            if let verified = try matchesContainerMetadata(entry) { return verified }
        } catch {
            if isContainerPermissionError(error) { denied = error }
            else if !isMissingFile(error) { throw error }
        }
        guard allowDataFallback else { return false }

        // A sideloaded extension may have no game data, only an Application Scripts link.
        do {
            if try hasSideloadedExtensionAlias(in: entry) { return true }
        } catch {
            if isContainerPermissionError(error) { denied = error }
        }
        do {
            let game = entry.appendingPathComponent("Data/Documents/FortniteGame", isDirectory: true)
            if try isRealDirectory(game) { return true }
        } catch {
            if isContainerPermissionError(error) { denied = error }
            else if !isMissingFile(error) { throw error }
        }
        if let denied { throw denied }
        return false
    }

    nonisolated private static func isMissingFile(_ error: Error) -> Bool {
        let code = (error as? CocoaError)?.code
        return code == .fileReadNoSuchFile || code == .fileNoSuchFile
    }

    nonisolated private static func isRealDirectory(_ url: URL) throws -> Bool {
        guard url.resolvingSymlinksInPath().path == url.path else { return false }
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values.isDirectory == true && values.isSymbolicLink == false
    }

    nonisolated private static func hasSideloadedExtensionAlias(in entry: URL) throws -> Bool {
        let scripts = entry.appendingPathComponent("Data/Library/Application Scripts", isDirectory: true)
        guard try isRealDirectory(scripts) else { return false }
        let keys: Set<URLResourceKey> = [.isAliasFileKey, .isSymbolicLinkKey]
        let entries = try FileManager.default.contentsOfDirectory(at: scripts, includingPropertiesForKeys: Array(keys))
        for link in entries {
            let pattern = #"(?i)^com\.epicgames\.FortniteGame\.[a-z0-9_-]+\.(NotifService|BackgroundInstaller)$"#
            guard link.lastPathComponent.range(of: pattern, options: .regularExpression) != nil else { continue }
            let values = try link.resourceValues(forKeys: keys)
            if values.isSymbolicLink == true || values.isAliasFile == true { return true }
        }
        return false
    }

    nonisolated private static func matchesContainerMetadata(_ entry: URL) throws -> Bool? {
        let marker = entry.appendingPathComponent(".com.apple.containermanagerd.metadata.plist")
        let markerValues = try marker.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard markerValues.isRegularFile == true, markerValues.isSymbolicLink == false else { return false }
        let data = try Data(contentsOf: marker)
        let metadata = try PropertyListSerialization.propertyList(from: data, format: nil)
        // An explicit owner takes precedence over references to other apps in the plist.
        if let identifier = (metadata as? [String: Any])?["MCMMetadataIdentifier"] as? String,
           !identifier.isEmpty, UUID(uuidString: identifier) == nil {
            return isFortniteIdentifier(identifier) || containsFortniteBundleID(identifier)
        }
        return containsFortniteBundleID(metadata) ? true : nil
    }

    nonisolated private static func containsFortniteBundleID(_ value: Any) -> Bool {
        switch value {
        case let text as String:
            return text.range(of: #"(?i)(?<![a-z0-9_.-])(?:[a-z0-9]{10}\.)?com\.epicgames\.fortnitegame(?![a-z0-9_-])"#,
                              options: .regularExpression) != nil
        case let dictionary as [String: Any]:
            return dictionary.contains { containsFortniteBundleID($0.key) || containsFortniteBundleID($0.value) }
        case let array as [Any]:
            return array.contains(where: containsFortniteBundleID)
        default:
            return false
        }
    }

    nonisolated private static func isFortniteIdentifier(_ identifier: String) -> Bool {
        let value = identifier.lowercased()
        return ["com.epicgames.fortnitegame", "com.epicgames.fortnite"].contains {
            value == $0 || value.hasPrefix($0 + ".")
        }
    }

    nonisolated private static func reviewSize(of folder: URL) throws -> UInt64 {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        var pending = [folder]
        var bytes: UInt64 = 0
        while let directory = pending.popLast() {
            let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
            for entry in entries {
                let values = try entry.resourceValues(forKeys: keys)
                guard values.isSymbolicLink == false else { continue }
                if values.isDirectory == true {
                    pending.append(entry)
                } else if values.isRegularFile == true {
                    bytes += UInt64(max(0, values.totalFileAllocatedSize ?? values.fileSize ?? 0))
                }
            }
        }
        return bytes
    }

    struct LocateResult {
        let selected: ContainerCandidate
        let additional: [ContainerCandidate]
    }

    struct DetectionOutcome {
        let allCandidates: [ContainerCandidate]
        let selected: ContainerCandidate?
        let additional: [ContainerCandidate]
        let ambiguousCandidates: [ContainerCandidate]
        let suggestedCandidate: ContainerCandidate?
        let needsPatchPrompt: Bool
        let allTiny: Bool
        let accessDenied: Bool
    }

    static let shared = FortniteContainerLocator()

    @Published var cachedPath: String? {
        didSet {
            if let path = cachedPath {
                UserDefaults.standard.set(path, forKey: "FortniteContainerPath")
            } else {
                UserDefaults.standard.removeObject(forKey: "FortniteContainerPath")
            }
            UserDefaults.standard.removeObject(forKey: Self.manualContainerKey)
        }
    }

    private static let manualContainerKey = "FortniteContainerPathIsManual"

    private init() {
        // Load cache from UserDefaults
        cachedPath = UserDefaults.standard.string(forKey: "FortniteContainerPath")
    }

    // MARK: - Public API

    func getContainerPath() -> String? {
        if let cached = cachedPath, !cached.isEmpty {
            let manual = UserDefaults.standard.bool(forKey: Self.manualContainerKey)
            if !manual, !Self.isPrimaryContainer(cached), Self.primaryContainerExists() {
                let primary = Self.primaryContainerURL.path
                cachedPath = primary
                return primary
            }
            return cached
        }

        let found = locateContainer()
        cachedPath = found
        return found
    }

    func resetContainer() {
        cachedPath = nil
    }

    func manuallySetContainer(path: String) {
        cachedPath = path
        UserDefaults.standard.set(true, forKey: Self.manualContainerKey)
    }

    // MARK: - Automatic detection

    func locateContainer() -> String? {
        locateContainerWithDetails()?.selected.path
    }

    func locateContainerWithDetails() -> LocateResult? {
        let outcome = detectContainerOutcome()
        guard let selected = outcome.selected else {
            return nil
        }

        let additional = outcome.additional
        return LocateResult(selected: selected, additional: additional)
    }

    func detectContainerOutcome() -> DetectionOutcome {
        let search = findContainerCandidates()
        let candidates = deduplicatedCandidates(search.candidates)
        let tinyThresholdBytes: UInt64 = 5 * 1024 * 1024
        let allTiny = !candidates.isEmpty && candidates.allSatisfy { $0.dataSize < tinyThresholdBytes }

        guard !candidates.isEmpty else {
            return DetectionOutcome(
                allCandidates: [],
                selected: nil,
                additional: [],
                ambiguousCandidates: [],
                suggestedCandidate: nil,
                needsPatchPrompt: false,
                allTiny: false,
                accessDenied: search.accessDenied
            )
        }

        if let primary = candidates.first(where: { Self.isPrimaryContainer($0.path) }) {
            return outcomeSelecting(primary, from: candidates, allTiny: allTiny)
        }

        let inspections = candidates.map { inspectContainer($0) }
        let withFortniteGame = inspections.filter(\.hasFortniteGameFolder)
        if withFortniteGame.count == 1, let selected = withFortniteGame.first?.candidate {
            return outcomeSelecting(selected, from: candidates, allTiny: allTiny)
        }

        let logCandidates = withFortniteGame.filter(\.hasLogs)
        if logCandidates.count == 1, let selected = logCandidates.first?.candidate {
            return outcomeSelecting(selected, from: candidates, allTiny: allTiny)
        }

        if logCandidates.count > 1 {
            let persistentCandidates = logCandidates.filter(\.hasPersistentDownloadContent)
            if persistentCandidates.count == 1, let selected = persistentCandidates.first?.candidate {
                return outcomeSelecting(selected, from: candidates, allTiny: allTiny)
            }
            if persistentCandidates.count > 1 {
                let ambiguous = persistentCandidates.map(\.candidate)
                return DetectionOutcome(
                    allCandidates: candidates,
                    selected: nil,
                    additional: [],
                    ambiguousCandidates: ambiguous,
                    suggestedCandidate: ambiguous.first,
                    needsPatchPrompt: false,
                    allTiny: allTiny,
                    accessDenied: false
                )
            }
        }

        return DetectionOutcome(
            allCandidates: candidates,
            selected: nil,
            additional: [],
            ambiguousCandidates: [],
            suggestedCandidate: nil,
            needsPatchPrompt: true,
            allTiny: allTiny,
            accessDenied: false
        )
    }

    @MainActor
    func performVerifyContainerCheck() async -> DetectionOutcome {
        let before = deduplicatedCandidates(findContainerCandidates().candidates)
        let previousLogDates = Dictionary(uniqueKeysWithValues: before.map { ($0.path, logsDirectoryModifiedDate(for: $0)) })

        openFortnite()
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        terminateFortnite()
        try? await Task.sleep(nanoseconds: 2_000_000_000)

        let outcome = detectContainerOutcome()
        if let selected = outcome.selected, Self.isPrimaryContainer(selected.path) {
            return outcome
        }
        let updatedLogCandidates = outcome.allCandidates.filter { candidate in
            let currentLogDate = logsDirectoryModifiedDate(for: candidate)
            guard let priorLogDate = previousLogDates[candidate.path] else {
                return currentLogDate != .distantPast
            }
            return currentLogDate > priorLogDate
        }

        if let selected = updatedLogCandidates.sorted(by: logsModifiedSort).first {
            return outcomeSelecting(selected, from: outcome.allCandidates, allTiny: outcome.allTiny)
        }

        let candidatesWithLogs = outcome.allCandidates.filter {
            logsDirectoryModifiedDate(for: $0) != .distantPast
        }
        if let selected = candidatesWithLogs.sorted(by: logsModifiedSort).first {
            return outcomeSelecting(selected, from: outcome.allCandidates, allTiny: outcome.allTiny)
        }

        return outcome
    }

    @MainActor
    func restoreContainersAndRegenerate() async -> DetectionOutcome {
        let existing = deduplicatedCandidates(findContainerCandidates().candidates)
        do {
            try deleteContainers(paths: existing.map(\.path))
        } catch {
            return detectContainerOutcome()
        }

        openFortnite()
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        terminateFortnite()
        try? await Task.sleep(nanoseconds: 2_000_000_000)

        return detectContainerOutcome()
    }

    func deleteContainers(paths: [String]) throws {
        let unique = Set(paths)
        for path in unique {
            guard try Self.isFortniteContainer(URL(fileURLWithPath: path), allowDataFallback: false) else {
                throw CocoaError(.fileReadNoPermission)
            }
        }
        for path in unique {
            try FileManager.default.removeItem(atPath: path)
        }
    }

    private func findContainerCandidates() -> (candidates: [ContainerCandidate], accessDenied: Bool) {
        let containersURL = Self.containersFolder

        var containerDirs: [URL]
        var accessDenied = false
        do {
            containerDirs = try FileManager.default.contentsOfDirectory(
                at: containersURL,
                includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
                options: .skipsHiddenFiles
            )
        } catch {
            containerDirs = []
            accessDenied = Self.isContainerPermissionError(error)
        }
        var listed = Set(containerDirs.map(\.path))
        let primaryURL = Self.primaryContainerURL
        if !containerDirs.contains(where: { Self.isPrimaryContainer($0.path) }),
           FileManager.default.fileExists(atPath: primaryURL.path) {
            containerDirs.append(primaryURL)
            listed.insert(primaryURL.path)
        }
        containerDirs += authorizedContainers.filter { !listed.contains($0.path) }

        var candidates: [ContainerCandidate] = []
        for dir in containerDirs {
            let name = dir.lastPathComponent
            let secondaryApp = Self.isSecondaryAppContainer(name)
            guard secondaryApp || Self.isFortniteIdentifier(name) || UUID(uuidString: name) != nil else { continue }
            do {
                let recognized = secondaryApp
                    ? try Self.isRealDirectory(dir.appendingPathComponent("Data/Documents/FortniteGame", isDirectory: true))
                    : try Self.isFortniteContainer(dir, in: containersURL)
                guard recognized else { continue }
                let properties = try dir.resourceValues(forKeys: [.contentModificationDateKey])
                candidates.append(ContainerCandidate(
                    path: dir.path,
                    dataSize: fortniteDataSize(in: dir),
                    modified: properties.contentModificationDate ?? .distantPast
                ))
            } catch {
                accessDenied = accessDenied || Self.isContainerPermissionError(error)
            }
        }

        return (candidates.sorted(by: candidateSort), accessDenied)
    }

    nonisolated private static func isContainerPermissionError(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain,
           [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(error.code) { return true }
        if error.domain == NSPOSIXErrorDomain && (error.code == Int(EACCES) || error.code == Int(EPERM)) { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? NSError).map { isContainerPermissionError($0) } ?? false
    }

    private func deduplicatedCandidates(_ candidates: [ContainerCandidate]) -> [ContainerCandidate] {
        var bestByPath: [String: ContainerCandidate] = [:]

        for candidate in candidates {
            guard let existing = bestByPath[candidate.path] else {
                bestByPath[candidate.path] = candidate
                continue
            }

            if candidateSort(candidate, existing) {
                bestByPath[candidate.path] = candidate
            }
        }

        return bestByPath.values.sorted(by: candidateSort)
    }

    func canAccessContainersDirectory() -> Bool {
        let containersURL = Self.containersFolder
        return (try? FileManager.default.contentsOfDirectory(
            at: containersURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: .skipsHiddenFiles
        )) != nil
    }

    private func inspectContainer(_ candidate: ContainerCandidate) -> ContainerInspection {
        let rootURL = URL(fileURLWithPath: candidate.path, isDirectory: true)
        let fortniteGameURL = rootURL
            .appendingPathComponent("Data/Documents/FortniteGame", isDirectory: true)
        let logsURL = fortniteGameURL
            .appendingPathComponent("Saved/Logs", isDirectory: true)
        let persistentDownloadDirURL = fortniteGameURL
            .appendingPathComponent("PersistentDownloadDir", isDirectory: true)

        return ContainerInspection(
            candidate: candidate,
            hasFortniteGameFolder: directoryExists(at: fortniteGameURL),
            hasLogs: directoryContainsFiles(at: logsURL),
            hasPersistentDownloadContent: directoryContainsAnything(at: persistentDownloadDirURL)
        )
    }

    private func directoryExists(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private func directoryContainsFiles(at url: URL) -> Bool {
        guard directoryExists(at: url),
              let contents = try? FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                options: [.skipsHiddenFiles]
              ) else {
            return false
        }

        return contents.contains { item in
            let values = try? item.resourceValues(forKeys: [.isRegularFileKey])
            return values?.isRegularFile == true
        }
    }

    private func directoryContainsAnything(at url: URL) -> Bool {
        guard directoryExists(at: url),
              let contents = try? FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
              ) else {
            return false
        }

        return !contents.isEmpty
    }

    private func logsDirectoryModifiedDate(for candidate: ContainerCandidate) -> Date {
        let logsURL = URL(fileURLWithPath: candidate.path, isDirectory: true)
            .appendingPathComponent("Data/Documents/FortniteGame/Saved/Logs", isDirectory: true)

        guard directoryExists(at: logsURL) else {
            return .distantPast
        }

        return (try? logsURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    func logsDirectoryModifiedDate(forPath path: String) -> Date? {
        let logsURL = URL(fileURLWithPath: path, isDirectory: true)
            .appendingPathComponent("Data/Documents/FortniteGame/Saved/Logs", isDirectory: true)

        guard directoryExists(at: logsURL) else {
            return nil
        }

        return try? logsURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private func outcomeSelecting(
        _ selected: ContainerCandidate,
        from allCandidates: [ContainerCandidate],
        allTiny: Bool
    ) -> DetectionOutcome {
        let additional = allCandidates.filter { $0.path != selected.path }
        return DetectionOutcome(
            allCandidates: allCandidates,
            selected: selected,
            additional: additional,
            ambiguousCandidates: [],
            suggestedCandidate: selected,
            needsPatchPrompt: false,
            allTiny: allTiny,
            accessDenied: false
        )
    }

    private func candidateSort(_ lhs: ContainerCandidate, _ rhs: ContainerCandidate) -> Bool {
        let lhsPrimary = Self.isPrimaryContainer(lhs.path)
        if lhsPrimary != Self.isPrimaryContainer(rhs.path) { return lhsPrimary }
        if lhs.dataSize == rhs.dataSize {
            return lhs.modified > rhs.modified
        }
        return lhs.dataSize > rhs.dataSize
    }

    private func logsModifiedSort(_ lhs: ContainerCandidate, _ rhs: ContainerCandidate) -> Bool {
        let lhsLogsDate = logsDirectoryModifiedDate(for: lhs)
        let rhsLogsDate = logsDirectoryModifiedDate(for: rhs)

        if lhsLogsDate == rhsLogsDate {
            return candidateSort(lhs, rhs)
        }
        return lhsLogsDate > rhsLogsDate
    }

    @MainActor
    private func openFortnite() {
        let url = URL(fileURLWithPath: "/Applications/Fortnite.app", isDirectory: true)
        NSWorkspace.shared.open(url)
    }

    @MainActor
    private func terminateFortnite() {
        let runningApps = NSWorkspace.shared.runningApplications
        for app in runningApps {
            if let executablePath = app.executableURL?.path.lowercased(),
               executablePath.contains("/fortnite.app/") || executablePath.contains("/fortniteclient-ios-shipping.app/") {
                app.forceTerminate()
                continue
            }

            if app.localizedName?.lowercased().contains("fortnite") == true {
                app.forceTerminate()
            }
        }
    }

    private func fortniteDataSize(in containerURL: URL) -> UInt64 {
        let fortniteGamePath = containerURL
            .appendingPathComponent("Data/Documents/FortniteGame", isDirectory: true)

        return directorySize(at: fortniteGamePath)
    }

    private func directorySize(at url: URL) -> UInt64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey],
            options: [.skipsHiddenFiles],
            errorHandler: nil
        ) else {
            return 0
        }

        var total: UInt64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                  values.isRegularFile == true else {
                continue
            }

            if let allocated = values.totalFileAllocatedSize {
                total += UInt64(allocated)
            } else if let fileSize = values.fileSize {
                total += UInt64(fileSize)
            }
        }

        return total
    }

    // Keep access to explicitly selected containers for subsequent workflows in this process.
    private(set) var authorizedContainers: [URL] = []
    private var scopedContainers: [URL] = []

    deinit {
        for url in scopedContainers { url.stopAccessingSecurityScopedResource() }
    }

    @MainActor
    func chooseFortniteContainer() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Select Fortnite Container"
        panel.message = Self.containerAccessGuidance
        panel.directoryURL = Self.primaryContainerExists() ? Self.primaryContainerURL : Self.containersFolder
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Allow Access"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        let suggestion = Self.isPrimaryContainer(url.path) ? nil : Self.primaryContainerSuggestion
        do {
            guard try Self.isFortniteContainer(url) else {
                if scoped { url.stopAccessingSecurityScopedResource() }
                showSelectionError("No Fortnite identifier or matching game data was found in this folder.", suggestion: suggestion)
                return nil
            }
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            showSelectionError(error.localizedDescription, suggestion: suggestion)
            return nil
        }
        if scoped {
            if scopedContainers.contains(url) { url.stopAccessingSecurityScopedResource() }
            else { scopedContainers.append(url) }
        }
        if !authorizedContainers.contains(url) { authorizedContainers.append(url) }
        return url
    }

    @MainActor
    private func showSelectionError(_ message: String, suggestion: String? = nil) {
        let alert = NSAlert()
        alert.messageText = "Couldn’t verify the selected container"
        alert.informativeText = [message, suggestion].compactMap { $0 }.joined(separator: "\n\n")
        alert.runModal()
    }
}

private struct ContainerInspection {
    let candidate: FortniteContainerLocator.ContainerCandidate
    let hasFortniteGameFolder: Bool
    let hasLogs: Bool
    let hasPersistentDownloadContent: Bool
}
