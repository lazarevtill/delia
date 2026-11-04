// Replays every shared fixture in `shared/fixtures/setup/` (docs/specs/setup.md, section Fixtures) as strictly as the
// Rust replay: a key the section does not define is an error, every versions.json case needs `result`, and a runner
// fixture needs a trace.
// spec: setup R1 R2 R3 R4 R5 R6 R7 R8 R9 R10 R11 R15

import DeliaCore
import Foundation
import Testing

/// The fixtures in the checkout: this file is `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/SetupTests.swift`.
private let fixtures = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    .appending(path: "shared/fixtures/setup")

private struct FixtureError: Error, CustomStringConvertible {
    let description: String
}

/// A coding key for any name, so a decoder can list every key an object holds.
private struct Key: CodingKey, ExpressibleByStringLiteral {
    let stringValue: String
    init(stringValue: String) { self.stringValue = stringValue }
    init(stringLiteral value: String) { stringValue = value }
    var intValue: Int? { nil }
    init?(intValue: Int) { nil }
}

/// The object's keys, after checking that each is one the fixture format defines for it.
private func object(_ decoder: any Decoder, _ defined: Set<String>) throws -> KeyedDecodingContainer<Key> {
    let c = try decoder.container(keyedBy: Key.self)
    if let key = c.allKeys.first(where: { !defined.contains($0.stringValue) }) {
        throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "unknown key \(key.stringValue)")
    }
    return c
}

private struct RunnerFixture: Decodable {
    let maxParallel: Int
    let steps: [Step]
    let saved: [String: String]?
    let expectError: Bool
    let trace: [Entry]

    init(from decoder: any Decoder) throws {
        let c = try object(decoder, ["rules", "maxParallel", "steps", "saved", "expectError", "trace"])
        _ = try c.decode([String].self, forKey: "rules")
        maxParallel = try c.decode(Int.self, forKey: "maxParallel")
        steps = try c.decode([Step].self, forKey: "steps")
        saved = try c.decodeIfPresent([String: String].self, forKey: "saved")
        expectError = try c.decode(Bool.self, forKey: "expectError")
        trace = try c.decode([Entry].self, forKey: "trace")
    }
}

private struct Step: Decodable {
    let def: StepDef

    init(from decoder: any Decoder) throws {
        let c = try object(decoder, ["id", "needsUser", "dependsOn"])
        def = StepDef(
            id: try c.decode(String.self, forKey: "id"),
            needsUser: try c.decode(Bool.self, forKey: "needsUser"),
            dependsOn: try c.decode([String].self, forKey: "dependsOn"))
    }
}

private struct Entry: Decodable {
    let event: SetupEvent
    let effects: [SetupEffect]
    let states: [String: String]
    let complete: Bool?
    let reasons: [String: String]?

    init(from decoder: any Decoder) throws {
        let c = try object(decoder, ["event", "effects", "states", "complete", "reasons"])
        event = try c.decode(Event.self, forKey: "event").event
        effects = try c.decode([Effect].self, forKey: "effects").map(\.effect)
        states = try c.decode([String: String].self, forKey: "states")
        complete = try c.decodeIfPresent(Bool.self, forKey: "complete")
        reasons = try c.decodeIfPresent([String: String].self, forKey: "reasons")
    }
}

/// An event holds `type` and exactly the keys its type defines.
private struct Event: Decodable {
    let event: SetupEvent

    init(from decoder: any Decoder) throws {
        let type = try decoder.container(keyedBy: Key.self).decode(String.self, forKey: "type")
        let c = try object(decoder, type == "start" ? ["type"] : type == "failed" ? ["type", "id", "reason"] : ["type", "id"])
        func id() throws -> String { try c.decode(String.self, forKey: "id") }
        switch type {
        case "start": event = .start
        case "finished": event = .finished(try id())
        case "failed": event = .failed(try id(), try c.decode(String.self, forKey: "reason"))
        case "userCompleted": event = .userCompleted(try id())
        case "userSkipped": event = .userSkipped(try id())
        case "retry": event = .retry(try id())
        case "rerun": event = .rerun(try id())
        default: throw DecodingError.dataCorruptedError(forKey: "type", in: c, debugDescription: "unknown event \(type)")
        }
    }
}

private struct Effect: Decodable {
    let effect: SetupEffect

    init(from decoder: any Decoder) throws {
        let c = try object(decoder, ["type", "id"])
        let type = try c.decode(String.self, forKey: "type")
        guard type == "startStep" else {
            throw DecodingError.dataCorruptedError(forKey: "type", in: c, debugDescription: "unknown effect \(type)")
        }
        effect = .startStep(try c.decode(String.self, forKey: "id"))
    }
}

private struct Versions: Decodable {
    let cases: [Case]

    init(from decoder: any Decoder) throws {
        let c = try object(decoder, ["rules", "cases"])
        _ = try c.decode([String].self, forKey: "rules")
        cases = try c.decode([Case].self, forKey: "cases")
    }
}

private struct Case: Decodable {
    let actual: String
    let min: String
    /// Required, and `null` when the two cannot be compared.
    let result: Bool?

    init(from decoder: any Decoder) throws {
        let c = try object(decoder, ["actual", "min", "result"])
        actual = try c.decode(String.self, forKey: "actual")
        min = try c.decode(String.self, forKey: "min")
        result = try c.decodeNil(forKey: "result") ? nil : c.decode(Bool.self, forKey: "result")
    }
}

private func state(_ name: String) throws -> StepState {
    switch name {
    case "pending": .pending
    case "running": .running
    case "waitingForUser": .waitingForUser
    case "done": .done
    case "failed": .failed("")
    case "skipped": .skipped
    default: throw FixtureError(description: "unknown state name \(name)")
    }
}

private func name(_ state: StepState) -> String {
    switch state {
    case .pending: "pending"
    case .running: "running"
    case .waitingForUser: "waitingForUser"
    case .done: "done"
    case .failed: "failed"
    case .skipped: "skipped"
    }
}

private func replay(_ file: String, _ data: Data) throws {
    let fixture = try JSONDecoder().decode(RunnerFixture.self, from: data)
    let defs = fixture.steps.map(\.def)
    let saved = try (fixture.saved ?? [:]).mapValues(state)
    if fixture.expectError {
        #expect(throws: SetupDefinitionError.self, "\(file): creating the runner must fail") {
            _ = try SetupRunner(steps: defs, maxParallel: fixture.maxParallel, saved: saved)
        }
        #expect(fixture.trace.isEmpty, "\(file): an expectError fixture has an empty trace")
        return
    }
    guard !fixture.trace.isEmpty else {
        throw FixtureError(description: "\(file): a runner fixture has at least one trace entry")
    }
    var runner = try SetupRunner(steps: defs, maxParallel: fixture.maxParallel, saved: saved)
    #expect(runner.states.map(\.0) == defs.map(\.id), "\(file): states are in definition order")
    for (i, entry) in fixture.trace.enumerated() {
        let at = "\(file), trace entry \(i)"
        let effects = runner.handle(entry.event)
        #expect(effects == entry.effects, "\(at): effects")
        let states = runner.states
        #expect(Dictionary(uniqueKeysWithValues: states.map { ($0.0, name($0.1)) }) == entry.states, "\(at): states")
        if let reasons = entry.reasons {
            let failed = states.compactMap { id, state in
                if case .failed(let reason) = state { (id, reason) } else { nil }
            }
            #expect(Dictionary(uniqueKeysWithValues: failed) == reasons, "\(at): reasons")
        }
        if let complete = entry.complete {
            #expect(runner.isComplete == complete, "\(at): complete")
        }
    }
}

private func versions(_ data: Data) throws {
    for c in try JSONDecoder().decode(Versions.self, from: data).cases {
        #expect(versionAtLeast(c.actual, c.min) == c.result, "versions.json: \(c.actual) vs \(c.min)")
    }
}

@Test func everySetupFixture() throws {
    let files = try FileManager.default.contentsOfDirectory(
        at: fixtures, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
    var runnerFixtures = 0
    var sawVersions = false
    for url in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
        let file = url.lastPathComponent
        do {
            let data = try Data(contentsOf: url)
            if file == "versions.json" {
                try versions(data)
                sawVersions = true
            } else {
                try replay(file, data)
                runnerFixtures += 1
            }
        } catch {
            Issue.record("\(file): \(error)")
        }
    }
    #expect(runnerFixtures > 0, "no runner fixture in \(fixtures.path(percentEncoded: false))")
    #expect(sawVersions, "no versions.json in \(fixtures.path(percentEncoded: false))")
}

@Test func theFixtureFormatRejectsWhatItDoesNotDefine() throws {
    let decoder = JSONDecoder()
    for text in [#"{"type": "start", "id": "a"}"#, #"{"type": "finished", "id": "a", "reason": "x"}"#] {
        #expect(throws: DecodingError.self, "event \(text)") { try decoder.decode(Event.self, from: Data(text.utf8)) }
    }
    let effect = #"{"type": "startStep", "id": "a", "x": 1}"#
    #expect(throws: DecodingError.self, "effect \(effect)") { try decoder.decode(Effect.self, from: Data(effect.utf8)) }
    let extra = #"{"rules": [], "maxParallel": 1, "steps": [], "expectError": true, "trace": [], "x": 1}"#
    #expect(throws: DecodingError.self, "a top-level key") { try decoder.decode(RunnerFixture.self, from: Data(extra.utf8)) }
    let noResult = #"{"actual": "1", "min": "1"}"#
    #expect(throws: DecodingError.self, "a case needs result") { try decoder.decode(Case.self, from: Data(noResult.utf8)) }
    #expect(try decoder.decode(Case.self, from: Data(#"{"actual": "", "min": "1", "result": null}"#.utf8)).result == nil)
    let empty = #"{"rules": [], "maxParallel": 1, "steps": [], "saved": null, "expectError": false, "trace": []}"#
    let error = #expect(throws: FixtureError.self) { try replay("empty.json", Data(empty.utf8)) }
    #expect(error?.description.contains("at least one trace entry") == true, "a runner fixture needs a trace")
}

// spec: setup R12
@Test func enoughDiskNeedsAtLeastTheMinimum() {
    #expect(enoughDisk(5_000_000_000, 5_000_000_000))
    #expect(!enoughDisk(4_999_999_999, 5_000_000_000))
    #expect(enoughDisk(.max, 5_000_000_000))
}

// spec: setup R12
@Test func gigabytesRoundDownToOneDecimal() {
    #expect(gigabytes(123_456_789_012) == (123, 4))
    #expect(gigabytes(5_000_000_000) == (5, 0))
    #expect(gigabytes(4_999_999_999) == (4, 9))
    #expect(gigabytes(0) == (0, 0))
}
