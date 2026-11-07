import CoreGraphics
import Foundation
import Testing

private let brand = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "shared/brand/mascot")
private func art(_ name: String) throws -> MascotArt { try MascotArt.parse(try String(contentsOf: brand.appending(path: name + ".svg"), encoding: .utf8)) }

// docs/brand/identity.md, The mascot
@Test func baseArtHasOneBodyTwoEyesTwoStopsAndTheWaveGuide() throws {
    let base = try art("delia-base")
    #expect(base.viewBox == CGRect(x: 0, y: 0, width: 128, height: 128))
    #expect(base.path(id: "body")?.commands.count == 7 && base.path(id: "bottom-wave")?.commands.count == 4)
    #expect(base.circles.map(\.center) == [CGPoint(x: 48, y: 72), CGPoint(x: 80, y: 72)] && base.circles.allSatisfy { $0.radius == 4.5 })
    #expect(base.stops == [SVGStop(offset: 0, color: "#FF8575"), SVGStop(offset: 1, color: "#FFC49B")])
    #expect(try art("delia-recording").groupTransform == SVGTransform(translate: CGPoint(x: 4, y: 10), scale: 0.9375))
    #expect(try art("delia-ready").path(cls: "check")?.commands.count == 3)
}

// docs/brand/identity.md, Listening: the wave replaces the bottom segment and the shape stays closed
@Test func waveReplacesTheBottomSegmentScaledByLevelAndKeepsTheShapeClosed() throws {
    let base = try art("delia-base")
    let body = base.path(id: "body")!.commands, wave = base.path(id: "bottom-wave")!.commands
    #expect(bodyWithWave(body, wave: wave, level: 0) == body)
    let half = bodyWithWave(body, wave: wave, level: 0.5)
    #expect(half.count == 9 && half.last == .close)
    guard case .cubic(_, _, let first) = half[4], case .cubic(_, _, let middle) = half[5], case .cubic(_, _, let end) = half[6] else { Issue.record("wave order"); return }
    #expect(first == CGPoint(x: 78.23, y: 113) && middle == CGPoint(x: 49.77, y: 107) && end == CGPoint(x: 21.32, y: 110))
    #expect(throws: SVGError.self) { try MascotArt.parse("<svg viewBox=\"0 0 1 1\"><path d=\"m1 1\"/></svg>") }
    #expect(throws: SVGError.self) { try MascotArt.parse("<svg viewBox=\"0 0 1 1\"><path d=\"M1 1 A 1 1 0 0 0 2 2\"/></svg>") }
}
