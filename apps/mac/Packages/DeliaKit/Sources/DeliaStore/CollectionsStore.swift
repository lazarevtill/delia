// Spec: docs/specs/collections.md
// The user's collections, `collections.json` in the data folder (R1, R3): read and changed on this actor, one change at a
// time, each checked and saved whole before it returns; a file a newer version wrote is never written over.

import DeliaCore
import Foundation

/// What a read of the collections found (R1): them, none for no file or one set aside, or a file a newer version wrote.
public enum CollectionsRead: Sendable, Equatable { case collections(Collections), newer }

public actor CollectionsStore {
    private let url: URL
    private let limits: CollectionLimits
    private let atomicWrite: @Sendable (Data, URL) throws -> Void
    /// `atomicWrite` lets a test fail a save; the default is the production write.
    public init(dir: DataDir, limits: CollectionLimits, atomicWrite: @escaping @Sendable (Data, URL) throws -> Void = { try writeAtomic($0, to: $1) }) {
        url = dir.root.appending(path: "collections.json"); self.limits = limits; self.atomicWrite = atomicWrite
    }
    /// R1: no file is no collections; one this version cannot read is renamed to `collections.json.bad` and is none; one a
    /// newer version wrote is left as it is. One that cannot be read or set aside throws `unreadable`, so no change ever writes
    /// over it.
    public func read() throws -> CollectionsRead {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return .collections(Collections()) }
        catch { throw CollectionError.unreadable }
        if let version = Collections.version(data), version > Collections.version { return .newer }
        if let collections = Collections.parse(data, limits: limits) { return .collections(collections) }
        guard Darwin.rename(url.path, url.path + ".bad") == 0 else { throw CollectionError.unreadable }
        return .collections(Collections())
    }
    /// R1, R2, R5: the collections after `change`, saved whole; refused as `CollectionError` says, `newer` for a file a newer
    /// version wrote.
    public func change(_ change: CollectionChange) throws -> Collections {
        guard case .collections(let before) = try read() else { throw CollectionError.newer }
        let after = try before.changed(change, limits: limits)
        guard after.valid(limits) else { throw CollectionError.missing } // a note id that is not digits, which no page sends
        try atomicWrite(after.encoded(), url)
        return after
    }
    /// R3: note `id`, which became ready, goes to the first collection with a rule its title and people match, or to none,
    /// in one turn with its save; nil when nothing is recorded: no collections, a newer version's file, or a note already
    /// sorted or moved.
    public func sort(note id: String, title: String, people: [String]) throws -> Collections? {
        guard case .collections(let before) = try read(), !before.collections.isEmpty, before.notes[id] == nil else { return nil }
        let into = sortInto(before.collections.map { ($0.id, $0.rules) }, title: title, people: people)
        return try change(.sorted(note: id, collection: into))
    }
}
