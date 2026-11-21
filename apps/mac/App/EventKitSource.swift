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
    /// The store that reads, made once macOS allows full access and made anew each time it does again, as a store made before
    /// the grant returns no events; none while macOS does not allow it.
    private let store = Mutex<EKEventStore?>(nil)

    func permission() -> CalendarPermission {
        let status = EKEventStore.authorizationStatus(for: .event)
        store.withLock { store in
            if status != .fullAccess { store = nil } else if store == nil { store = EKEventStore() }
        }
        switch status {
        case .fullAccess: return .allowed
        case .notDetermined: return .notAsked
        default: return .refused // denied, restricted and write-only
        }
    }
    /// macOS's one dialog, on a store made for the asking; an error is a refusal.
    func ask() async -> CalendarPermission {
        let asking = EKEventStore()
        do { return try await asking.requestFullAccessToEvents() ? .allowed : .refused } catch { return .refused }
    }
    /// Every calendar's events overlapping the range, read off the main actor; none to read once the permission has gone.
    func events(fromMs: Int64, toMs: Int64) async throws -> [RawEvent] {
        try await Task.detached(priority: .utility) { [self] in
            try store.withLock { store -> [RawEvent] in
                guard let store else { throw NoStore() }
                let predicate = store.predicateForEvents(withStart: Date(timeIntervalSince1970: Double(fromMs) / 1000),
                                                         end: Date(timeIntervalSince1970: Double(toMs) / 1000), calendars: nil)
                return store.events(matching: predicate).map(Self.raw)
            }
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
