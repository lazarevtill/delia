// Spec: docs/specs/calendar.md
// macOS Calendar through EventKit (the Mac's R1, R9): the only file that imports EventKit, made only by `calendarSource` for a
// launch that is no check launch, and never compiled by the App tests' host. It only reads: it never makes, changes or removes
// an event. Each event read is copied into a `RawEvent` and nothing else of it is kept.

import DeliaCore
import EventKit
import Foundation
import Synchronization

final class EventKitSource: CalendarSource {
    private struct NoStore: Error {}
    /// The store a read uses. `@unchecked Sendable`: the watch reads one at a time, off the main actor, and it never leaves this file.
    private final class Reader: @unchecked Sendable { let store = EKEventStore() }
    /// The store reads use, made by the first read once macOS allows full access and anew after macOS took it back, as a store
    /// made before a grant returns no events. The lock guards only getting or replacing it: a read runs outside it, so
    /// `permission()`, which never takes it, never waits for a read.
    private let reader = Mutex<Reader?>(nil)
    /// macOS did not allow full access when `permission()` last looked: the next read makes its store anew.
    private let lapsed = Atomic<Bool>(false)

    /// macOS's status only, read on the main actor without a lock or a store.
    func permission() -> CalendarPermission {
        let status = EKEventStore.authorizationStatus(for: .event)
        if status != .fullAccess { lapsed.store(true, ordering: .relaxed) }
        switch status {
        case .fullAccess: return .allowed
        case .notDetermined: return .notAsked
        case .restricted: return .restricted
        default: return .refused // denied and write-only
        }
    }
    /// macOS's one dialog, on a store made for the asking; an error is a refusal.
    func ask() async -> CalendarPermission {
        let asking = EKEventStore()
        do { return try await asking.requestFullAccessToEvents() ? .allowed : .refused } catch { return .refused }
    }
    /// Every calendar's events overlapping the range, read off the main actor, the store made there too; none to read once the
    /// permission has gone.
    func events(fromMs: Int64, toMs: Int64) async throws -> [RawEvent] {
        try await Task.detached(priority: .utility) { [self] in
            // Taken before the status is read, so a revocation `permission()` sees after this check stays for the next read.
            let fresh = lapsed.exchange(false, ordering: .relaxed)
            guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
                lapsed.store(true, ordering: .relaxed); reader.withLock { $0 = nil }
                throw NoStore()
            }
            let current = reader.withLock { kept -> Reader in
                if fresh || kept == nil { kept = Reader() }
                return kept! // made just above when there was none
            }
            let predicate = current.store.predicateForEvents(withStart: Date(timeIntervalSince1970: Double(fromMs) / 1000),
                                                             end: Date(timeIntervalSince1970: Double(toMs) / 1000), calendars: nil)
            return current.store.events(matching: predicate).map(Self.raw)
        }.value
    }
    /// `EKEventStoreChanged` from any store, the current one or none, as it also tells of a permission changed.
    var changes: AsyncStream<Void> { notices(.EKEventStoreChanged) }

    private static func raw(_ event: EKEvent) -> RawEvent {
        RawEvent(identifier: event.eventIdentifier, title: event.title, startMs: ms(event.startDate), endMs: ms(event.endDate),
                 allDay: event.isAllDay, cancelled: event.status == .canceled, url: event.url?.absoluteString, location: event.location,
                 notes: event.notes, organizer: event.organizer.map(person), attendees: (event.attendees ?? []).map(person))
    }
    private static func person(_ participant: EKParticipant) -> RawAttendee {
        // Read through key-value coding: the address can be nil where Swift says it cannot be.
        RawAttendee(name: participant.name, address: (participant.value(forKey: "URL") as? URL)?.absoluteString,
                    isUser: participant.isCurrentUser, isRoom: [.room, .resource].contains(participant.participantType),
                    declined: participant.participantStatus == .declined)
    }
    private static func ms(_ date: Date?) -> Int64 { date.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) } ?? 0 }
}
