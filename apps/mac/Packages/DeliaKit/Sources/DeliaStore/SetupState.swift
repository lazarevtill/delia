// The saved setup state, `setup-state.json` in the data folder (docs/specs/setup.md, Saved state; R7).
// `{"version": 1, "steps": {"<id>": "done" | "skipped"}}`: only done and skipped steps are saved.

import DeliaCore
import Foundation

private let fileName = "setup-state.json"

private struct File: Codable {
    let version: Int
    let steps: [String: String]
}

/// A missing file is an empty map. A file that is not valid is moved to `setup-state.json.bad` (replacing an earlier
/// one), and setup starts fresh. A file that cannot be read is an error and is left as it is: it may hold done and
/// skipped steps (R7). macOS has no share modes, so no other program holds the file the way it can on Windows, and
/// there is nothing to wait out.
public func loadSetupState(_ dir: DataDir) throws -> [String: StepState] {
    let url = dir.root.appending(path: fileName)
    let data: Data
    do {
        data = try Data(contentsOf: url)
    } catch CocoaError.fileReadNoSuchFile {
        return [:]
    }
    if let steps = parse(data) {
        return steps
    }
    // If even this fails, the next save overwrites the file anyway.
    _ = rename(url.path(percentEncoded: false), url.path(percentEncoded: false) + ".bad")
    return [:]
}

/// Saves the done and skipped steps; every other state is left out.
public func saveSetupState(_ dir: DataDir, _ states: [(String, StepState)]) throws {
    var steps: [String: String] = [:]
    for (id, state) in states {
        switch state {
        case .done: steps[id] = "done"
        case .skipped: steps[id] = "skipped"
        default: break
        }
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try writeAtomic(encoder.encode(File(version: 1, steps: steps)) + Data("\n".utf8), to: dir.root.appending(path: fileName))
}

private func parse(_ data: Data) -> [String: StepState]? {
    guard let file = try? JSONDecoder().decode(File.self, from: data), file.version == 1 else { return nil }
    var steps: [String: StepState] = [:]
    for (id, state) in file.steps {
        switch state {
        case "done": steps[id] = .done
        case "skipped": steps[id] = .skipped
        default: return nil
        }
    }
    return steps
}
