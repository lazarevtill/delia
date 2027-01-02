// The Mac model sets of one manifest (docs/specs/models.md R4 and R6): the size-only installed check, and verified
// installation of a whole set with one event once every file is in place.
import Foundation
import CryptoKit
import Darwin
/// The rows of one manifest, validated together before any directory is created.
public actor ModelCatalog {
    /// Emitted once per completed `verifyAndInstall`, with `sequence` increasing by one each time.
    public enum Event:Sendable {case installed(set:String,fingerprint:String,sequence:Int)}
    private let rows:[DownloadRow],downloader:ModelDownloader,root:URL
    private var jobs:[String:Task<Void,Error>]=[:],sequence=0
    private let onInstalled:@Sendable(Event)async->Void
    public init(json:Data,root:URL,downloader:ModelDownloader,installed:@escaping @Sendable(Event)async->Void) throws {
        guard let rows=try? JSONDecoder().decode([DownloadRow].self,from:json) else {throw ModelDownloadError.manifest}
        try validateDownloadRows(rows);self.rows=rows
        self.root=root;self.downloader=downloader;self.onInstalled=installed
    }
    /// The rows whose name's first part is exactly `set`, in manifest order.
    public func files(of set:String)->[DownloadRow] {rows.filter{$0.name.split(separator:"/",maxSplits:1).first.map(String.init)==set}}
    /// R6: the set is nonempty and every file is a regular file, under real folders, of its manifest size. A missing
    /// file means false; a path that cannot be inspected throws `path`.
    public func installed(set:String) throws -> Bool {
        let selected=files(of:set);guard !selected.isEmpty else {return false}
        for row in selected {
            var path=root
            let components=row.name.split(separator:"/")
            for (index,component) in components.enumerated() {
                path.appendPathComponent(String(component))
                var info=stat()
                guard lstat(path.path,&info)==0 else {if errno==ENOENT {return false};throw ModelDownloadError.path}
                let last=index==components.count-1
                guard info.st_mode & S_IFMT==(last ? S_IFREG : S_IFDIR) else {return false}
                if last && info.st_size != off_t(row.size) {return false}
            }
        }
        return true // A cheap presence hint only; first load follows verifyAndInstall's full hashes.
    }
    /// Verifies every file of `set`, fetching or repairing those that fail, and reports bytes done of the set's total,
    /// counting files already verified. A second call while one runs joins it; only the first emits the event.
    public func verifyAndInstall(set:String,progress:@escaping @Sendable(Int,Int)async->Void) async throws {
        // A stop can reach this actor before its queued request. Do not start a fresh, uncancelled transfer.
        try Task.checkCancellation()
        if let existing=jobs[set] {try await existing.value;if existing.isCancelled {throw CancellationError()};return}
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
        do {try await job.value} catch {jobs[set]=nil;throw error}
        jobs[set]=nil
        // A cancel that lands after the last file, even in its final progress report, still emits nothing.
        guard !job.isCancelled else {throw CancellationError()}
        sequence+=1;let canonical=selected.sorted{$0.name<$1.name}.map{$0.name+":"+$0.sha256}.joined(separator:"\n")
        let fingerprint=SHA256.hash(data:Data(canonical.utf8)).map{String(format:"%02x",$0)}.joined()
        await onInstalled(.installed(set:set,fingerprint:fingerprint,sequence:sequence))
    }
    /// Cancels the installation of `set` and its current transfer; no event follows.
    public func cancel(set:String) async {
        jobs[set]?.cancel()
        for row in files(of:set) {await downloader.cancel(row.name)}
    }
}

extension ModelCatalog {
    public enum DownloadState: Sendable { case absent, partial, installed }

    /// A size hint for Settings, including a stopped set's resumable bytes. A completed set still needs a
    /// separate saved choice and full verification before it can be used.
    public func downloadState(set: String) throws -> DownloadState {
        let selected = files(of: set)
        guard !selected.isEmpty else { throw ModelDownloadError.manifest }
        var present = false, complete = true
        for row in selected {
            let state = try inspect(row, remove: false)
            if state != .absent { present = true }
            if state != .installed { complete = false }
        }
        return complete ? .installed : (present ? .partial : .absent)
    }

    /// Only after disabling use and stopping any install. Walk validated manifest names, never a recursive
    /// deletion. Unrecognized files and directories stay in place, including across interrupted removals.
    public func removeDownloads(set: String) throws {
        let selected = files(of: set)
        guard !selected.isEmpty else { throw ModelDownloadError.manifest }
        guard jobs[set] == nil else { throw ModelDownloadError.download }
        for row in selected { _ = try inspect(row, remove: true) }
    }

    private func inspect(_ row: DownloadRow, remove: Bool) throws -> DownloadState {
        let parts = row.name.split(separator: "/").map(String.init)
        guard let name = parts.last else { throw ModelDownloadError.manifest }
        var folder = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if folder < 0, errno == ENOENT { return .absent }
        guard folder >= 0 else { throw ModelDownloadError.path }
        defer { close(folder) }
        for part in parts.dropLast() {
            let next = openat(folder, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            if next < 0, errno == ENOENT { return .absent }
            guard next >= 0 else { throw ModelDownloadError.path }
            close(folder)
            folder = next
        }
        var state = DownloadState.absent
        for file in [name + ".part", name] {
            var info = stat()
            guard fstatat(folder, file, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { continue }
                throw ModelDownloadError.path
            }
            guard info.st_mode & S_IFMT == S_IFREG else { throw ModelDownloadError.path }
            state = file == name && info.st_size == row.size ? .installed : .partial
            if remove, unlinkat(folder, file, 0) != 0, errno != ENOENT { throw ModelDownloadError.path }
        }
        return state
    }
}
