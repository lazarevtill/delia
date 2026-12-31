// Spec: docs/specs/collections.md
// The user's collections, `collections.json` in the data folder (R1, R2): read, checked and changed here, written whole by
// the store; and the collection a note that becomes ready goes to (R3).

import Foundation

/// R2: a rule: its kind, `title` or `person`, and its words.
public struct CollectionRule: Codable, Sendable, Equatable {
    public var kind: String
    public var text: String
    public init(kind: String, text: String) { self.kind = kind; self.text = text }
    private enum CodingKeys: String, CodingKey { case kind, text }
    public init(from decoder: any Decoder) throws {
        try requireKnownKeys(decoder, ["kind", "text"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind); text = try c.decode(String.self, forKey: .text)
    }

    /// R3: whether a note with `title` and `people` matches the rule, ignoring case and `ё`/`е` as search does: a title that
    /// holds the words, one of the people whose name or address is the words, or, for words that start with `@`, a person's
    /// address whose domain is that domain or one under it. Names and domains are compared byte for byte once folded, as
    /// Windows compares them, so a composed and a decomposed accent are two.
    public func matches(title: String, people: [String]) -> Bool {
        let bytes = { (text: String) in Array(Search.fold(text).utf8) }
        switch kind {
        case "title": return Search.offset(of: Search.fold(text), in: Search.fold(title)) != nil
        case "person" where text.unicodeScalars.first == "@":
            let domain = bytes(String(String.UnicodeScalarView(text.unicodeScalars.dropFirst())))
            return people.contains { person in
                let folded = bytes(person)
                guard let at = folded.lastIndex(of: UInt8(ascii: "@")) else { return false }
                let host = folded[(at + 1)...]
                return host.elementsEqual(domain) || host.reversed().starts(with: ([UInt8(ascii: ".")] + domain).reversed())
            }
        case "person": let words = bytes(text); return people.contains { bytes($0) == words }
        default: return false
        }
    }
}

/// R1: one of the user's collections.
public struct NoteCollection: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    /// R4: the summary template its notes start at, or none.
    public var template: String?
    public var rules: [CollectionRule]
    public init(id: String, name: String, template: String? = nil, rules: [CollectionRule] = []) {
        self.id = id; self.name = name; self.template = template; self.rules = rules
    }
    private enum CodingKeys: String, CodingKey { case id, name, template, rules }
    public init(from decoder: any Decoder) throws {
        try requireKnownKeys(decoder, ["id", "name", "template", "rules"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id); name = try c.decode(String.self, forKey: .name)
        template = try c.decodeIfPresent(String.self, forKey: .template); rules = try c.decode([CollectionRule].self, forKey: .rules)
    }
    // A collection without a template is written with `"template": null`.
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(name, forKey: .name); try c.encode(template, forKey: .template)
        try c.encode(rules, forKey: .rules)
    }
}

/// `shared/config/collections.json`.
public struct CollectionLimits: Codable, Sendable, Equatable {
    public var maxCollections: Int, maxNameChars: Int, maxRules: Int, maxRuleChars: Int
    public init(maxCollections: Int, maxNameChars: Int, maxRules: Int, maxRuleChars: Int) {
        self.maxCollections = maxCollections; self.maxNameChars = maxNameChars; self.maxRules = maxRules; self.maxRuleChars = maxRuleChars
    }
}

/// R1 to R3, R5: a change the user, or a note that becomes ready, makes.
public enum CollectionChange: Sendable, Equatable {
    case add(name: String)
    case rename(id: String, name: String)
    case delete(id: String)
    case template(id: String, template: String?)
    case rules(id: String, rules: [CollectionRule])
    /// R5: the user puts a note in a collection, or in none.
    case move(note: String, collection: String?)
    /// R5: one click moves the entire selection in a single save.
    case moveMany(notes: [String], collection: String?)
    /// R3: a note that became ready, sorted once: a note already sorted or moved stays where it is.
    case sorted(note: String, collection: String?)
}

/// R1, R2: why a change is refused; `noId` when `next` is the largest whole number, so no new id is left, `newer` for a file
/// a newer version wrote, which is left as it is, and `unreadable` for one that cannot be read or set aside, kept as it is.
public enum CollectionError: String, Error, Equatable {
    case name, nameLong = "name-long", nameTaken = "name-taken", full, rule, ruleLong = "rule-long", rules, missing, noId = "no-id", newer
    case unreadable
}

/// R1: what the file holds; no file is no collections, with `next` 1. `notes` holds each note sorted or moved: its
/// collection, or none for a note the rules or the user left out of every one.
public struct Collections: Codable, Sendable, Equatable {
    public var next = 1
    public var collections: [NoteCollection] = []
    public var notes: [String: String?] = [:]
    public init() {}
    private enum CodingKeys: String, CodingKey { case next, collections, notes }
    public init(from decoder: any Decoder) throws {
        try requireKnownKeys(decoder, ["next", "collections", "notes", "version"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        next = try c.decode(Int.self, forKey: .next); collections = try c.decode([NoteCollection].self, forKey: .collections)
        notes = try c.decode([String: String?].self, forKey: .notes)
    }

    /// The version this app writes and reads (R1).
    public static let version = 1

    /// R1: the collections as this version reads them; nil when the file is not valid.
    public static func parse(_ data: Data, limits: CollectionLimits) -> Collections? {
        struct Versioned: Decodable { let version: Int }
        guard let version = try? JSONDecoder().decode(Versioned.self, from: data).version, version == Self.version,
              let file = try? JSONDecoder().decode(Collections.self, from: data), file.valid(limits) else { return nil }
        return file
    }
    /// R1: the file's version, when it is a JSON object with a whole-number `version`, so a newer one is left as it is.
    public static func version(_ data: Data) -> Int? { Marks.version(data) }

    /// R1: indented JSON with a final newline, the version first among its keys as sorted.
    public func encoded() -> Data {
        struct File: Encodable {
            let version: Int, next: Int, collections: [NoteCollection], notes: [String: String?]
            // `notes` keeps a note in none as `null`.
            func encode(to encoder: any Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(version, forKey: .version); try c.encode(next, forKey: .next); try c.encode(collections, forKey: .collections)
                try c.encode(notes, forKey: .notes)
            }
            private enum CodingKeys: String, CodingKey { case version, next, collections, notes }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // A `File` always encodes.
        return (try! encoder.encode(File(version: Self.version, next: next, collections: collections, notes: notes))) + Data("\n".utf8)
    }

    /// R1: `next` at least 1, at most `maxCollections`, ids `collection-<k>` with 1 ≤ k < next and no leading zero, no id
    /// twice, no name twice ignoring case, names and rules' words within their limits with no white space at either end,
    /// rules of a known kind and at most `maxRules` a collection, a template that is not blank, and each note an id of digits
    /// whose collection is one of them or none.
    public func valid(_ limits: CollectionLimits) -> Bool {
        var ids = Set<String>(), names = Set<String>()
        return next >= 1 && collections.count <= limits.maxCollections
            && collections.allSatisfy { c in
                number(c.id).map { $0 < next } == true && ids.insert(c.id).inserted && names.insert(folded(c.name)).inserted
                    && textOK(c.name, limits.maxNameChars) && (c.template.map { !trimmed($0).isEmpty } ?? true)
                    && c.rules.count <= limits.maxRules && c.rules.allSatisfy { ruleOK($0, limits) }
            }
            && notes.allSatisfy { note, collection in
                validNoteID(note) && (collection.map { ids.contains($0) } ?? true)
            }
    }

    /// R1 to R3, R5: the collections after `change`, or why it is refused; what the user typed is trimmed first.
    public func changed(_ change: CollectionChange, limits: CollectionLimits) throws(CollectionError) -> Collections {
        var after = self
        switch change {
        case .add(let name):
            guard collections.count < limits.maxCollections else { throw .full }
            let (following, overflow) = next.addingReportingOverflow(1)
            guard !overflow else { throw .noId }
            after.collections.append(NoteCollection(id: "collection-" + String(next), name: try checkedName(nil, name, limits)))
            after.next = following
        case .rename(let id, let name):
            let at = try position(id)
            after.collections[at].name = try checkedName(id, name, limits)
        case .delete(let id):
            after.collections.remove(at: try position(id))
            // Its notes stay, in no collection.
            for (note, collection) in after.notes where collection == id { after.notes[note] = .some(nil) }
        case .template(let id, let template):
            let at = try position(id)
            after.collections[at].template = template.map(trimmed).flatMap { $0.isEmpty ? nil : $0 }
        case .rules(let id, let rules):
            let at = try position(id)
            guard rules.count <= limits.maxRules else { throw .rules }
            after.collections[at].rules = try rules.map { rule throws(CollectionError) in
                let text = trimmed(rule.text)
                guard ["title", "person"].contains(rule.kind), !text.isEmpty else { throw .rule }
                guard text.unicodeScalars.count <= limits.maxRuleChars else { throw .ruleLong }
                return CollectionRule(kind: rule.kind, text: text)
            }
        case .move(let note, let collection):
            return try changed(.moveMany(notes: [note], collection: collection), limits: limits)
        case .moveMany(let notes, let collection):
            guard !notes.isEmpty, notes.allSatisfy(validNoteID) else { throw .missing }
            if let collection { _ = try position(collection) }
            for note in notes { after.notes[note] = .some(collection) }
        case .sorted(let note, let collection):
            if let collection { _ = try position(collection) }
            if after.notes[note] == nil { after.notes[note] = .some(collection) }
        }
        return after
    }

    /// R5: the collection of note `id`, when it is in one that is there.
    public func of(_ note: String) -> NoteCollection? {
        guard let id = notes[note] ?? nil else { return nil }
        return collections.first { $0.id == id }
    }

    private func position(_ id: String) throws(CollectionError) -> Int {
        guard let at = collections.firstIndex(where: { $0.id == id }) else { throw .missing }
        return at
    }
    /// A name, trimmed, as the collection `id` (none for a new one) may take it.
    private func checkedName(_ id: String?, _ name: String, _ limits: CollectionLimits) throws(CollectionError) -> String {
        let name = trimmed(name)
        guard !name.isEmpty else { throw .name }
        guard name.unicodeScalars.count <= limits.maxNameChars else { throw .nameLong }
        guard !collections.contains(where: { $0.id != id && folded($0.name) == folded(name) }) else { throw .nameTaken }
        return name
    }
}

/// R3: the id of the first of `collections`, each its id and rules in the user's order, with a rule the note matches.
public func sortInto(_ collections: [(id: String, rules: [CollectionRule])], title: String, people: [String]) -> String? {
    collections.first { $0.rules.contains { $0.matches(title: title, people: people) } }?.id
}

private func validNoteID(_ note: String) -> Bool { !note.isEmpty && note.utf8.allSatisfy { (48...57).contains($0) } }

/// `k` of an id `collection-<k>`: a whole number of at least 1 written without leading zeros.
private func number(_ id: String) -> Int? {
    guard id.hasPrefix("collection-") else { return nil }
    let digits = id.dropFirst("collection-".count)
    guard let first = digits.utf8.first, first != 48, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
    return Int(digits)
}
/// A name as R1 compares it: trimmed, ignoring case.
private func folded(_ name: String) -> String { trimmed(name).lowercased() }
/// Trimmed of Unicode white space only, as Windows' `trim`: Foundation's set also takes a zero-width space, which would change
/// whom a person's rule matches.
private func trimmed(_ text: String) -> String { whiteSpaceTrimmed(text) }
private func textOK(_ text: String, _ maxChars: Int) -> Bool {
    !text.isEmpty && trimmed(text).unicodeScalars.count == text.unicodeScalars.count && text.unicodeScalars.count <= maxChars
}
private func ruleOK(_ rule: CollectionRule, _ limits: CollectionLimits) -> Bool {
    ["title", "person"].contains(rule.kind) && textOK(rule.text, limits.maxRuleChars)
}
