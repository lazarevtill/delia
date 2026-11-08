import Foundation
import Testing
@testable import DeliaCore
// spec: recording R1 R2 R3 R5 R8 R12
@Test func pipelineOrdersSourcesAndOnlyDeletesAfterSaving() {
    var p=Pipeline(status:.recording)
    #expect(p.handle(.saved).isEmpty)
    #expect(p.handle(.stop)==[.markProcessing,.prepareAudio])
    #expect(p.handle(.audioPrepared([[true,false],[false]],diarize:false))==[.decode(0,1)])
    #expect(p.handle(.chunkDone(1,0)).isEmpty)
    #expect(p.handle(.chunkDone(0,1))==[.decode(1,0)])
    #expect(p.handle(.chunkDone(1,0))==[.saveReady])
    #expect(p.handle(.saved)==[.deleteAudio])
    // A failed sweep emits nothing and stays done, as the shared fixture pins, but is reported with a fixed code.
    #expect(p.handle(.stepFailed("note-unreadable","")).isEmpty)
    #expect(p.stage == .done)
    #expect(p.sweepFailure == "delete-failed")
}
// spec: recording R5 R8
@Test func aSuccessfulSweepReportsNoFailure() {
    var p=Pipeline(status:.recording)
    _=p.handle(.stop)
    #expect(p.handle(.audioPrepared([[true]],diarize:false))==[.saveReady])
    #expect(p.handle(.saved)==[.deleteAudio])
    #expect(p.sweepFailure == nil)
    #expect(p.handle(.audioDeleted).isEmpty)
    #expect(p.stage == .done && p.sweepFailure == nil)
    // Later events in done change nothing, the report included.
    #expect(p.handle(.stepFailed("delete-failed","")).isEmpty)
    #expect(p.sweepFailure == nil)
}

/// `auto.detectSeconds` and `auto.cyrillicShare` of `shared/config/speech.json`, found from this file's path.
private func autoConfig() throws -> (detect: Double, share: Double) {
    let checkout = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    let speech = try JSONSerialization.jsonObject(with: Data(contentsOf: checkout.appending(path: "shared/config/speech.json")))
    let auto = try #require((speech as? [String: Any])?["auto"] as? [String: Double])
    return (try #require(auto["detectSeconds"]), try #require(auto["cyrillicShare"]))
}

private func words(_ text: String, from start: Double, count: Int) -> [TimedWord] {
    (0..<count).map { TimedWord(text: text, start: start + Double($0), end: start + Double($0) + 0.5) }
}

// spec: recording R29
@Test func autoWindowStartsAtTheFirstWord() throws {
    let (detect, share) = try autoConfig()
    // A quiet start does not use up the window: it opens at the first word, however late.
    let late = words("да", from: 2 * detect, count: Int(detect) + 1)
    #expect(heardEnough(late, detectSeconds: detect))
    #expect(!heardEnough(Array(late.prefix(Int(detect) - 1)), detectSeconds: detect))
    #expect(soundsRussian(late + words("hello", from: 3 * detect + 1, count: 50), detectSeconds: detect, cyrillicShare: share))
    #expect(!soundsRussian([], detectSeconds: detect, cyrillicShare: share))
}

// spec: recording R29 (Mac: the computer's sound when the microphone is quiet at the start)
@Test func autoReadsTheSystemOnlyWhenTheMicrophoneStartsQuiet() throws {
    let (detect, share) = try autoConfig()
    let early = { (text: String) in words(text, from: 1, count: 5) }
    let late = { (text: String) in words(text, from: detect + 1, count: 5) }
    func label(_ microphone: [TimedWord], _ system: [TimedWord]) -> DetectedLanguage {
        autoLabel(microphone: microphone, system: system, detectSeconds: detect, cyrillicShare: share)
    }
    // The microphone speaks within the recording's first detectSeconds: it alone decides.
    #expect(label(early("привет"), early("hello")) == .ru)
    #expect(label(early("hello"), early("привет")) == .und)
    // A microphone quiet for the first detectSeconds hands the decision to the computer's sound.
    #expect(label(late("привет"), early("hello")) == .und)
    #expect(label(late("hello"), early("привет")) == .ru)
    #expect(label([], late("привет")) == .ru)
    // With no system words, the microphone's later speech still decides.
    #expect(label(late("привет"), []) == .ru)
    // Text that is not Cyrillic is undetermined, never English.
    #expect(label(early("hola"), []) == .und)
    #expect(label([], []) == .und)
}
