// The version check of docs/specs/setup.md (R11): dotted numbers, with missing parts read as 0.

/// `true` when `actual` is at least `min`, `false` when it is lower, and `nil` when either holds a part that is not
/// a number.
public func versionAtLeast(_ actual: String, _ min: String) -> Bool? {
    guard let a = parts(actual), let b = parts(min) else { return nil }
    for i in 0..<max(a.count, b.count) {
        let (x, y) = (i < a.count ? a[i] : 0, i < b.count ? b[i] : 0)
        if x != y { return x > y }
    }
    return true
}

/// The numeric parts of a version; an empty part, a sign, any other character or a part above `UInt64.max` makes it
/// `nil`.
private func parts(_ version: String) -> [UInt64]? {
    var numbers: [UInt64] = []
    for part in version.split(separator: ".", omittingEmptySubsequences: false) {
        // ASCII digits first: `UInt64("+15")` is 15.
        guard part.utf8.allSatisfy({ (0x30...0x39).contains($0) }), let n = UInt64(part) else { return nil }
        numbers.append(n)
    }
    return numbers
}
