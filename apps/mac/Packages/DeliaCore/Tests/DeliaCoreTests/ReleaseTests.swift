// The Mac's release list over `shared/fixtures/updates/lists.json` (docs/specs/updates.md, section Fixtures).
import DeliaCore
import Foundation
import Testing

private let file = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }.appending(path: "shared/fixtures/updates/lists.json")
private func list(_ version: String) -> Data {
    Data(#"{"version":"\#(version)","macos-arm64":{"file":"a.dmg","size":1,"sha256":"\#(String(repeating: "0", count: 64))"}}"#.utf8)
}

// spec: updates R2
@Test func onlyAListWithAPlainDiskImageNamesARelease() throws {
    let fixture = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    let cases = try #require(fixture["macLists"] as? [[String: Any]])
    #expect(cases.count >= 8)
    for item in cases {
        let name = try #require(item["name"] as? String), data = try JSONSerialization.data(withJSONObject: #require(item["list"]))
        #expect(Release(list: data)?.version == item["version"] as? String, "\(name)")
    }
    #expect(Release(list: Data("<html>".utf8)) == nil)
    // Windows' signed list is no Mac's.
    let windows = try #require((fixture["lists"] as? [[String: Any]])?.first?["list"])
    #expect(Release(list: try JSONSerialization.data(withJSONObject: windows)) == nil)
}

// spec: updates R2
@Test func onlyAHigherVersionIsNewer() throws {
    let fixture = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    let cases = try #require(fixture["versions"] as? [[String: Any]])
    #expect(!cases.isEmpty)
    for item in cases {
        let release = try #require(item["release"] as? String), running = try #require(item["running"] as? String)
        #expect(try #require(Release(list: list(release))).newer(than: running) == item["newer"] as? Bool, "\(release) over \(running)")
    }
}
