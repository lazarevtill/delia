// The guided-setup step runner and the disk-space rule, as specified in docs/specs/setup.md (R1 to R10, R12).
// The runner only decides; the app runs each step it is told to start and reports back with an event.

public struct StepDef: Sendable {
    public let id: String
    public let needsUser: Bool
    public let dependsOn: [String]

    public init(id: String, needsUser: Bool, dependsOn: [String]) {
        self.id = id
        self.needsUser = needsUser
        self.dependsOn = dependsOn
    }
}

public enum StepState: Equatable, Sendable {
    case pending, running, waitingForUser, done, failed(String), skipped
}

public enum SetupEvent: Sendable {
    case start
    case finished(String)
    /// The step's id and the reason it failed.
    case failed(String, String)
    case userCompleted(String)
    case userSkipped(String)
    case retry(String)
    case rerun(String)
}

public enum SetupEffect: Equatable, Sendable {
    /// The app starts this automatic step.
    case startStep(String)
}

/// Why `SetupRunner.init` rejected the step definitions (R10).
public struct SetupDefinitionError: Error, CustomStringConvertible {
    public let description: String
}

public struct SetupRunner: Sendable {
    private struct Step: Sendable {
        let id: String
        let needsUser: Bool
        let deps: [Int]
        var state: StepState
    }

    private enum Mark { case new, visiting, done }

    private var steps: [Step]
    private let maxParallel: Int
    private var started = false

    /// Checks `maxParallel` and the step graph (R10) and restores the saved states (R7).
    public init(steps defs: [StepDef], maxParallel: Int, saved: [String: StepState]) throws {
        guard maxParallel >= 1 else {
            throw SetupDefinitionError(description: "maxParallel is \(maxParallel); it must be at least 1")
        }
        var index: [String: Int] = [:]
        for (i, def) in defs.enumerated() {
            if index.updateValue(i, forKey: def.id) != nil {
                throw SetupDefinitionError(description: "duplicate step id \(def.id)")
            }
        }
        let deps = try defs.map { def in
            try def.dependsOn.map { d in
                guard let j = index[d] else {
                    throw SetupDefinitionError(description: "step \(def.id) depends on unknown step \(d)")
                }
                return j
            }
        }
        // Depth-first search: reaching a step that is still being visited closes a cycle.
        var marks = [Mark](repeating: .new, count: defs.count)
        func hasCycle(_ i: Int) -> Bool {
            switch marks[i] {
            case .visiting: return true
            case .done: return false
            case .new: break
            }
            marks[i] = .visiting
            if deps[i].contains(where: hasCycle) { return true }
            marks[i] = .done
            return false
        }
        for (i, def) in defs.enumerated() {
            if hasCycle(i) {
                throw SetupDefinitionError(description: "the dependencies of step \(def.id) form a cycle")
            }
        }
        steps = defs.enumerated().map { i, def in
            let state: StepState = switch saved[def.id] {
            case .done?: .done
            case .skipped?: .skipped
            default: .pending
            }
            return Step(id: def.id, needsUser: def.needsUser, deps: deps[i], state: state)
        }
        self.maxParallel = maxParallel
        // A step defined after the user skipped one it depends on is skipped too.
        skipDependentsOfSkipped()
    }

    /// Applies one event and returns the steps the app must start (R1 to R6, R9).
    public mutating func handle(_ event: SetupEvent) -> [SetupEffect] {
        let id: String
        switch event {
        case .start:
            started = true
            return schedule()
        case .finished(let step), .failed(let step, _), .userCompleted(let step), .userSkipped(let step),
             .retry(let step), .rerun(let step):
            id = step
        }
        guard let i = steps.firstIndex(where: { $0.id == id }) else { return [] }
        let to: StepState
        switch (event, steps[i].state) {
        case (.finished, .running): to = .done
        case (.failed(_, let reason), .running): to = .failed(reason)
        case (.userCompleted, .waitingForUser): to = .done
        case (.userSkipped, .waitingForUser), (.userSkipped, .failed): to = .skipped
        case (.retry, .failed): to = .pending
        case (.rerun, .done), (.rerun, .skipped): to = .pending
        default: return []
        }
        let isRerun = if case .rerun = event { true } else { false }
        var roots = [i]
        if isRerun {
            // A skipped dependency would keep the rerun step pending forever, so it runs again too.
            roots += dependencies(of: i).filter { steps[$0].state == .skipped }
        }
        let affected: [Int] = switch event {
        case .userSkipped, .rerun: withDependents(roots)
        default: roots
        }
        if isRerun && affected.contains(where: { steps[$0].state == .running }) {
            // R6: resetting a running step would start it a second time while it still runs.
            return []
        }
        for j in affected {
            steps[j].state = to
        }
        if isRerun {
            // Outside the reset steps every dependent of a skipped step is already skipped,
            // so this re-skips only a reset step that still waits on another skipped one.
            skipDependentsOfSkipped()
        }
        return schedule()
    }

    /// Every step's id and state, in definition order.
    public var states: [(String, StepState)] {
        steps.map { ($0.id, $0.state) }
    }

    /// R8: every step is done or skipped.
    public var isComplete: Bool {
        steps.allSatisfy { $0.state == .done || $0.state == .skipped }
    }

    /// R1 to R3: in definition order, each pending step whose dependencies are all done shows its card,
    /// or starts while a slot is free.
    private mutating func schedule() -> [SetupEffect] {
        guard started else { return [] }
        var effects: [SetupEffect] = []
        var running = steps.count(where: { $0.state == .running })
        for i in steps.indices {
            let ready = steps[i].state == .pending && steps[i].deps.allSatisfy { steps[$0].state == .done }
            guard ready else { continue }
            if steps[i].needsUser {
                steps[i].state = .waitingForUser
            } else if running < maxParallel {
                steps[i].state = .running
                running += 1
                effects.append(.startStep(steps[i].id))
            }
        }
        return effects
    }

    /// R5 to R7: every step that depends, directly or not, on a skipped step becomes skipped,
    /// so a pending step never waits on a skipped one.
    private mutating func skipDependentsOfSkipped() {
        for j in withDependents(steps.indices.filter { steps[$0].state == .skipped }) {
            steps[j].state = .skipped
        }
    }

    /// Every step the step at `i` depends on, directly or not.
    private func dependencies(of i: Int) -> [Int] {
        var seen = [Bool](repeating: false, count: steps.count)
        var stack = steps[i].deps
        while let d = stack.popLast() {
            if !seen[d] {
                seen[d] = true
                stack += steps[d].deps
            }
        }
        return seen.indices.filter { seen[$0] }
    }

    /// The steps in `roots` and every step that depends on one of them, directly or not.
    private func withDependents(_ roots: [Int]) -> [Int] {
        var hit = [Bool](repeating: false, count: steps.count)
        for i in roots {
            hit[i] = true
        }
        var changed = true
        while changed {
            changed = false
            for j in steps.indices where !hit[j] && steps[j].deps.contains(where: { hit[$0] }) {
                hit[j] = true
                changed = true
            }
        }
        return hit.indices.filter { hit[$0] }
    }
}

/// R12: `disk-space` passes when the free bytes are at least the minimum.
public func enoughDisk(_ freeBytes: Int64, _ minFreeBytes: Int64) -> Bool {
    freeBytes >= minFreeBytes
}

/// Decimal gigabytes to one decimal, rounded down, so a shortfall never reads as enough (R12).
public func gigabytes(_ bytes: Int64) -> (whole: Int64, tenth: Int64) {
    (bytes / 1_000_000_000, bytes / 100_000_000 % 10)
}
