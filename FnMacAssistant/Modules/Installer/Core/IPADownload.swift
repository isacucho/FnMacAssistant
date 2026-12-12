import Foundation
import Darwin

nonisolated struct IPAEntry: Codable, Equatable {
    let name: String
    let downloadURL: URL
    let description: String
    enum CodingKeys: String, CodingKey { case name, downloadURL = "download_url", description }
    var displayName: String {
        String(name.dropLast(4)).replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
    }
    var gameVersion: String? {
        guard let range=name.range(of:"[0-9]+(?:\\.[0-9]+)+",options:.regularExpression) else{return nil}
        return String(name[range])
    }
    static func latestVersion(in entries:[IPAEntry]) -> String {
        entries.compactMap(\.gameVersion).max { $0.compare($1,options:.numeric) == .orderedAscending } ?? "—"
    }
    var summary: String {
        description.components(separatedBy: "\n").map { $0.trimmingCharacters(in:.whitespaces) }
            .filter { !$0.isEmpty }.suffix(3).joined(separator: " ")
    }
    static let catalogURL = URL(string:"https://gist.githubusercontent.com/isacucho/fb6a16acae4e592603540249cbb7e08d/raw/list.json")!
    static func secure(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host != nil && url.user == nil && url.password == nil
    }
    static func decode(_ data: Data) throws -> [IPAEntry] {
        guard data.count <= 1024*1024 else { throw DownloadError("The IPA catalog is too large.") }
        let entries = try JSONDecoder().decode([IPAEntry].self, from:data)
        guard !entries.isEmpty, entries.count <= 100, Set(entries.map(\.name)).count == entries.count,
              entries.allSatisfy({ !$0.name.isEmpty && $0.name.count <= 200 &&
                  $0.name.lowercased().hasSuffix(".ipa") && !$0.name.contains("/") && !$0.name.contains("\\") &&
                  !$0.name.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) &&
                  $0.description.count <= 60000 && secure($0.downloadURL) }) else {
            throw DownloadError("The IPA catalog contains invalid entries.")
        }
        return entries
    }
}
nonisolated struct DownloadError: LocalizedError {
    let message: String
    init(_ message:String) { self.message=message }
    var errorDescription:String? { message }
}

nonisolated final class TemporaryIPA {
    let directory: URL
    let file: URL
    init() throws {
        var template=Array(FileManager.default.temporaryDirectory.appendingPathComponent("FnMacDownload-XXXXXX").path.utf8CString)
        guard let path=mkdtemp(&template) else { throw DownloadError("Could not create a temporary download folder.") }
        directory=URL(fileURLWithPath:String(cString:path),isDirectory:true)
        file=directory.appendingPathComponent("Download.ipa")
    }
    func cleanup() { try? FileManager.default.removeItem(at:directory) }
    deinit { cleanup() }
}

nonisolated final class IPATransfer: NSObject, URLSessionDataDelegate {
    typealias Completion = (Result<TemporaryIPA,Error>) -> Void
    private var session: URLSession!
    private var task: URLSessionDataTask?
    private var owned: TemporaryIPA?
    private var handle: FileHandle?
    private var completion: Completion?
    private let progress: (Int64,Int64) -> Void
    private let maximum: Int64
    private let validateURL:(URL)->Bool
    private var received: Int64=0
    private var expected: Int64 = -1
    private var failure: Error?
    private var lastProgress = Date.distantPast
    init(maximum:Int64, configuration:URLSessionConfiguration = .ephemeral,
         validateURL:@escaping(URL)->Bool = IPAEntry.secure,
         progress:@escaping(Int64,Int64)->Void, completion:@escaping Completion) {
        self.maximum=maximum;self.validateURL=validateURL;self.progress=progress;self.completion=completion
        super.init()
        configuration.timeoutIntervalForRequest=60
        configuration.timeoutIntervalForResource=7200
        configuration.urlCache=nil;configuration.httpCookieStorage=nil
        let queue=OperationQueue();queue.maxConcurrentOperationCount=1
        session=URLSession(configuration:configuration,delegate:self,delegateQueue:queue)
    }
    func start(_ url:URL) {
        guard task == nil else { return }
        do {
            guard validateURL(url) else { throw DownloadError("A secure HTTPS download URL is required.") }
            let owned=try TemporaryIPA();self.owned=owned
            guard FileManager.default.createFile(atPath:owned.file.path,contents:nil,attributes:[.posixPermissions:0o600]) else {
                throw DownloadError("Could not create the temporary IPA.")
            }
            handle=try FileHandle(forWritingTo:owned.file)
            var request=URLRequest(url:url);request.cachePolicy = .reloadIgnoringLocalCacheData
            task=session.dataTask(with:request);task?.resume()
        } catch { finish(.failure(error)) }
    }
    func setPaused(_ paused:Bool) { if paused { task?.suspend() } else { task?.resume() } }
    func cancel() {
        task?.cancel();task?.resume()
    }
    func urlSession(_ session:URLSession, task:URLSessionTask, willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest, completionHandler:@escaping(URLRequest?)->Void) {
        guard let url=request.url,validateURL(url) else {
            failure=DownloadError("The server redirected to an insecure URL.")
            completionHandler(nil);return
        }
        completionHandler(request)
    }
    func urlSession(_ session:URLSession, dataTask:URLSessionDataTask, didReceive response:URLResponse,
                    completionHandler:@escaping(URLSession.ResponseDisposition)->Void) {
        guard let http=response as? HTTPURLResponse, http.statusCode == 200,
              let url=http.url,validateURL(url) else {
            failure=DownloadError("The download server did not return a valid file. Refresh the IPA list and try again.")
            completionHandler(.cancel);return
        }
        expected=response.expectedContentLength
        guard expected <= maximum else {
            failure=DownloadError("The download exceeds the allowed size.");completionHandler(.cancel);return
        }
        completionHandler(.allow)
    }
    func urlSession(_ session:URLSession, dataTask:URLSessionDataTask, didReceive data:Data) {
        guard failure == nil else { return }
        guard Int64(data.count) <= maximum-received else {
            failure=DownloadError("The download exceeds the allowed size.");dataTask.cancel();return
        }
        do { try handle?.write(contentsOf:data);received+=Int64(data.count) }
        catch { failure=error;dataTask.cancel();return }
        if Date().timeIntervalSince(lastProgress) >= 0.15 {
            lastProgress=Date();let current=received,total=expected
            DispatchQueue.main.async { self.progress(current,total) }
        }
    }
    func urlSession(_ session:URLSession, task:URLSessionTask, didCompleteWithError error:Error?) {
        do { try handle?.close();handle=nil } catch { failure=error }
        if let failure=failure ?? error { finish(.failure(failure));return }
        guard received > 0, expected < 0 || received == expected, let owned else {
            finish(.failure(DownloadError("The download was empty or incomplete.")));return
        }
        let current=received,total=expected
        DispatchQueue.main.async { self.progress(current,total) }
        finish(.success(owned))
    }
    private func finish(_ result:Result<TemporaryIPA,Error>) {
        guard let callback=completion else { return }
        completion=nil;try? handle?.close();handle=nil
        if case .failure = result { owned?.cleanup() }
        owned=nil
        session.invalidateAndCancel()
        DispatchQueue.main.async { callback(result) }
    }
}
