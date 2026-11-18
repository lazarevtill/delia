// A summary engine's key (docs/specs/summary.md R9, R12) on a memory Keychain unique by account, as the Keychain is; no test
// touches the user's Keychain.
import Foundation
import Testing

// An item another app made with the service first is never written into: a save deletes it and adds Delia's own.
// spec: summary R9
@Test func aKeySaveReplacesAnItemAnotherAppMade() throws {
    let keychain = MemoryKeychain()
    keychain.items.withLock { $0 = [MemoryKeychain.Item(host: "api.anthropic.com", address: "theirs", owner: "another app")] }
    try saveSummaryKey(keychain.keys(), " test-key\n", host: "api.anthropic.com")
    let items = keychain.items.withLock { $0 }
    #expect(items.map(\.address) == ["test-key"] && items.allSatisfy { $0.owner == nil })
}

// A check launch keeps its keys in memory and never asks for the Keychain; a launch of the app asks for the engine's own
// service.
// spec: summary R9
@Test func aCheckLaunchNeverAsksForTheKeychain() throws {
    var asked: [String] = []
    let keychain = { (service: String) -> WebhookKeys in asked.append(service); return MemoryKeychain().keys() }
    let memory = summaryKeys(engine: "anthropic", identifier: "test.delia", synthetic: true, keychain: keychain)
    try saveSummaryKey(memory, "test-key", host: "api.anthropic.com")
    #expect(try asked.isEmpty && summaryKey(memory, host: "api.anthropic.com") == "test-key")
    _ = summaryKeys(engine: "anthropic", identifier: "test.delia", synthetic: false, keychain: keychain)
    #expect(asked == ["summary-anthropic.test.delia"])
}

// A zero-width space is no white space, so it is a key, as on Windows.
// spec: summary R9
@Test func anEmptyKeyRemovesTheSavedOne() throws {
    let keychain = MemoryKeychain(), keys = keychain.keys()
    try saveSummaryKey(keys, "test-key", host: "api.anthropic.com")
    try saveSummaryKey(keys, " \n ", host: "api.anthropic.com")
    #expect(keychain.items.withLock { $0 }.isEmpty)
    try saveSummaryKey(keys, "", host: "api.anthropic.com") // removing one that is not there is no error
    try saveSummaryKey(keys, " \u{200B} ", host: "api.anthropic.com")
    #expect(keychain.items.withLock { $0 }.map(\.address) == ["\u{200B}"])
}

// spec: summary R12
@Test func theKeyGoesToTheHostItWasSavedFor() throws {
    let keys = MemoryKeychain().keys()
    #expect(try summaryKey(keys, host: "api.anthropic.com") == nil)
    try saveSummaryKey(keys, "test-key", host: "api.anthropic.com")
    #expect(try summaryKey(keys, host: "api.anthropic.com") == "test-key")
}

// spec: summary R12
@Test func noKeyGoesToAnotherHost() throws {
    let keys = MemoryKeychain().keys()
    try saveSummaryKey(keys, "test-key", host: "api.anthropic.com")
    #expect(try summaryKey(keys, host: "llm.example.org") == nil)
}
