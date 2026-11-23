// Spec: docs/specs/summary.md
// A note's summary file, `notes/<id>/summary.json` (R10, R11), and the user's own templates, `templates.json` in the data
// folder (R19), read and checked here, written whole by the stores; and where a note's template picker starts (R20,
// collections R4).

import Foundation

/// R10: a saved answer: the summary, with the template it was written with, or a follow-up's, with none.
public struct SummaryAnswer: Sendable, Equatable, Decodable {
    public var text: String, template: String?, preset: String, model: String, createdMs: Int64
    public init(text: String, template: String?, preset: String, model: String, createdMs: Int64) {
        self.text = text; self.template = template; self.preset = preset; self.model = model; self.createdMs = createdMs
    }
    private enum CodingKeys: String, CodingKey { case text, template, preset, model, createdMs }
    // A key this version does not know, and a template that is null, make the file one it cannot read, as on Windows.
    public init(from decoder: any Decoder) throws {
        try requireKnownKeys(decoder, ["text", "template", "preset", "model", "createdMs"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text); preset = try c.decode(String.self, forKey: .preset)
        model = try c.decode(String.self, forKey: .model); createdMs = try c.decode(Int64.self, forKey: .createdMs)
        template = c.contains(.template) ? try c.decode(String.self, forKey: .template) : nil
    }
}

/// R10: what the file holds: the summary, and the latest answer of each follow-up by its id.
public struct SummaryFile: Sendable, Equatable {
    public var summary: SummaryAnswer?
    public var followUps: [String: SummaryAnswer]
    public init(summary: SummaryAnswer? = nil, followUps: [String: SummaryAnswer] = [:]) { self.summary = summary; self.followUps = followUps }

    /// R11: the newest version this app reads and writes.
    public static let newest = 2

    /// R10, R11: the file as this version reads it; nil when it is not valid.
    public static func parse(_ data: Data) -> SummaryFile? {
        struct OnDisk: Decodable {
            let version: Int, summary: SummaryAnswer?, followUps: [String: SummaryAnswer]
            init(from decoder: any Decoder) throws {
                try requireKnownKeys(decoder, ["version", "summary", "followUps"])
                let c = try decoder.container(keyedBy: CodingKeys.self)
                version = try c.decode(Int.self, forKey: .version); summary = try c.decodeIfPresent(SummaryAnswer.self, forKey: .summary)
                followUps = try c.decode([String: SummaryAnswer].self, forKey: .followUps)
            }
            private enum CodingKeys: String, CodingKey { case version, summary, followUps }
        }
        guard let disk = try? JSONDecoder().decode(OnDisk.self, from: data) else { return nil }
        let file = SummaryFile(summary: disk.summary, followUps: disk.followUps)
        return file.valid && disk.version == file.version ? file : nil
    }
    /// R11: the file's version, when it is a JSON object with a whole-number `version`, so a newer one is left as it is.
    public static func version(_ data: Data) -> Int? { Marks.version(data) }

    /// R10: indented JSON with a final newline, its keys in the order Windows writes them, so a valid file reads and writes
    /// back byte for byte; nil for a file R10 refuses.
    public func encoded() -> Data? {
        guard valid else { return nil }
        let string = jsonString
        func answer(_ a: SummaryAnswer, _ indent: String) -> String {
            let fields = [("text", string(a.text))] + (a.template.map { [("template", string($0))] } ?? [])
                + [("preset", string(a.preset)), ("model", string(a.model)), ("createdMs", String(a.createdMs))]
            return "{\n" + fields.map { indent + "  \"" + $0.0 + "\": " + $0.1 }.joined(separator: ",\n") + "\n" + indent + "}"
        }
        let followUps = self.followUps.isEmpty ? "{}" : "{\n" + self.followUps.keys.sorted().map { id in
            "    " + string(id) + ": " + answer(self.followUps[id]!, "    ")
        }.joined(separator: ",\n") + "\n  }"
        let text = "{\n  \"version\": \(version),\n  \"summary\": " + (summary.map { answer($0, "  ") } ?? "null")
            + ",\n  \"followUps\": " + followUps + "\n}\n"
        return Data(text.utf8)
    }

    /// R10: 2 when an id anywhere in the file holds a digit, as the user's own templates' ids do, else 1.
    var version: Int {
        let ids = [summary?.template, summary?.preset].compactMap { $0 } + followUps.flatMap { [$0.key, $0.value.preset] }
        return ids.contains { $0.unicodeScalars.contains { ("0"..."9").contains($0) } } ? 2 : 1
    }
    /// R10: every text holds more than white space, every id is lower-case letters, digits and hyphens, no time is
    /// negative, the summary names its template and no follow-up names one.
    var valid: Bool {
        let id = { (s: String) in !s.isEmpty && s.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" } }
        let answer = { (a: SummaryAnswer) in !whiteSpaceTrimmed(a.text).isEmpty && id(a.preset) && a.createdMs >= 0 }
        return (summary.map { answer($0) && $0.template.map(id) == true } ?? true)
            && followUps.allSatisfy { id($0.key) && answer($0.value) && $0.value.template == nil }
    }
}

/// A JSON string as Windows writes one: non-ASCII and `/` as they are, a control character escaped.
func jsonString(_ text: String) -> String {
    let encoder = JSONEncoder(); encoder.outputFormatting = .withoutEscapingSlashes
    return String(decoding: try! encoder.encode(text), as: UTF8.self) // a String always encodes
}

/// `customTemplates` of `shared/config/summary.json` (R19).
public struct TemplateLimits: Sendable, Equatable, Codable {
    public var maxTemplates: Int, maxNameChars: Int, maxInstructionsChars: Int
    public init(maxTemplates: Int, maxNameChars: Int, maxInstructionsChars: Int) {
        self.maxTemplates = maxTemplates; self.maxNameChars = maxNameChars; self.maxInstructionsChars = maxInstructionsChars
    }
}

/// R19: one of the user's templates.
public struct UserTemplate: Sendable, Equatable, Codable {
    public var id: String, name: String, instructions: String
    public init(id: String, name: String, instructions: String) { self.id = id; self.name = name; self.instructions = instructions }
    private enum CodingKeys: String, CodingKey { case id, name, instructions }
    public init(from decoder: any Decoder) throws {
        try requireKnownKeys(decoder, ["id", "name", "instructions"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id); name = try c.decode(String.self, forKey: .name)
        instructions = try c.decode(String.self, forKey: .instructions)
    }
}

/// R19: a change the user makes.
public enum TemplateChange: Sendable, Equatable {
    case add(name: String, instructions: String)
    case edit(id: String, name: String, instructions: String)
    case delete(id: String)
}

/// R19: why a change is refused, in the fixture's words; `noId` when `next` is the largest whole number, so no new id is
/// left, `newer` for a file a newer version wrote, left as it is, and `unreadable` for one that cannot be read or set aside,
/// kept as it is.
public enum TemplateError: String, Error, Sendable {
    case name, nameLong = "name-long", nameTaken = "name-taken", instructions, instructionsLong = "instructions-long", full, missing, noId = "no-id"
    case newer, unreadable
}

/// R19: the user's templates; no file is none, with `next` 1.
public struct Templates: Sendable, Equatable, Decodable {
    public var next: Int, templates: [UserTemplate]
    public init(next: Int = 1, templates: [UserTemplate] = []) { self.next = next; self.templates = templates }
    private enum CodingKeys: String, CodingKey { case next, templates }
    public init(from decoder: any Decoder) throws {
        try requireKnownKeys(decoder, ["version", "next", "templates"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        next = try c.decode(Int.self, forKey: .next); templates = try c.decode([UserTemplate].self, forKey: .templates)
    }

    /// The version this app writes and reads (R19).
    public static let version = 1

    /// R19: the templates as this version reads them; nil when the file is not valid.
    public static func parse(_ data: Data, limits: TemplateLimits) -> Templates? {
        guard version(data) == Self.version, let file = try? JSONDecoder().decode(Templates.self, from: data), file.valid(limits) else { return nil }
        return file
    }
    /// R19: the file's version, when it is a JSON object with a whole-number `version`, so a newer one is left as it is.
    public static func version(_ data: Data) -> Int? { Marks.version(data) }

    /// R19: indented JSON with a final newline.
    public func encoded() -> Data {
        struct File: Encodable { let version: Int, next: Int, templates: [UserTemplate] }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // A `File` always encodes.
        return (try! encoder.encode(File(version: Self.version, next: next, templates: templates))) + Data("\n".utf8)
    }

    /// R19: `next` at least 1, at most `maxTemplates`, ids `custom-<k>` with 1 ≤ k < next and no leading zero, no id twice,
    /// no name twice ignoring case, and every name and instructions within its limit with no white space at either end.
    public func valid(_ limits: TemplateLimits) -> Bool {
        var ids = Set<String>(), names = Set<String>()
        return next >= 1 && templates.count <= limits.maxTemplates && templates.allSatisfy { t in
            number(t.id).map { $0 < next } == true && ids.insert(t.id).inserted && names.insert(folded(t.name)).inserted
                && textOK(t.name, limits.maxNameChars) && textOK(t.instructions, limits.maxInstructionsChars)
        }
    }

    /// R19: the templates after `change`, or why it is refused; what the user typed is trimmed first. Add takes the id
    /// `custom-<next>`, so an id is never given twice, also after a delete.
    public func changed(_ change: TemplateChange, limits: TemplateLimits) throws(TemplateError) -> Templates {
        var after = self
        switch change {
        case .add(let name, let instructions):
            guard templates.count < limits.maxTemplates else { throw .full }
            let (following, overflow) = next.addingReportingOverflow(1)
            guard !overflow else { throw .noId }
            let (name, instructions) = try checked(nil, name, instructions, limits)
            after.templates.append(UserTemplate(id: "custom-" + String(next), name: name, instructions: instructions))
            after.next = following
        case .edit(let id, let name, let instructions):
            let at = try position(id)
            let (name, instructions) = try checked(id, name, instructions, limits)
            after.templates[at] = UserTemplate(id: id, name: name, instructions: instructions)
        case .delete(let id):
            after.templates.remove(at: try position(id))
        }
        return after
    }

    private func position(_ id: String) throws(TemplateError) -> Int {
        guard let at = templates.firstIndex(where: { $0.id == id }) else { throw .missing }
        return at
    }
    /// A name and instructions, trimmed, as the template `id` (none for a new one) may take them.
    private func checked(_ id: String?, _ name: String, _ instructions: String, _ limits: TemplateLimits) throws(TemplateError) -> (String, String) {
        let name = trimmed(name), instructions = trimmed(instructions)
        guard !name.isEmpty else { throw .name }
        guard name.unicodeScalars.count <= limits.maxNameChars else { throw .nameLong }
        guard !templates.contains(where: { $0.id != id && folded($0.name) == folded(name) }) else { throw .nameTaken }
        guard !instructions.isEmpty else { throw .instructions }
        guard instructions.unicodeScalars.count <= limits.maxInstructionsChars else { throw .instructionsLong }
        return (name, instructions)
    }
}

/// R16, R20, collections R4: where the note's template picker starts: the saved summary's template while it is there, else
/// the template of the note's collection while it is there, else the default while it is there, else the first built-in.
public func startTemplate(builtIn: [String], custom: [String], saved: String?, collection: String?, default chosen: String?) -> String {
    [saved, collection, chosen].compactMap { $0 }.first { builtIn.contains($0) || custom.contains($0) } ?? builtIn.first ?? ""
}

/// `k` of an id `custom-<k>`: a whole number of at least 1 written without leading zeros.
private func number(_ id: String) -> Int? {
    guard id.hasPrefix("custom-") else { return nil }
    let digits = id.dropFirst("custom-".count)
    guard let first = digits.utf8.first, first != 48, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
    return Int(digits)
}
/// A name as R19 compares it: trimmed, ignoring case.
private func folded(_ name: String) -> String { trimmed(name).lowercased() }
private func trimmed(_ text: String) -> String { whiteSpaceTrimmed(text) }
private func textOK(_ text: String, _ maxChars: Int) -> Bool { !text.isEmpty && trimmed(text) == text && text.unicodeScalars.count <= maxChars }
