import Foundation
import CryptoKit

nonisolated enum SupportedBuilds {
    static let hashesByVersion: [String:Set<String>] = ["44.00":[
        "51e4755b12a1eb06a0fc298f95ebbb8a9d74e1aa88162540066f1ed3e26fc8a9",
        "970eebb399fa3002c9d91ddcd18e66b1f7fa8a50f67773c7ff8c3f5d06b95da2",
        "7b8c9c07af8f86aea1f1d7cd33c40e88b5f5c5f35ecef068f7e39b1c742f2c35",
        "bf8a5766161efe3f87f2590d7fd5717829125678f42e51ad48c992447ad8b19b"
    ],"44.00.1":[
        "5041e9d208ccafe25e554150a26d82ec031a94811f84278812a64dc85e48253f",
        "2c5f98846ed5454c75e2f131bff76a6946448e0c2052108830f6f67d3e8a33ed",
        "16c6c66587028d689e7a96eb0e41243210ecf49d7026759ed43432a865d0567d"
    ]]

    private static let registry=TestedIPARegistry(bundled:hashesByVersion)
    static var currentHashes:[String:Set<String>] {registry.snapshot}
    static var executableSHA256: Set<String> { Set(currentHashes.values.flatMap { $0 }) }
    static func refresh(force:Bool=false)->String {
        let keys=["UpdatePublicKey.bin","UpdatePublicKey-macbook.bin"].compactMap {name in
            Bundle.main.resourceURL.flatMap{try? Data(contentsOf:$0.appendingPathComponent(name))}
        }
        let cache=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first?
            .appendingPathComponent("FnMacInstaller/TestedIPAs.plist")
        return registry.refresh(keys:keys,cache:cache,bundledDirectory:Bundle.main.resourceURL?.appendingPathComponent("TestedIPAs"),force:force)
    }
    static var supportedVersions: Set<String> { Set(currentHashes.filter { !$0.value.isEmpty }.keys) }
    static var versionDescription: String { supportedVersions.sorted { $0.compare($1,options:.numeric) == .orderedAscending }.joined(separator:", ") }

    static func accepts(_ sha256: String) -> Bool {
        executableSHA256.contains(sha256)
    }
    static func accepts(_ sha256:String,version:String) -> Bool {
        currentHashes[version]?.contains(sha256) == true
    }
}

nonisolated struct TestedIPAManifest:Codable {
    let schema:Int
    let revision:Int
    let builds:[String:[String]]
}

nonisolated final class TestedIPARegistry {
    static let base="https://raw.githubusercontent.com/JustPatrox/FnMacInstaller/main/TestedIPAs/"
    static let manifestURL=URL(string:base+"registry.json")!
    private let state=NSLock()
    private let fetching=NSLock()
    private var hashes:[String:Set<String>]
    private var revision=0
    private var lastAttempt=Date.distantPast
    private var loaded=false
    init(bundled:[String:Set<String>]) {hashes=bundled}
    var snapshot:[String:Set<String>] {state.lock();defer{state.unlock()};return hashes}
    var currentRevision:Int {state.lock();defer{state.unlock()};return revision}
    static func verify(_ bytes:Data,signature:Data,keys:[Data])throws->TestedIPAManifest {
        guard bytes.count<=128*1024,signature.count==64,keys.contains(where:{raw in
            guard let key=try? Curve25519.Signing.PublicKey(rawRepresentation:raw) else{return false}
            return key.isValidSignature(signature,for:bytes)
        }) else {throw NSError(domain:"TestedIPAs",code:1,userInfo:[NSLocalizedDescriptionKey:"The tested IPA list has an invalid signature."])}
        let manifest=try JSONDecoder().decode(TestedIPAManifest.self,from:bytes)
        guard manifest.schema==1,manifest.revision>0,manifest.revision<=1_000_000_000,
              !manifest.builds.isEmpty,manifest.builds.count<=128,
              manifest.builds.values.reduce(0,{$0+$1.count})<=2048,
              manifest.builds.allSatisfy({version,hashes in
                  version.count<=32 && version.range(of:"\\A[0-9]+(?:\\.[0-9]+){1,3}\\z",options:.regularExpression) != nil &&
                  !hashes.isEmpty && hashes.count==Set(hashes).count && hashes.allSatisfy({hash in
                      hash.utf8.count==64 && hash.utf8.allSatisfy({(48...57).contains($0) || (97...102).contains($0)})
                  })
              }) else {throw NSError(domain:"TestedIPAs",code:2,userInfo:[NSLocalizedDescriptionKey:"The tested IPA list contains invalid entries."])}
        return manifest
    }
    private func apply(_ bytes:Data,_ signature:Data,keys:[Data])throws {
        let value=try Self.verify(bytes,signature:signature,keys:keys)
        state.lock();defer{state.unlock()}
        guard value.revision>=revision else {throw NSError(domain:"TestedIPAs",code:3,userInfo:[NSLocalizedDescriptionKey:"An older tested IPA list was rejected."])}
        let next=value.builds.mapValues{Set($0)}
        guard value.revision != revision || next==hashes else {throw NSError(domain:"TestedIPAs",code:4,userInfo:[NSLocalizedDescriptionKey:"The tested IPA list revision was reused."])}
        hashes=next;revision=value.revision
    }
    func refresh(keys:[Data],cache:URL?,bundledDirectory:URL?=nil,force:Bool=false,now:Date=Date(),fetch:(URL,Int)throws->Data = TestedRegistryDownload.get)->String {
        fetching.lock();defer{fetching.unlock()}
        guard !keys.isEmpty else {return "Using bundled tested IPAs; verification keys are unavailable."}
        if !loaded {
            loaded=true
            if let bundledDirectory,
               let bytes=try? Data(contentsOf:bundledDirectory.appendingPathComponent("registry.json")),bytes.count<=128*1024,
               let manifest=try? JSONDecoder().decode(TestedIPAManifest.self,from:bytes),manifest.revision>0,manifest.revision<=1_000_000_000,
               let signature=try? Data(contentsOf:bundledDirectory.appendingPathComponent("signatures/\(manifest.revision).sig")) {
                try? apply(bytes,signature,keys:keys)
            }
            if let cache,let size=(try? cache.resourceValues(forKeys:[.fileSizeKey,.isSymbolicLinkKey])),
               size.isSymbolicLink != true,(size.fileSize ?? Int.max)<=256*1024,
               let bytes=try? Data(contentsOf:cache),let saved=try? PropertyListSerialization.propertyList(from:bytes,format:nil) as? [String:Data],
               let manifest=saved["manifest"],let signature=saved["signature"] {
                try? apply(manifest,signature,keys:keys)
            }
        }
        guard force || now.timeIntervalSince(lastAttempt)>=15*60 else {return "Using tested IPA list revision \(currentRevision)."}
        lastAttempt=now
        do {
            let manifest=try fetch(Self.manifestURL,128*1024)
            guard manifest.count<=128*1024 else {throw NSError(domain:"TestedIPAs",code:5)}
            let unsigned=try JSONDecoder().decode(TestedIPAManifest.self,from:manifest)
            guard unsigned.revision>0,unsigned.revision<=1_000_000_000 else {throw NSError(domain:"TestedIPAs",code:6)}
            let signature=try fetch(URL(string:Self.base+"signatures/\(unsigned.revision).sig")!,64)
            try apply(manifest,signature,keys:keys)
            if let cache {
                let folder=cache.deletingLastPathComponent()
                try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                if (try? folder.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) != true &&
                   (try? cache.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) != true,
                   let data=try? PropertyListSerialization.data(fromPropertyList:["manifest":manifest,"signature":signature],format:.binary,options:0) {
                    try? data.write(to:cache,options:.atomic)
                }
            }
            return "Updated tested IPA list to revision \(currentRevision)."
        } catch {
            return "Using cached or bundled tested IPAs; refresh failed: "+error.localizedDescription
        }
    }
}

nonisolated private final class TestedRegistryDownload:NSObject,URLSessionDataDelegate {
    let maximum:Int
    let finished=DispatchSemaphore(value:0)
    var bytes=Data()
    var failure:Error?
    init(_ maximum:Int) {self.maximum=maximum}
    static func allowed(_ url:URL)->Bool {
        url.scheme=="https" && url.host=="raw.githubusercontent.com" && url.user==nil && url.password==nil && url.port==nil && url.absoluteString.hasPrefix(TestedIPARegistry.base)
    }
    static func get(_ url:URL,_ maximum:Int)throws->Data {
        guard allowed(url) else {throw NSError(domain:"TestedIPAs",code:7)}
        let delegate=TestedRegistryDownload(maximum)
        let configuration=URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest=6;configuration.timeoutIntervalForResource=10
        configuration.urlCache=nil;configuration.httpCookieStorage=nil
        let queue=OperationQueue();queue.maxConcurrentOperationCount=1
        let session=URLSession(configuration:configuration,delegate:delegate,delegateQueue:queue)
        defer{session.invalidateAndCancel()}
        var request=URLRequest(url:url);request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("no-cache",forHTTPHeaderField:"Cache-Control")
        let task=session.dataTask(with:request);task.resume()
        guard delegate.finished.wait(timeout:.now()+12) == .success else {task.cancel();throw NSError(domain:NSURLErrorDomain,code:NSURLErrorTimedOut)}
        if let failure=delegate.failure {throw failure}
        return delegate.bytes
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void) {
        completionHandler(request.url.map(Self.allowed)==true ? request:nil)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,completionHandler:@escaping(URLSession.ResponseDisposition)->Void) {
        guard let response=response as? HTTPURLResponse,response.statusCode==200,
              response.url.map(Self.allowed)==true,response.expectedContentLength<=maximum else {
            failure=NSError(domain:"TestedIPAs",code:8);completionHandler(.cancel);return
        }
        completionHandler(.allow)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data) {
        guard data.count<=maximum-bytes.count else {failure=NSError(domain:"TestedIPAs",code:9);dataTask.cancel();return}
        bytes.append(data)
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        failure=failure ?? error;finished.signal()
    }
}
