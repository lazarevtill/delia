// Spec: docs/specs/summary.md
// The count of changes typed into each note's My notes (R14): a summary's save checks it and writes under its lock, so no
// typing lands between the check and the write.

import Synchronization

public final class EditGate: Sendable {
    private let counts = Mutex<[String: Int]>([:])
    public init() {}
    /// One change typed into note `id`; it waits while a save of that note holds the lock.
    public func bump(_ id: String) { counts.withLock { $0[id, default: 0] += 1 } }
    /// The changes typed into note `id` so far; never reset.
    public func count(_ id: String) -> Int { counts.withLock { $0[id, default: 0] } }
    /// `body` run under the lock while note `id` still has `expected` changes, else nil.
    public func ifUnchanged<T>(_ id: String, _ expected: Int, _ body: () throws -> T) rethrows -> T? {
        try counts.withLock { counts -> T? in counts[id, default: 0] == expected ? try body() : nil }
    }
}

/// An automatic run's gate (R24): open until closed, never open again. Its writes read it in the store's turn that writes, so
/// a write queued behind another writes nothing once the run was stopped.
public final class RunGate: Sendable {
    private let closed = Atomic(false)
    public init() {}
    public var isOpen: Bool { !closed.load(ordering: .acquiring) }
    /// Closing twice is closing once.
    public func close() { closed.store(true, ordering: .releasing) }
}
