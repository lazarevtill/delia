// Verified, resumable model downloads (docs/specs/models.md R1 to R5): manifest row checks, manual redirects, a
// bounded `.part` resumed with Range, size and SHA-256 checks and an atomic rename into place.
import Foundation
import CryptoKit
import Darwin
/// The only errors DeliaNet reports: a fixed code, never a URL, a path or a server's text.
public enum ModelDownloadError: String, Error { case manifest, path, redirect, response, range, checksum, download, rename }
/// One manifest row of `shared/config/models-mac.json`.
public struct DownloadRow: Codable, Sendable {
    public let name: String, url: URL, sha256: String
    public let size: Int
    public let license: String, origin: String
    public let allowedRedirectHosts: [String]
}
/// `shared/config/net.json` (with its `mac` object) and the rename retries of `shared/config/storage.json`.
public struct DownloadConfig: Sendable {
    public let connectSeconds: Double, readSeconds: Double
    public let redirects: Int, bufferBytes: Int, renameAttempts: Int, renameRetryMs: Int
    public let userAgent: String
    public init(connectSeconds: Double, readSeconds: Double, redirects: Int, bufferBytes: Int,
                renameAttempts: Int, renameRetryMs: Int, userAgent: String) {
        self.connectSeconds=connectSeconds;self.readSeconds=readSeconds;self.redirects=redirects
        self.bufferBytes=bufferBytes;self.renameAttempts=renameAttempts;self.renameRetryMs=renameRetryMs;self.userAgent=userAgent
    }
}
/// R2: `host` is listed, or matches `*.domain` as the domain itself or a host ending in `.domain`.
public func allowedModelHost(_ host: String, _ allowed: [String]) -> Bool {
    let host=host.lowercased()
    return allowed.contains { pattern in
        let p=pattern.lowercased()
        if p.hasPrefix("*.") {let domain=String(p.dropFirst(2));return host==domain || host.hasSuffix("."+domain)}
        return host==p
    }
}
/// R2: where a redirect from `from` to `location` may go, or nil when it is refused.
public func modelRedirect(from: URL, location: String, allowed: [String]) -> URL? {
    let url: URL?
    if location.hasPrefix("/"), !location.hasPrefix("//") {url=URL(string:location,relativeTo:from)?.absoluteURL}
    else if location.lowercased().hasPrefix("https://") {url=URL(string:location)}
    else {return nil}
    guard let url, url.scheme=="https", url.user==nil, url.password==nil, let host=url.host,
          allowedModelHost(host,allowed) else {return nil}
    return url
}
/// R1 and the manifest's name rules for `rows` together: canonical nested paths, commit-pinned https URLs, and no two
/// destinations or staging names that alias after NFC and case folding, or that are a folder of another. Only an update's
/// disk image, which the update server names by its version, is not `pinned` to a commit.
public func validateDownloadRows(_ rows: [DownloadRow], pinned: Bool = true) throws {
    var names: Set<String>=[]
    func folded(_ s:String)->String {s.precomposedStringWithCanonicalMapping.folding(options:.caseInsensitive,locale:Locale(identifier:"en_US_POSIX"))}
    for row in rows {
        let parts=row.name.split(separator:"/",omittingEmptySubsequences:false)
        guard parts.count>=2, !row.name.contains("\\"), !row.name.contains(":"), !row.name.contains("\0"),
              parts.allSatisfy({!$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasSuffix(".") && !$0.hasSuffix(" ")}),
              row.url.scheme=="https", row.url.user==nil, row.url.password==nil,
              !pinned || row.url.path.split(separator:"/").contains(where:{$0.count==40 && $0.allSatisfy{$0.isASCII && $0.isHexDigit}}),
              row.size>0, row.sha256.count==64, row.sha256.allSatisfy({("0"..."9").contains($0) || ("a"..."f").contains($0)}),
              names.insert(folded(row.name)).inserted else {throw ModelDownloadError.manifest}
    }
    let destinations=rows.flatMap{[folded($0.name),folded($0.name+".part")]}.sorted()
    guard Set(destinations).count==destinations.count else {throw ModelDownloadError.manifest}
    let occupied=Set(destinations)
    for child in destinations {
        let components=child.split(separator:"/")
        for length in 1..<components.count where occupied.contains(components.prefix(length).joined(separator:"/")) {
            throw ModelDownloadError.manifest
        }
    }
}
final class RefuseAutomaticRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?)->Void) {completionHandler(nil)}
}
/// Installs single rows under `root`, which the data-folder owner creates; a symlinked root is refused.
public actor ModelDownloader {
    private let root: URL, config: DownloadConfig
    private let move: (@Sendable (URL,URL)throws->Void)?
    private let syncFolder: @Sendable (Int32)->Int32
    private var jobs: [String:Task<Void,Error>]=[:]
    private let testOrigin: URL?,pinned: Bool
    public init(root:URL,config:DownloadConfig,pinned:Bool=true) {
        self.root=root;self.config=config;self.pinned=pinned;testOrigin=nil
        move=nil;syncFolder={fsync($0)}
    }
    // Test-target-only seam: no product caller can enable HTTP or replace a destination. Requests go to `testOrigin`
    // plus the last path part of the https URL being fetched; redirects are still checked against the https URL.
    init(root:URL,config:DownloadConfig,pinned:Bool=true,testOrigin:URL,move:(@Sendable(URL,URL)throws->Void)?=nil,
         syncFolder:@escaping @Sendable(Int32)->Int32={fsync($0)}) {
        self.root=root;self.config=config;self.pinned=pinned;self.testOrigin=testOrigin;self.move=move;self.syncFolder=syncFolder
    }
    /// Verifies or fetches `row`, reporting the bytes of it on disk; a second call for the same row joins the first.
    /// Throws a `ModelDownloadError`, or `CancellationError` after `cancel`.
    public func install(_ row:DownloadRow, progress:@escaping @Sendable(Int) async->Void = {_ in}) async throws {
        // A stop can reach this actor before its queued request. Do not start a fresh, uncancelled transfer.
        try Task.checkCancellation()
        if let job=jobs[row.name] {try await job.value;return}
        let job=Task(priority:.utility) {
            do {try await self.download(row,progress:progress)}
            catch {
                if Task.isCancelled {throw CancellationError()}
                throw error as? ModelDownloadError ?? .download
            }
        }
        jobs[row.name]=job
        defer{jobs[row.name]=nil}
        try await job.value // The installation owner cancels explicitly; one observer cannot cancel other waiters.
    }
    /// Stops the transfer of `name`, keeping the bytes already saved for a later Range request.
    public func cancel(_ name:String) {jobs[name]?.cancel()}
    private final class Destination: @unchecked Sendable {
        let fd:Int32,name:String,target:URL
        var part:String {name+".part"}
        init(root:URL,name:String) throws {
            var dir=Darwin.open(root.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW)
            guard dir>=0 else {throw ModelDownloadError.path}
            do {
                let parts=name.split(separator:"/").map(String.init)
                for item in parts.dropLast() {
                    if mkdirat(dir,item,0o700) != 0 && errno != EEXIST {throw ModelDownloadError.path}
                    let next=openat(dir,item,O_RDONLY|O_DIRECTORY|O_NOFOLLOW)
                    guard next>=0 else {throw ModelDownloadError.path}
                    close(dir);dir=next
                }
                fd=dir;self.name=parts.last!;target=root.appending(path:name)
            } catch {close(dir);throw error}
        }
        deinit {close(fd)}
        func openFile(_ name:String,write:Bool=false) throws -> FileHandle? {
            // O_NONBLOCK: opening a FIFO left in the folder must fail the type check, not wait for a writer.
            let descriptor=openat(fd,name,(write ? O_CREAT|O_RDWR : O_RDONLY)|O_NOFOLLOW|O_NONBLOCK,0o600)
            if descriptor<0 {if !write && errno==ENOENT {return nil};throw ModelDownloadError.path}
            var info=stat()
            guard fstat(descriptor,&info)==0,(info.st_mode & S_IFMT)==S_IFREG else {close(descriptor);throw ModelDownloadError.path}
            return FileHandle(fileDescriptor:descriptor,closeOnDealloc:true)
        }
        func removePart() throws {if unlinkat(fd,part,0) != 0 && errno != ENOENT {throw ModelDownloadError.path}}
    }
    /// R3, R5: the hash runs off the actor and stops between its blocks, so a stop asked while a large file is checked, as a
    /// call's, ends it at once.
    private func verified(_ d:Destination,_ name:String,_ row:DownloadRow) async throws -> Bool {
        guard let file=try d.openFile(name) else {return false};defer{try? file.close()}
        guard try file.seekToEnd()==UInt64(row.size) else {return false}
        try file.seek(toOffset:0)
        let bufferBytes=config.bufferBytes,hashing=Task.detached(priority:.utility) {try sha256Hex(file,bufferBytes:bufferBytes)}
        return try await withTaskCancellationHandler {try await hashing.value} onCancel: {hashing.cancel()}==row.sha256
    }
    private func promote(_ d:Destination) async throws {
        for attempt in 0..<config.renameAttempts {
            do {
                if let move {try move(d.target.appendingPathExtension("part"),d.target)}
                else {guard renameat(d.fd,d.part,d.fd,d.name)==0 else {throw ModelDownloadError.rename}}
                break
            } catch {
                if attempt+1==config.renameAttempts {throw ModelDownloadError.rename}
                try await Task.sleep(for:.milliseconds(config.renameRetryMs))
            }
        }
        // The file is in place either way; a failed folder flush is reported, and the next install finds it verified.
        guard syncFolder(d.fd)==0 else {throw ModelDownloadError.rename}
    }
    private func download(_ row:DownloadRow,progress:@escaping @Sendable(Int) async->Void) async throws {
        try validateDownloadRows([row],pinned:pinned)
        guard config.bufferBytes>0,config.renameAttempts>0,config.connectSeconds>0,config.readSeconds>0,config.connectSeconds.isFinite,config.readSeconds.isFinite,config.redirects>=0,config.renameRetryMs>=0 else {throw ModelDownloadError.manifest}
        let d=try Destination(root:root,name:row.name)
        if try await verified(d,d.name,row) {await progress(row.size);return}
        if try await verified(d,d.part,row) {try await promote(d);await progress(row.size);return}
        guard let file=try d.openFile(d.part,write:true) else {throw ModelDownloadError.path};defer{try? file.close()}
        var offset=Int(try file.seekToEnd())
        if offset>=row.size {try file.truncate(atOffset:0);offset=0}
        let sessionConfig=URLSessionConfiguration.ephemeral
        sessionConfig.urlCache=nil;sessionConfig.httpCookieStorage=nil;sessionConfig.urlCredentialStorage=nil
        sessionConfig.waitsForConnectivity=false;sessionConfig.timeoutIntervalForRequest=config.readSeconds
        let session=URLSession(configuration:sessionConfig,delegate:RefuseAutomaticRedirects(),delegateQueue:nil)
        defer{session.invalidateAndCancel()}
        var current=row.url
        var hops=0
        while true {
            try Task.checkCancellation()
            var request=URLRequest(url:testOrigin.map{$0.appendingPathComponent(current.lastPathComponent)} ?? current)
            request.setValue(config.userAgent,forHTTPHeaderField:"User-Agent")
            request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
            request.setValue("*",forHTTPHeaderField:"Accept-Language") // URLSession would send the user's languages
            if offset>0 {request.setValue("bytes=\(offset)-",forHTTPHeaderField:"Range")}
            let deadline=Task {try await Task.sleep(for:.seconds(config.connectSeconds));session.invalidateAndCancel()}
            let response:(URLSession.AsyncBytes,URLResponse)
            do {response=try await session.bytes(for:request);deadline.cancel()}
            catch {deadline.cancel();throw ModelDownloadError.download}
            guard let http=response.1 as? HTTPURLResponse else {throw ModelDownloadError.response}
            if [301,302,303,307,308].contains(http.statusCode) {
                guard hops<config.redirects,let location=http.value(forHTTPHeaderField:"Location"),
                      let next=modelRedirect(from:current,location:location,allowed:row.allowedRedirectHosts) else {throw ModelDownloadError.redirect}
                hops+=1;current=next;continue
            }
            guard http.value(forHTTPHeaderField:"Content-Encoding").map({$0.lowercased()=="identity"}) ?? true else {throw ModelDownloadError.response}
            if http.statusCode==200 {try file.truncate(atOffset:0);try file.seek(toOffset:0);offset=0}
            else if http.statusCode==206 {
                guard offset>0,request.value(forHTTPHeaderField:"Range") != nil else {throw ModelDownloadError.range}
                let expected="bytes \(offset)-\(row.size-1)/\(row.size)"
                guard http.value(forHTTPHeaderField:"Content-Range")==expected else {throw ModelDownloadError.range}
            } else if http.statusCode==416 {
                try file.truncate(atOffset:0);throw ModelDownloadError.range
            } else {throw ModelDownloadError.response}
            if let n=http.value(forHTTPHeaderField:"Content-Length") {
                guard let n=Int(n),n>=0,n<=row.size-offset else {throw ModelDownloadError.response}
            }
            var buffer=Data();buffer.reserveCapacity(config.bufferBytes)
            do {
                for try await byte in response.0 {
                    guard offset+buffer.count<row.size else {throw ModelDownloadError.checksum}
                    buffer.append(byte)
                    if buffer.count==config.bufferBytes {
                        try Task.checkCancellation();try file.write(contentsOf:buffer);offset+=buffer.count
                        buffer.removeAll(keepingCapacity:true);await progress(offset)
                    }
                }
                if !buffer.isEmpty {try file.write(contentsOf:buffer);offset+=buffer.count}
                try file.synchronize()
                guard offset==row.size else {throw ModelDownloadError.download}
                guard try await verified(d,d.part,row) else {throw ModelDownloadError.checksum}
            } catch ModelDownloadError.checksum {
                try file.close();try d.removePart();throw ModelDownloadError.checksum
            }
            // Do not put this inside a cleanup catch: verified bytes survive a failed rename.
            try await promote(d);await progress(row.size);return
        }
    }
}
/// The SHA-256 of the rest of `file`, read `bufferBytes` at a time; a cancel between two blocks throws. Each block is
/// autoreleased: its own pool frees it once hashed, as a Swift concurrency thread drains only when it runs out of work.
func sha256Hex(_ file:FileHandle,bufferBytes:Int) throws->String {
    var hash=SHA256()
    while try autoreleasepool(invoking:{
        try Task.checkCancellation()
        guard let data=try file.read(upToCount:bufferBytes),!data.isEmpty else {return false}
        hash.update(data:data);return true
    }) {}
    return hash.finalize().map{String(format:"%02x",$0)}.joined()
}
