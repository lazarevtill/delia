// Spec: docs/specs/summary.md
// The user's own summary templates, `templates.json` in the data folder (R19): read and changed on this actor, one change
// at a time, each checked and saved whole before it returns; a file a newer version wrote is never written over.

import DeliaCore
import Foundation

/// What a read of the templates found (R19): them, none for no file or one set aside, or a file a newer version wrote.
public enum TemplatesRead: Sendable, Equatable { case templates(Templates), newer }

public actor TemplatesStore {
    private let url: URL
    private let limits: TemplateLimits
    private let atomicWrite: @Sendable (Data, URL) throws -> Void
    /// `atomicWrite` lets a test fail a save; the default is the production write.
    public init(dir: DataDir, limits: TemplateLimits, atomicWrite: @escaping @Sendable (Data, URL) throws -> Void = { try writeAtomic($0, to: $1) }) {
        url = dir.root.appending(path: "templates.json"); self.limits = limits; self.atomicWrite = atomicWrite
    }
    /// R19: no file is no templates; one this version cannot read is renamed to `templates.json.bad` and is none; one a newer
    /// version wrote is left as it is. One that cannot be read or set aside throws `unreadable`, so no change writes over it.
    public func read() throws -> TemplatesRead {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return .templates(Templates()) }
        catch { throw TemplateError.unreadable }
        if let version = Templates.version(data), version > Templates.version { return .newer }
        if let templates = Templates.parse(data, limits: limits) { return .templates(templates) }
        guard Darwin.rename(url.path, url.path + ".bad") == 0 else { throw TemplateError.unreadable }
        return .templates(Templates())
    }
    /// R19: the templates after `change`, saved whole; refused as `TemplateError` says, `newer` for a file a newer version
    /// wrote.
    public func change(_ change: TemplateChange) throws -> Templates {
        guard case .templates(let before) = try read() else { throw TemplateError.newer }
        let after = try before.changed(change, limits: limits)
        try atomicWrite(after.encoded(), url)
        return after
    }
}
