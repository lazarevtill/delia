import Foundation
import Observation

/// Re-armed observation on the main actor: `read` runs now and after every change to what it read. The returned
/// token stops it. The `onChange` callback is `@Sendable`; it only hops back to the main actor.
@MainActor final class Observed {
    private var active = true
    init(_ read: @escaping @MainActor () -> Void) { arm(read) }
    func cancel() { active = false }
    private func arm(_ read: @escaping @MainActor () -> Void) {
        guard active else { return }
        withObservationTracking { read() } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.arm(read) }
        }
    }
}
