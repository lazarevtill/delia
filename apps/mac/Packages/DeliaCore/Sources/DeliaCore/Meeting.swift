// Spec: docs/specs/people.md
// A note's meeting file, `notes/<id>/meeting.json` (R1, R2): who was in the call, what it was for and the calendar event it
// was, read and checked here and written whole by the store; what the note page changes in it (R3) and what the event a
// recording takes brings (R4). Characters are Unicode scalars and names are compared as Windows compares them.

import CoreFoundation
import Foundation

/// `shared/config/people.json` (R1).
public struct MeetingLimits: Sendable, Equatable, Decodable {
    public var maxAttendees: Int, maxNameChars: Int, maxAgendaChars: Int
    public init(maxAttendees: Int, maxNameChars: Int, maxAgendaChars: Int) {
        self.maxAttendees = maxAttendees; self.maxNameChars = maxNameChars; self.maxAgendaChars = maxAgendaChars
    }
}

/// R1: the calendar event the call was.
public struct MeetingEvent: Sendable, Equatable {
    public var id: String, startMs: Int64, endMs: Int64
    public init(id: String, startMs: Int64, endMs: Int64) { self.id = id; self.startMs = startMs; self.endMs = endMs }
}

/// R4: the calendar event a recording took, with its people and agenda as the calendar gives them.
public struct EventPeople: Sendable, Equatable {
    public var id: String, startMs: Int64, endMs: Int64, attendees: [String], agenda: String
    public init(id: String, startMs: Int64, endMs: Int64, attendees: [String], agenda: String) {
        self.id = id; self.startMs = startMs; self.endMs = endMs; self.attendees = attendees; self.agenda = agenda
    }
}

/// R3: why the page's change is refused: a name too long, one person too many, or a file a newer version wrote.
public enum PeopleError: String, Error, Sendable { case tooLong, tooMany, newer }

/// R1: what the file holds; empty by default, as no file is.
public struct MeetingFile: Sendable, Equatable {
    public var attendees: [String], agenda: String?, event: MeetingEvent?
    public init(attendees: [String] = [], agenda: String? = nil, event: MeetingEvent? = nil) {
        self.attendees = attendees; self.agenda = agenda; self.event = event
    }

    /// The version this app writes and reads (R1).
    public static let version = 1
    /// R2: the file's version, when it is a JSON object whose `version` is a JSON whole number, as Windows' `as_i64` takes
    /// it (`2.0` and `2e0` are none), so a newer one is left as it is.
    public static func version(_ data: Data) -> Int? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any]).flatMap { whole($0["version"]) }.flatMap { Int(exactly: $0) }
    }

    /// R1: the file as this version reads it, as Windows' serde reads it; nil for a file that is not an object, holds a key
    /// other than its four or an event key other than its three, has a value of another type, a number with a fraction or a
    /// boolean in place of a whole number, a version other than 1, or content `valid` refuses. An agenda or an event left
    /// out is none.
    public static func parse(_ data: Data, limits: MeetingLimits) -> MeetingFile? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: ["version", "attendees", "agenda", "event"]),
              whole(object["version"]) == Int64(version), let attendees = object["attendees"] as? [String] else { return nil }
        var file = MeetingFile(attendees: attendees)
        switch object["agenda"] {
        case nil, is NSNull: break
        case let agenda as String: file.agenda = agenda
        default: return nil
        }
        switch object["event"] {
        case nil, is NSNull: break
        case let event as [String: Any]:
            guard Set(event.keys) == ["id", "startMs", "endMs"], let id = event["id"] as? String,
                  let startMs = whole(event["startMs"]), let endMs = whole(event["endMs"]) else { return nil }
            file.event = MeetingEvent(id: id, startMs: startMs, endMs: endMs)
        default: return nil
        }
        return file.valid(limits) ? file : nil
    }

    /// R1: at most `maxAttendees` names, each not blank, with no white space at either end, at most `maxNameChars`
    /// characters and no earlier name the same ignoring case; an agenda that is not blank and at most `maxAgendaChars`
    /// characters; an event with an id that ends after it starts.
    public func valid(_ limits: MeetingLimits) -> Bool {
        let names = attendees.count <= limits.maxAttendees && attendees.indices.allSatisfy { i in
            let name = attendees[i]
            return !name.isEmpty && whiteSpaceTrimmed(name).unicodeScalars.count == name.unicodeScalars.count
                && name.unicodeScalars.count <= limits.maxNameChars && !attendees[..<i].contains { sameName($0, name) }
        }
        let agenda = agenda.map { !whiteSpaceTrimmed($0).isEmpty && $0.unicodeScalars.count <= limits.maxAgendaChars } ?? true
        let event = event.map { !$0.id.isEmpty && $0.endMs > $0.startMs } ?? true
        return names && agenda && event
    }

    /// R1: indented JSON with a final newline, its keys in R1's order and non-ASCII as it is, as Windows writes it, so a
    /// valid file reads and writes back byte for byte; nil for a file `valid` refuses, so one is never written.
    public func encoded(_ limits: MeetingLimits) -> Data? {
        guard valid(limits) else { return nil }
        let people = attendees.isEmpty ? "[]" : "[\n" + attendees.map { "    " + jsonString($0) }.joined(separator: ",\n") + "\n  ]"
        let event = self.event.map {
            "{\n    \"id\": \(jsonString($0.id)),\n    \"startMs\": \($0.startMs),\n    \"endMs\": \($0.endMs)\n  }"
        } ?? "null"
        let text = "{\n  \"version\": \(Self.version),\n  \"attendees\": \(people),\n  \"agenda\": \(agenda.map(jsonString) ?? "null"),\n  \"event\": \(event)\n}\n"
        return Data(text.utf8)
    }

    /// R3: the file with `typed` added, trimmed; nil, which changes nothing, for a blank name or one already there ignoring
    /// case; `tooLong` past `maxNameChars` and `tooMany` past `maxAttendees`. The agenda and the event stay as they were.
    public func adding(_ typed: String, limits: MeetingLimits) throws(PeopleError) -> MeetingFile? {
        let name = whiteSpaceTrimmed(typed)
        guard !name.isEmpty, !attendees.contains(where: { sameName($0, name) }) else { return nil }
        guard name.unicodeScalars.count <= limits.maxNameChars else { throw .tooLong }
        guard attendees.count < limits.maxAttendees else { throw .tooMany }
        var after = self; after.attendees.append(name)
        return after
    }

    /// R3: the file without `name`, compared exactly; the agenda and the event stay as they were.
    public func removing(_ name: String) -> MeetingFile {
        var after = self; after.attendees.removeAll { $0.unicodeScalars.elementsEqual(name.unicodeScalars) }
        return after
    }

    /// R4: the file with the event a recording took: the event's people only when the file has none (each trimmed, blank
    /// ones, repeats ignoring case and ones longer than `maxNameChars` dropped, then the first `maxAttendees`), its agenda
    /// only when the file has none (none when blank, else its first `maxAgendaChars` characters, not trimmed), and the event
    /// in place of an earlier one.
    public func taking(_ event: EventPeople, limits: MeetingLimits) -> MeetingFile {
        var after = self
        if attendees.isEmpty {
            var kept: [String] = []
            for name in event.attendees.map(whiteSpaceTrimmed)
            where !name.isEmpty && !kept.contains(where: { sameName($0, name) }) && name.unicodeScalars.count <= limits.maxNameChars {
                kept.append(name)
            }
            after.attendees = Array(kept.prefix(limits.maxAttendees))
        }
        if agenda == nil, !whiteSpaceTrimmed(event.agenda).isEmpty {
            var scalars = String.UnicodeScalarView(); scalars.append(contentsOf: event.agenda.unicodeScalars.prefix(limits.maxAgendaChars))
            after.agenda = String(scalars)
        }
        after.event = MeetingEvent(id: event.id, startMs: event.startMs, endMs: event.endMs)
        return after
    }
}

/// Two names the same ignoring case, as Rust's `to_lowercase` and `==` compare them: Foundation's lowering with no locale,
/// then scalar by scalar, so a composed and a decomposed letter stay two names.
func sameName(_ a: String, _ b: String) -> Bool {
    a.lowercased(with: nil).unicodeScalars.elementsEqual(b.lowercased(with: nil).unicodeScalars)
}

/// A JSON whole number, as serde reads an `i64`: a number that is neither a boolean nor written with a fraction or an
/// exponent, and fits.
private func whole(_ value: Any?) -> Int64? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), !CFNumberIsFloatType(number) else { return nil }
    return Int64(exactly: number)
}
