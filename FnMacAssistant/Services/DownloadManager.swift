//
//  DownloadManager.swift
//  FnMacAssistant
//
//  Created by Isacucho on 06/11/25.
//

import Foundation
import Combine
import SwiftUI

final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var downloads: [DownloadItem] = []
    @Published var defaultDownloadFolder: URL? = nil
    @Published private(set) var requiresDownloadFolderReauthorization = false

    @AppStorage("defaultDownloadFolderPath") var defaultDownloadFolderPath: String?
    @AppStorage("defaultDownloadFolderBookmark") private var defaultDownloadFolderBookmark: String?

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    private var taskToItem: [Int: DownloadItem] = [:]

    override init() {
        super.init()
        restoreSavedFolder()
    }

    // MARK: - Folder persistence
    private func restoreSavedFolder() {
        if restoreFolderFromBookmark() {
            requiresDownloadFolderReauthorization = false
            return
        }

        if let path = defaultDownloadFolderPath {
            let url = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: url.path) {
                defaultDownloadFolder = url
                requiresDownloadFolderReauthorization = requiresSecurityScopedAccess(for: url)
                return
            }
        }

        requiresDownloadFolderReauthorization = false
        defaultDownloadFolder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    }

    func setDownloadFolder(_ url: URL) {
        defaultDownloadFolder = url
        defaultDownloadFolderPath = url.path
        requiresDownloadFolderReauthorization = false

        do {
            let bookmarkData = try url.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            defaultDownloadFolderBookmark = bookmarkData.base64EncodedString()
        } catch {
            defaultDownloadFolderBookmark = nil
            requiresDownloadFolderReauthorization = requiresSecurityScopedAccess(for: url)
            print("Failed to create download folder bookmark: \(error)")
        }
    }

    func resetDownloadFolder() {
        defaultDownloadFolder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        defaultDownloadFolderPath = nil
        defaultDownloadFolderBookmark = nil
        requiresDownloadFolderReauthorization = false
    }

    // MARK: - Start Download
    func startDownload(from url: URL, fileName: String? = nil) {
        guard !requiresDownloadFolderReauthorization else {
            print("Download folder requires reauthorization before starting download")
            return
        }

        guard let folder = resolvedDownloadFolder() else {
            print("No valid folder available for download")
            return
        }

        let item = DownloadItem(url: url, fileName: fileName)
        DispatchQueue.main.async {
            self.downloads = [item] // ensure only one active
        }

        var request = URLRequest(url: url)
        request.setValue("FnMacAssistant/2.0 (macOS)", forHTTPHeaderField: "User-Agent")

        let task = session.downloadTask(with: request)
        item.state = .downloading
        item.taskIdentifier = task.taskIdentifier
        item.localFileURL = folder.appendingPathComponent(item.fileName)
        taskToItem[task.taskIdentifier] = item

        DispatchQueue.main.async {
            self.downloads = [item]
        }

        task.resume()
    }

    func availableDiskSpaceBytes() -> Int64? {
        guard !requiresDownloadFolderReauthorization else { return nil }

        return withDownloadFolderAccess { folder in
            if let attributes = try? FileManager.default.attributesOfFileSystem(forPath: folder.path),
               let freeSize = attributes[.systemFreeSize] as? NSNumber {
                let bytes = freeSize.int64Value
                if bytes > 0 {
                    return bytes
                }
            }

            if let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
               let capacity = values.volumeAvailableCapacityForImportantUsage {
                if capacity > 0 {
                    return capacity
                }
            }

            if let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
               let capacity = values.volumeAvailableCapacity {
                let bytes = Int64(capacity)
                if bytes > 0 {
                    return bytes
                }
            }

            return nil
        }
    }

    // MARK: - Pause / Resume / Cancel
    func pause(_ item: DownloadItem) {
        guard item.state == .downloading, let id = item.taskIdentifier else { return }
        session.getAllTasks { tasks in
            guard let task = tasks.first(where: { $0.taskIdentifier == id }) as? URLSessionDownloadTask else { return }
            task.cancel { resumeDataOrNil in
                DispatchQueue.main.async {
                    item.resumeData = resumeDataOrNil
                    item.state = .paused
                    item.taskIdentifier = nil
                    self.objectWillChange.send()
                }
            }
        }
    }

    func resume(_ item: DownloadItem) {
        if let resume = item.resumeData {
            let task = self.session.downloadTask(withResumeData: resume)
            item.state = .downloading
            item.resumeData = nil
            item.taskIdentifier = task.taskIdentifier
            self.taskToItem[task.taskIdentifier] = item
            DispatchQueue.main.async {
                self.objectWillChange.send()
            }
            task.resume()
        } else {
            startDownload(from: item.url, fileName: item.suggestedFileName)
        }
    }

    func pauseOrResume(_ item: DownloadItem) {
        if item.state == .downloading {
            pause(item)
        } else if item.state == .paused {
            resume(item)
        }
    }

    func cancel(_ item: DownloadItem) {
        guard let id = item.taskIdentifier else {
            DispatchQueue.main.async {
                item.state = .cancelled
                self.objectWillChange.send()
            }
            return
        }

        session.getAllTasks { tasks in
            if let task = tasks.first(where: { $0.taskIdentifier == id }) {
                task.cancel()
            }
            DispatchQueue.main.async {
                item.state = .cancelled
                item.taskIdentifier = nil
                self.objectWillChange.send()
            }
        }
    }

    func cancelCurrentDownload() {
        guard let current = downloads.first else { return }
        cancel(current)
    }
    
    func clearDownloads() {
        DispatchQueue.main.async {
            self.downloads.removeAll()
        }
    }
    
    var isDownloading: Bool {
        downloads.contains(where: { $0.state == .downloading })
    }

    var isActive: Bool {
        downloads.contains(where: { $0.state == .downloading || $0.state == .paused })
    }

    func item(for url: URL) -> DownloadItem? {
        downloads.first(where: { $0.url == url })
    }

    func activeItem(for url: URL) -> DownloadItem? {
        downloads.first(where: { $0.url == url && ($0.state == .downloading || $0.state == .paused) })
    }

    func cancelAndClear(_ item: DownloadItem) {
        cancel(item)
        clearDownloads()
    }

    func retry(_ item: DownloadItem) {
        startDownload(from: item.url, fileName: item.suggestedFileName)
    }

    func downloadedFile(named fileName: String) -> URL? {
        guard let folder = resolvedDownloadFolder() else { return nil }
        let file = folder.appendingPathComponent(fileName)
        if let active = downloads.first(where: { $0.localFileURL?.standardizedFileURL == file.standardizedFileURL }),
           active.state != .finished {
            return nil
        }
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    private func restoreFolderFromBookmark() -> Bool {
        guard
            let bookmarkString = defaultDownloadFolderBookmark,
            let bookmarkData = Data(base64Encoded: bookmarkString)
        else {
            return false
        }

        var isStale = false

        do {
            let url = try URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )

            guard FileManager.default.fileExists(atPath: url.path) else {
                defaultDownloadFolderBookmark = nil
                return false
            }

            defaultDownloadFolder = url
            defaultDownloadFolderPath = url.path
            requiresDownloadFolderReauthorization = false

            if isStale {
                setDownloadFolder(url)
            }

            return true
        } catch {
            print("Failed to restore download folder bookmark: \(error)")
            defaultDownloadFolderBookmark = nil
            return false
        }
    }

    private func resolvedDownloadFolder() -> URL? {
        defaultDownloadFolder ??
            FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    }

    private func requiresSecurityScopedAccess(for url: URL) -> Bool {
        let homePath = NSHomeDirectory()
        return !url.path.hasPrefix(homePath)
    }

    private func withDownloadFolderAccess<T>(_ body: (URL) throws -> T?) rethrows -> T? {
        guard let folder = resolvedDownloadFolder() else { return nil }

        let needsSecurityScope = defaultDownloadFolderBookmark != nil && requiresSecurityScopedAccess(for: folder)
        let hasAccess = needsSecurityScope ? folder.startAccessingSecurityScopedResource() : false
        defer {
            if hasAccess {
                folder.stopAccessingSecurityScopedResource()
            }
        }

        return try body(folder)
    }
}

// MARK: - URLSessionDownloadDelegate
extension DownloadManager: URLSessionDownloadDelegate {

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {

        guard let item = taskToItem[downloadTask.taskIdentifier] else { return }

        do {
            let dest = try self.withDownloadFolderAccess { targetFolder throws -> URL in
                let fm = FileManager.default
                let dest = targetFolder.appendingPathComponent(item.fileName)

                if !fm.fileExists(atPath: targetFolder.path) {
                    try fm.createDirectory(at: targetFolder, withIntermediateDirectories: true)
                }

                if fm.fileExists(atPath: dest.path) {
                    try fm.removeItem(at: dest)
                }

                try fm.moveItem(at: location, to: dest)
                return dest
            }

            guard let dest else {
                throw CocoaError(.fileNoSuchFile)
            }

            DispatchQueue.main.async {
                item.localFileURL = dest
                item.state = .finished
                item.progress = 1.0
                item.totalBytesWritten = downloadTask.countOfBytesReceived
                item.totalBytesExpected = downloadTask.countOfBytesExpectedToReceive
                item.taskIdentifier = nil
                self.objectWillChange.send()
                print("✅ Download finished and moved to: \(dest.path)")
            }
        } catch {
            DispatchQueue.main.async {
                item.errorMessage = "Failed to save file: \(error.localizedDescription)"
                item.state = .failed
                item.taskIdentifier = nil
                self.objectWillChange.send()
                print("❌ Error moving file: \(error)")
            }
        }

        taskToItem[downloadTask.taskIdentifier] = nil
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let item = taskToItem[downloadTask.taskIdentifier] else { return }

        DispatchQueue.main.async {
            item.totalBytesWritten = totalBytesWritten
            item.totalBytesExpected = totalBytesExpectedToWrite
            item.progress = totalBytesExpectedToWrite > 0
                ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
                : 0
            self.objectWillChange.send()
        }
    }
}
