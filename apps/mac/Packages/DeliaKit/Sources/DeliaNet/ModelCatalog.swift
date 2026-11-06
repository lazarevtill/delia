// The Mac model sets of one manifest (docs/specs/models.md R4 and R6): the size-only installed check, and verified
// installation of a whole set with one event once every file is in place.
import Foundation
import CryptoKit
/// The rows of one manifest, validated together before any directory is created.
public actor ModelCatalog {
    /// Emitted once per completed `verifyAndInstall`, with `sequence` increasing by one each time.
    public enum Event:Sendable {case installed(set:String,fingerprint:String,sequence:Int)}
    private let rows:[DownloadRow],downloader:ModelDownloader,root:URL
    private var jobs:[String:Task<Void,Error>]=[:],sequence=0
    private let onInstalled:@Sendable(Event)async->Void
    public init(json:Data,root:URL,downloader:ModelDownloader,installed:@escaping @Sendable(Event)async->Void) throws {
        rows=try JSONDecoder().decode([DownloadRow].self,from:json);try validateDownloadRows(rows)
        self.root=root;self.downloader=downloader;self.onInstalled=installed
    }
    /// The rows whose name's first part is exactly `set`, in manifest order.
    public func files(of set:String)->[DownloadRow] {rows.filter{$0.name.split(separator:"/",maxSplits:1).first.map(String.init)==set}}
    /// R6: the set is nonempty and every file is a regular file, under real folders, of its manifest size.
    public func installed(set:String) throws -> Bool {
        let selected=files(of:set);guard !selected.isEmpty else {return false}
        for row in selected {
            var path=root
            let components=row.name.split(separator:"/")
            for (index,component) in components.enumerated() {
                path.appendPathComponent(String(component))
                guard let attributes=try? FileManager.default.attributesOfItem(atPath:path.path) else {return false}
                let last=index==components.count-1
                guard attributes[.type] as? FileAttributeType == (last ? .typeRegular : .typeDirectory) else {return false}
                if last && (attributes[.size] as? NSNumber)?.intValue != row.size {return false}
            }
        }
        return true // A cheap presence hint only; first load follows verifyAndInstall's full hashes.
    }
    /// Verifies every file of `set`, fetching or repairing those that fail, and reports bytes done of the set's total,
    /// counting files already verified. A second call while one runs joins it; only the first emits the event.
    public func verifyAndInstall(set:String,progress:@escaping @Sendable(Int,Int)async->Void) async throws {
        if let existing=jobs[set] {try await existing.value;return}
        let selected=files(of:set);guard !selected.isEmpty else {throw ModelDownloadError.manifest}
        let total=try selected.reduce(0) {value,row in
            let (sum,overflow)=value.addingReportingOverflow(row.size)
            guard !overflow else {throw ModelDownloadError.manifest};return sum
        }
        let downloader=downloader
        let job=Task(priority:.utility) {
            var done=0
            for row in selected {
                try Task.checkCancellation();let base=done
                try await downloader.install(row,progress:{await progress(base+$0,total)})
                done+=row.size
            }
        }
        jobs[set]=job
        do {try await job.value;jobs[set]=nil;sequence+=1;let canonical=selected.sorted{$0.name<$1.name}.map{$0.name+":"+$0.sha256}.joined(separator:"\n")
            let fingerprint=SHA256.hash(data:Data(canonical.utf8)).map{String(format:"%02x",$0)}.joined()
            await onInstalled(.installed(set:set,fingerprint:fingerprint,sequence:sequence))}
        catch {jobs[set]=nil;throw error}
    }
    /// Cancels the installation of `set` and its current transfer; no event follows.
    public func cancel(set:String) async {
        jobs[set]?.cancel()
        for row in files(of:set) {await downloader.cancel(row.name)}
    }
}
