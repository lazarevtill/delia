// Spec: docs/specs/import.md
// The title of a note made from an imported file (R2).
import Foundation

/// R2: the file's name without its last extension, trimmed: the text before its last `.` when that text is not blank,
/// else the whole name; none when the name is blank.
public func importTitle(_ fileName: String) -> String? {
    let trimmed = { (text: Substring) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
    let stem = fileName.lastIndex(of: ".").map { trimmed(fileName[..<$0]) }.flatMap { $0.isEmpty ? nil : $0 } ?? trimmed(fileName[...])
    return stem.isEmpty ? nil : stem
}
