import Foundation

/// Milliseconds since the Unix epoch. Pure rules take the time as a parameter; this is where it comes from.
public func nowMs() -> Int64 {
    Int64((Date.now.timeIntervalSince1970 * 1000).rounded(.down))
}
