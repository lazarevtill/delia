// The shape of each summary fixture (docs/specs/summary.md, Fixtures), checked before a replay reads it: a key misspelt or
// missing, or an expected result with no variant or two, fails the replay instead of reading as absent. A payload a case
// means to be invalid, and a value a test compares whole, may be anything.
import Foundation
import Testing

indirect enum Shape: Sendable {
    case any, string, number, bool
    /// The shape, or null.
    case null(Shape)
    case list(Shape)
    /// Exactly these keys, and any of the optional ones, each value of its shape.
    case object([String: Shape], optional: [String: Shape] = [:])
    /// Exactly one of the shapes, as an expected result is one variant.
    case oneOf([Shape])

    /// An object whose keys are all strings.
    static func strings(_ keys: String...) -> Shape { .object(Dictionary(uniqueKeysWithValues: keys.map { ($0, Shape.string) })) }
}

/// What does not fit `shape` in `value`, each by its path.
func misfits(_ value: Any, _ shape: Shape, _ path: String = "$") -> [String] {
    let boolean = (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() }
    switch shape {
    case .any: return []
    case .string: return value is String ? [] : [path + ": not a string"]
    case .number: return boolean == false ? [] : [path + ": not a number"]
    case .bool: return boolean == true ? [] : [path + ": not true or false"]
    case .null(let inner): return value is NSNull ? [] : misfits(value, inner, path)
    case .list(let inner):
        guard let list = value as? [Any] else { return [path + ": not a list"] }
        return list.enumerated().flatMap { misfits($1, inner, "\(path)[\($0)]") }
    case .object(let required, let optional):
        guard let object = value as? [String: Any] else { return [path + ": not an object"] }
        return required.keys.filter { object[$0] == nil }.sorted().map { "\(path).\($0): missing" }
            + object.keys.sorted().flatMap { key in
                (required[key] ?? optional[key]).map { misfits(object[key]!, $0, path + "." + key) } ?? ["\(path).\(key): unknown"]
            }
    case .oneOf(let shapes):
        let fits = shapes.filter { misfits(value, $0, path).isEmpty }.count
        return fits == 1 ? [] : ["\(path): fits \(fits) of its \(shapes.count) shapes"]
    }
}

/// The fixture's bytes, once its JSON has `shape`.
func shaped(_ data: Data, _ shape: Shape, _ name: String) throws -> Data {
    let misfit = misfits(try JSONSerialization.jsonObject(with: data), shape)
    try #require(misfit.isEmpty, "\(name): \(misfit.joined(separator: "; "))")
    return data
}

/// The shape of each fixture of `shared/fixtures/summary/`.
enum SummaryShapes {
    private static let rules = Shape.list(.string)
    private static let request = Shape.strings("system", "user")
    private static let error = Shape.strings("error")

    static let requests = Shape.object(["rules": rules, "prompt": .object([
        "system": .string, "partSystem": .string,
        "labels": .strings("title", "attendees", "agenda", "myNotes", "summary", "transcript", "transcriptPart", "partNotes", "part"),
    ], optional: ["closing": .string, "named": .string, "writtenClosing": .string]), "cases": .list(.object([
        "name": .string, "rules": rules, "instructions": .string, "maxRequestChars": .number, "partShare": .number,
        "note": .object(["title": .string, "myNotes": .string, "summary": .null(.string),
                         "lines": .list(.object(["speaker": .string, "startMs": .number, "text": .string]))],
                        optional: ["attendees": .list(.string), "agenda": .null(.string)]),
        "expected": .oneOf([.object(["single": request]), .object(["parts": .list(request), "final": .oneOf([request, error])]), error]),
    ], optional: ["answers": .list(.string), "language": .string]))])
    /// `summary-language/language.json`: a transcript's lines and the code of the language they are told to be in (R2).
    static let languages = Shape.object(["rules": rules, "cyrillicShare": .number, "cases": .list(.object([
        "name": .string, "lines": .list(.string), "language": .null(.string),
    ]))])

    private static let wire: [String: Shape] = [
        "name": .string, "rules": rules, "protocol": .string, "base": .string, "model": .string, "key": .null(.string),
        "system": .string, "user": .string, "expected": .object(["url": .string, "headers": .any, "body": .any]),
    ]
    private static let anthropic = Shape.object(["path": .string, "version": .string, "maxTokens": .number, "effort": .string,
                                                 "fallback": .object(["beta": .string, "value": .string, "models": .list(.string)])])
    static let wireProtocol = Shape.object(["rules": rules, "requests": .list(.oneOf([
        .object(wire.merging(["anthropic": anthropic]) { $1 }), .object(wire.merging(["openaiPath": .string]) { $1 }),
    ])), "responses": .list(.object([
        "name": .string, "rules": rules, "protocol": .string, "status": .number, "key": .null(.string), "body": .any, "detailChars": .number,
        "expected": .oneOf([.strings("text"), .object(["error": .string, "detail": .null(.string)])]),
    ]))])

    static let urls = Shape.object(["rules": rules, "cases": .list(.object(["text": .string, "expected": .oneOf([.strings("base"), error])]))])
    static let engines = Shape.object(["rules": rules, "cases": .list(.object([
        "name": .string, "before": .string, "text": .string,
        "expected": .oneOf([.object(["base": .string, "dropKey": .bool]), error]),
    ]))])
    static let ticks = Shape.object(["rules": rules, "cases": .list(.object([
        "name": .string, "text": .string, "tasks": .number, "index": .number, "checked": .bool, "expected": .oneOf([.strings("text"), error]),
    ]))])
    static let times = Shape.object([
        "rules": rules,
        "cases": .list(.object(["name": .string, "text": .string,
                                "parts": .list(.oneOf([.strings("text"), .object(["time": .string, "ms": .number]),
                                                       .object(["time": .string, "ms": .number, "listed": .bool])]))])),
        "lines": .list(.object(["id": .string, "startMs": .number])),
        "targets": .list(.object(["name": .string, "ms": .number, "line": .string])),
    ])
    static let mailto = Shape.object(["rules": rules, "subjectLabels": .list(.string), "cases": .list(.object([
        "name": .string, "text": .string, "people": .list(.string), "maxChars": .number,
        "expected": .object(["url": .string, "cut": .bool]),
    ]))])
    static let templates = Shape.object([
        "rules": rules,
        "limits": .object(["maxTemplates": .number, "maxNameChars": .number, "maxInstructionsChars": .number]),
        "files": .list(.object(["name": .string, "file": .any, "valid": .bool])),
        "changes": .list(.object(["name": .string, "before": .any, "change": .oneOf([
            .object(["add": .strings("name", "instructions")]), .object(["edit": .strings("id", "name", "instructions")]),
            .object(["delete": .string]),
        ]), "expected": .oneOf([.object(["after": .any]), error])])),
        "starts": .list(.object(["name": .string, "builtIn": .list(.string), "custom": .list(.string), "default": .null(.string),
                                 "saved": .null(.string), "start": .string], optional: ["collection": .null(.string)])),
    ])
    static let speakers = Shape.object(["rules": .string, "maxNameChars": .number, "cases": .list(.object([
        "name": .string, "answer": .string, "expected": .any,
        "speakers": .list(.object(["id": .string, "name": .string, "automatic": .string, "isMe": .bool])),
    ]))])
    /// The Mac replays `clean` alone (R27); the other keys pin Windows' titles and are only there.
    static let title = Shape.object(["rules": rules, "labels": .list(.string), "maxChars": .number, "defaults": .list(.string),
                                     "appDefaults": .list(.string), "apps": .list(.string),
                                     "clean": .list(.object(["name": .string, "answer": .string, "expected": .null(.string)])),
                                     "own": .list(.any)])
    static let export = Shape.object(["rules": rules, "note": .string, "summary": .string, "markdown": .string,
                                      "labels": .strings("transcript", "minutes", "myNotes", "summary")])
}

private let folder = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    .appending(path: "shared").appending(path: "fixtures/summary")

// spec: summary R1 R19: a misspelt key in a request case, a templates case without its file, and an expected result with two
// variants each fail the shape, so no replay reads them as absent
@Test func aFixtureCaseOfAnotherShapeFails() throws {
    let request = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "request.json"))) as? NSDictionary)
    #expect(misfits(request, SummaryShapes.requests).isEmpty)
    let misspelt = try #require(request.mutableCopy() as? NSMutableDictionary), cases = try #require((misspelt["cases"] as? NSArray)?.mutableCopy() as? NSMutableArray)
    let first = try #require((cases[0] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary)
    let original = first["note"], note = try #require((original as? NSDictionary)?.mutableCopy() as? NSMutableDictionary)
    note["summarry"] = note["summary"]; note["summary"] = nil; first["note"] = note; cases[0] = first; misspelt["cases"] = cases
    #expect(misfits(misspelt, SummaryShapes.requests) == ["$.cases[0].note.summary: missing", "$.cases[0].note.summarry: unknown"])
    first["note"] = original
    first["expected"] = ["single": ["system": "s", "user": "u"], "error": "nothing"]; cases[0] = first; misspelt["cases"] = cases
    #expect(misfits(misspelt, SummaryShapes.requests) == ["$.cases[0].expected: fits 0 of its 3 shapes"])

    let templates = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "templates.json"))) as? NSDictionary)
    #expect(misfits(templates, SummaryShapes.templates).isEmpty)
    let broken = try #require(templates.mutableCopy() as? NSMutableDictionary), files = try #require((broken["files"] as? NSArray)?.mutableCopy() as? NSMutableArray)
    let invalid = try #require((files[4] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary)
    #expect(invalid["valid"] as? Bool == false)
    invalid["fil"] = invalid["file"]; invalid["file"] = nil; files[4] = invalid; broken["files"] = files
    #expect(misfits(broken, SummaryShapes.templates) == ["$.files[4].file: missing", "$.files[4].fil: unknown"])
}
