import CoreGraphics
import Foundation
import Testing

// The mascot's reader replays `shared/fixtures/mascot/art.json`, as Windows does (docs/brand/identity.md, The mascot).
private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
private func art(_ file: String) throws -> MascotArt {
    try MascotArt.parse(try String(contentsOf: root.appending(path: "shared/brand/mascot/" + file), encoding: .utf8))
}

private struct ArtFixture: Decodable {
    struct Count: Decodable { let id: String?; let `class`: String?; let commands: Int }
    struct Circle: Decodable { let center: [CGFloat]; let radius: CGFloat }
    struct Stop: Decodable { let offset: Double; let color: String }
    struct Transform: Decodable { let translate: [CGFloat]; let scale: CGFloat }
    struct File: Decodable {
        let file: String, pathCount: Int, viewBox: [CGFloat]?, paths: [Count]?, classes: [Count]?, circles: [Circle]?, stops: [Stop]?
        let transform: Transform?
    }
    struct Named: Decodable { let name: String; let svg: String }
    struct Read: Decodable { let transform: String; let translate: [CGFloat]; let scale: CGFloat }
    struct Wave: Decodable { let name: String; let level: CGFloat; let commands: Int; let ends: [[CGFloat]]? }
    let files: [File], errors: [Named], transforms: [Read], badTransforms: [String], waves: [Wave]
    static func read() throws -> ArtFixture {
        try JSONDecoder().decode(ArtFixture.self, from: Data(contentsOf: root.appending(path: "shared/fixtures/mascot/art.json")))
    }
}
private func point(_ pair: [CGFloat]) -> CGPoint { CGPoint(x: pair[0], y: pair[1]) }
private func close(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) < 1e-9 && abs(a.y - b.y) < 1e-9 }

// docs/brand/identity.md, The mascot: the brand files as the reader reads them
@Test func theBrandFilesReadAsTheFixtureSays() throws {
    for file in try ArtFixture.read().files {
        let read = try art(file.file), name = file.file
        #expect(read.paths.count == file.pathCount, "\(name)")
        if let box = file.viewBox { #expect(read.viewBox == CGRect(x: box[0], y: box[1], width: box[2], height: box[3]), "\(name)") }
        for path in file.paths ?? [] { #expect(read.path(id: path.id ?? "")?.commands.count == path.commands, "\(name) #\(path.id ?? "")") }
        for path in file.classes ?? [] { #expect(read.path(cls: path.class ?? "")?.commands.count == path.commands, "\(name) .\(path.class ?? "")") }
        if let circles = file.circles {
            #expect(read.circles.count == circles.count && zip(read.circles, circles).allSatisfy { close($0.center, point($1.center)) && $0.radius == $1.radius },
                    "\(name)")
        }
        if let stops = file.stops { #expect(read.stops == stops.map { SVGStop(offset: $0.offset, color: $0.color) }, "\(name)") }
        if let transform = file.transform {
            #expect(close(read.groupTransform.translate, point(transform.translate)) && read.groupTransform.scale == transform.scale, "\(name)")
        }
    }
}

// docs/brand/identity.md, Mac: anything the reader does not read is an error, and a group transform is a translate, a scale
// or both in that order
@Test func anythingTheReaderDoesNotReadIsAnError() throws {
    let fixture = try ArtFixture.read()
    for error in fixture.errors { #expect(throws: SVGError.self, "\(error.name)") { try MascotArt.parse(error.svg) } }
    func svg(_ transform: String) -> String { "<svg viewBox=\"0 0 1 1\"><g transform=\"\(transform)\"><path d=\"M0 0Z\"/></g></svg>" }
    for read in fixture.transforms {
        let transform = try MascotArt.parse(svg(read.transform)).groupTransform
        #expect(close(transform.translate, point(read.translate)) && transform.scale == read.scale, "\(read.transform)")
    }
    for bad in fixture.badTransforms { #expect(throws: SVGError.self, "\(bad)") { try MascotArt.parse(svg(bad)) } }
}

// docs/brand/identity.md, Listening: the wave replaces the bottom segment, scaled by the level, and the shape stays closed
@Test func theWaveReplacesTheBottomSegmentScaledByTheLevel() throws {
    let base = try art("delia-base.svg")
    let body = try #require(base.path(id: "body")).commands, wave = try #require(base.path(id: "bottom-wave")).commands
    for test in try ArtFixture.read().waves {
        let shaped = bodyWithWave(body, wave: wave, level: test.level)
        #expect(shaped.count == test.commands && shaped.last == .close, "\(test.name)")
        if (test.ends ?? []).isEmpty { #expect(shaped == body, "\(test.name)") }
        for (at, end) in (test.ends ?? []).enumerated() {
            guard case .cubic(_, _, let to) = shaped[4 + at] else { Issue.record("\(test.name): command \(4 + at) is not a curve"); continue }
            #expect(close(to, point(end)), "\(test.name)")
        }
    }
}
