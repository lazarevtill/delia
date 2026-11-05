import Darwin
import DeliaCore
import Foundation
import Testing

// Contracts: docs/platforms/mac.md, Data folder, Single instance and The run check.
@Suite(.serialized) @MainActor struct StartupTests {
    private var root: URL {
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }
    private func config(invalid: Bool = false) throws -> CaptureConfig {
        let data = try Data(contentsOf: root.appending(path: "shared/config/recording.json"))
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        if invalid { object["writerQueue"] = 0 }
        return try JSONDecoder().decode(CaptureConfig.self, from: JSONSerialization.data(withJSONObject: object))
    }
    private func folder() throws -> URL {
        let url = root.appending(path: "_prive/capture/startup/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    #if DEBUG
    @Test func checkDataRejectsSymlinkedCheckoutAnchor() throws {
        let base = try folder()
        let checkout = base.appending(path: "checkout")
        let outside = base.appending(path: "owner-data")
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: checkout.appending(path: "_prive"), withDestinationURL: outside)
        // The canonical destination contains no symlink; the checkout's anchor does.
        let candidate = outside.appending(path: "data")
        #expect(throws: StartupFailure.checkDataInvalid) { try checkDataURL(candidate.path, checkout: checkout) }
        #expect(!FileManager.default.fileExists(atPath: candidate.path))
    }

    @Test func checkDataRejectsSymlinkedAncestorInTemporaryCheckout() throws {
        let base = try folder()
        let checkout = base.appending(path: "checkout")
        let anchor = checkout.appending(path: "_prive")
        let outside = base.appending(path: "owner-data")
        try FileManager.default.createDirectory(at: anchor, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let link = anchor.appending(path: "capture")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(throws: StartupFailure.checkDataInvalid) {
            try checkDataURL(link.appending(path: "nested/data").path, checkout: checkout)
        }
        #expect(!FileManager.default.fileExists(atPath: outside.appending(path: "nested").path))
        let valid = anchor.appending(path: "new/data")
        #expect(try checkDataURL(valid.path, checkout: checkout) == valid)
        #expect(!FileManager.default.fileExists(atPath: valid.path))
    }

    @Test func checkDataRejectsSymlinkOutsideCheckout() throws {
        let base = try folder()
        let outside = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        // A dangling outside destination also must be rejected, without creating it.
        let link = base.appending(path: "escape")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(throws: (any Error).self) { try checkDataURL(link.appending(path: "data").path) }
        #expect(!FileManager.default.fileExists(atPath: outside.path))
    }
    @Test func checkDataRejectsForeignPriveAndInternalSymlinks() throws {
        let base = try folder()
        let link = base.appending(path: "alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: base)
        #expect(throws: (any Error).self) { try checkDataURL(link.appending(path: "data").path) }
        #expect(throws: (any Error).self) { try checkDataURL("/private/tmp/_prive/data") }
        #expect(throws: (any Error).self) { try checkDataURL(link.path + "/../data") }
        let valid = base.appending(path: "new/data")
        #expect(try checkDataURL(valid.path) == valid)
        #expect(!FileManager.default.fileExists(atPath: valid.path))
    }
    #else
    @Test func releaseRefusesCheckDataBeforeItCanSelectSystemData() throws {
        #expect(throws: (any Error).self) { try checkDataURL("/private/tmp/_prive/data") }
        #expect(throws: (any Error).self) { try checkDataURL("") }
        #expect(try checkDataURL(nil) == nil)
    }
    #endif

    @Test func secondInstanceRequiresAcknowledgement() throws {
        let identifier = "startup-test." + UUID().uuidString
        let lock = FileManager.default.temporaryDirectory.appending(path: identifier + ".instance")
        let fd = Darwin.open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        #expect(fd >= 0)
        guard fd >= 0 else { return }
        defer { Darwin.close(fd); try? FileManager.default.removeItem(at: lock) }
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        // The primary holds the lease but never installs an acknowledgement observer.
        #expect(throws: StartupFailure.instanceTimeout) {
            try SingleInstance.acquire(identifier: identifier, config: config())
        }
    }

    @Test func failedCheckPreparationNeverReportsClosed() async throws {
        let base = try folder()
        for scenario in ["configuration", "sleep", "cancelled"] {
            let file = base.appending(path: scenario + ".txt")
            let report = RunCheckReport(file: file)
            var closed = false
            await prepareInstanceCheck(config: try config(invalid: scenario == "configuration"), sleep: { _ in
                if scenario == "cancelled" { throw CancellationError() }
                if scenario == "sleep" { throw CocoaError(.fileReadUnknown) }
            }, close: {
                closed = true
                report.write("closed")
            }, fail: { report.fail($0) })
            #expect(!closed)
            #expect(try String(contentsOf: file, encoding: .utf8) == "error check-\(scenario)\n")
            report.write("closed")
            #expect(try String(contentsOf: file, encoding: .utf8) == "error check-\(scenario)\n")
        }
    }

    @Test func successfulCheckPreparationCloses() async throws {
        var closed = false
        var failed = false
        await prepareInstanceCheck(config: try config(), sleep: { _ in }, close: { closed = true }, fail: { _ in failed = true })
        #expect(closed)
        #expect(!failed)
    }
}
