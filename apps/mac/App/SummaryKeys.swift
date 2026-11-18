// Spec: docs/specs/summary.md
// A summary engine's key on the Mac (R9, R12): in the login Keychain only, a generic password whose service is
// `summary-<engine>.<identifier>`, its account the host it was saved for and its data the key, kept and replaced as the
// webhook's address is.

import DeliaCore
import Foundation

/// R9: where engine `engine`'s key is kept: the login Keychain of its service, which `keychain` opens, or memory in a check
/// launch, which never asks for the user's.
func summaryKeys(engine: String, identifier: String, synthetic: Bool,
                 keychain: (_ service: String) -> WebhookKeys = { .keychain(service: $0) }) -> WebhookKeys {
    synthetic ? .memory() : keychain("summary-\(engine).\(identifier)")
}

/// R12: the key saved for `host`, none when there is none or it was saved for another host.
func summaryKey(_ keys: WebhookKeys, host: String) throws -> String? {
    guard let item = try keys.read(), item.host == host else { return nil }
    return item.address
}

/// R9: the key typed, without Unicode White_Space at either end, saved for `host`, replacing every item of the service; an
/// empty one removes the key.
func saveSummaryKey(_ keys: WebhookKeys, _ typed: String, host: String) throws {
    let key = whiteSpaceTrimmed(typed)
    if key.isEmpty { try keys.delete() } else { try keys.save(key, host) }
}
