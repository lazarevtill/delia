// A small reader of the mascot SVGs (docs/brand/identity.md, Mac design 6): absolute path data (M L H V C S Q Z),
// circles and gradient stops. It reads only what the brand files use; anything else is a parse error, never a guess.

import CoreGraphics
import Foundation

enum PathCommand: Equatable, Sendable {
    case move(CGPoint)
    case line(CGPoint)
    case quad(control: CGPoint, to: CGPoint)
    case cubic(control1: CGPoint, control2: CGPoint, to: CGPoint)
    case close
}
struct SVGCircle: Equatable, Sendable { var center: CGPoint; var radius: CGFloat; var fill: String?; var opacity: Double }
struct SVGStop: Equatable, Sendable { var offset: Double; var color: String }
struct SVGPath: Equatable, Sendable { var id: String?; var cls: String?; var commands: [PathCommand]; var fill: String?; var stroke: String?; var strokeWidth: CGFloat? }
struct SVGTransform: Equatable, Sendable { var translate = CGPoint.zero; var scale: CGFloat = 1 }
enum SVGError: Error, Equatable { case syntax(String) }

struct MascotArt: Equatable, Sendable {
    var viewBox: CGRect
    var paths: [SVGPath]
    var circles: [SVGCircle]
    var stops: [SVGStop]
    /// The transform of the one `<g transform=…>`, identity when there is none.
    var groupTransform = SVGTransform()

    func path(id: String) -> SVGPath? { paths.first { $0.id == id } }
    func path(cls: String) -> SVGPath? { paths.first { $0.cls == cls } }

    static func parse(_ svg: String) throws -> MascotArt {
        var art = MascotArt(viewBox: .zero, paths: [], circles: [], stops: [])
        var sawTransform = false
        for chunk in svg.split(separator: "<") {
            let tag = chunk.prefix { !$0.isWhitespace && $0 != ">" && $0 != "/" }
            let attributes = try Self.attributes(String(chunk.dropFirst(tag.count)))
            if tag != "g", attributes["transform"] != nil { throw SVGError.syntax("transform on " + tag) }
            switch tag {
            case "svg":
                let parts = try Self.numbers(attributes["viewBox"] ?? "")
                guard parts.count == 4 else { throw SVGError.syntax("viewBox") }
                art.viewBox = CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
            case "path":
                if attributes["display"] == "none" && attributes["id"] != "bottom-wave" { continue }
                art.paths.append(SVGPath(id: attributes["id"], cls: attributes["class"], commands: try Self.commands(attributes["d"] ?? ""),
                    fill: attributes["fill"], stroke: attributes["stroke"], strokeWidth: try attributes["stroke-width"].map { try Self.number($0) }))
            case "circle":
                art.circles.append(SVGCircle(center: CGPoint(x: try Self.number(attributes["cx"] ?? ""), y: try Self.number(attributes["cy"] ?? "")),
                    radius: try Self.number(attributes["r"] ?? ""), fill: attributes["fill"],
                    opacity: try attributes["opacity"].map { try Self.number($0) } ?? 1))
            case "stop":
                art.stops.append(SVGStop(offset: try attributes["offset"].map { try Self.number($0) } ?? 0, color: attributes["stop-color"] ?? ""))
            case "g":
                if let transform = attributes["transform"] {
                    guard !sawTransform else { throw SVGError.syntax("second transform") }
                    art.groupTransform = try Self.transform(transform); sawTransform = true
                }
            default: break
            }
        }
        guard !art.paths.isEmpty, art.viewBox.width > 0 else { throw SVGError.syntax("empty") }
        return art
    }

    /// `name="value"` pairs of one tag; single quotes are not used by the brand files.
    static func attributes(_ text: String) throws -> [String: String] {
        var result: [String: String] = [:]
        var rest = Substring(text)
        while let equals = rest.firstIndex(of: "=") {
            let name = rest[..<equals].split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
            rest = rest[rest.index(after: equals)...]
            guard rest.first == "\"", let close = rest.dropFirst().firstIndex(of: "\"") else { throw SVGError.syntax("attribute " + name) }
            result[name] = String(rest[rest.index(after: rest.startIndex)..<close])
            rest = rest[rest.index(after: close)...]
            if rest.hasPrefix(">") || rest.hasPrefix("/>") { break }
        }
        return result
    }
    static func number(_ text: String) throws -> CGFloat {
        guard let value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw SVGError.syntax("number " + text) }
        return CGFloat(value)
    }
    static func numbers(_ text: String) throws -> [CGFloat] {
        try text.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map { try number(String($0)) }
    }
    /// `translate(x y)`, `scale(s)` or `translate(x y) scale(s)`, the only forms the brand files use; the view applies
    /// them in that order, so any other list is an error.
    static func transform(_ text: String) throws -> SVGTransform {
        var result = SVGTransform(), names: [String] = []
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "(") {
            guard let close = rest[open...].firstIndex(of: ")") else { throw SVGError.syntax("transform") }
            let name = rest[..<open].trimmingCharacters(in: .whitespaces), values = try numbers(String(rest[rest.index(after: open)..<close]))
            switch (name, values.count) {
            case ("translate", 2): result.translate = CGPoint(x: values[0], y: values[1])
            case ("scale", 1): result.scale = values[0]
            default: throw SVGError.syntax("transform " + name)
            }
            names.append(name)
            rest = rest[rest.index(after: close)...]
        }
        guard rest.allSatisfy(\.isWhitespace), ["translate", "scale", "translate scale"].contains(names.joined(separator: " ")) else {
            throw SVGError.syntax("transform")
        }
        return result
    }
    /// Absolute commands only (the brand files use no relative ones); H, V and S are expanded here.
    static func commands(_ d: String) throws -> [PathCommand] {
        var out: [PathCommand] = []
        var current = CGPoint.zero, lastControl: CGPoint?
        var buffer = "", command: Character?
        func flush() throws {
            guard let c = command else { return }
            let v = try numbers(buffer)
            func point(_ i: Int) -> CGPoint { CGPoint(x: v[i], y: v[i + 1]) }
            switch c {
            case "M": guard v.count == 2 else { throw SVGError.syntax("M") }; current = point(0); out.append(.move(current)); lastControl = nil
            case "L": guard v.count == 2 else { throw SVGError.syntax("L") }; current = point(0); out.append(.line(current)); lastControl = nil
            case "H": guard v.count == 1 else { throw SVGError.syntax("H") }; current.x = v[0]; out.append(.line(current)); lastControl = nil
            case "V": guard v.count == 1 else { throw SVGError.syntax("V") }; current.y = v[0]; out.append(.line(current)); lastControl = nil
            case "Q": guard v.count == 4 else { throw SVGError.syntax("Q") }; out.append(.quad(control: point(0), to: point(2))); current = point(2); lastControl = nil
            case "C":
                guard v.count == 6 else { throw SVGError.syntax("C") }
                out.append(.cubic(control1: point(0), control2: point(2), to: point(4))); lastControl = point(2); current = point(4)
            case "S":
                guard v.count == 4 else { throw SVGError.syntax("S") }
                let reflected = lastControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                out.append(.cubic(control1: reflected, control2: point(0), to: point(2))); lastControl = point(0); current = point(2)
            case "Z": guard v.isEmpty else { throw SVGError.syntax("Z") }; out.append(.close); lastControl = nil
            default: throw SVGError.syntax("command " + String(c))
            }
            buffer = ""
        }
        for ch in d {
            if "MLHVCSQZ".contains(ch) { try flush(); command = ch } else { buffer.append(ch) }
        }
        try flush()
        guard out.first.map({ if case .move = $0 { true } else { false } }) == true else { throw SVGError.syntax("start") }
        return out
    }
}

/// The three brand files the mascot needs, read once at launch.
struct MascotArtSet: Sendable, Equatable {
    let base: MascotArt
    let recording: MascotArt
    let ready: MascotArt
    static func load(_ bundle: Bundle) throws -> MascotArtSet {
        func read(_ name: String) throws -> MascotArt {
            guard let url = bundle.url(forResource: name, withExtension: "svg") else { throw CocoaError(.fileNoSuchFile) }
            return try MascotArt.parse(String(contentsOf: url, encoding: .utf8))
        }
        return MascotArtSet(base: try read("delia-base"), recording: try read("delia-recording"), ready: try read("delia-ready"))
    }
}

/// A closed body whose straight bottom segment is the wave at `level` 0…1 (identity.md, Listening): the wave's control
/// points move away from the baseline by `level` times their drawn offset. The silhouette stays one closed shape.
func bodyWithWave(_ body: [PathCommand], wave: [PathCommand], level: CGFloat) -> [PathCommand] {
    // The bottom segment is the longest horizontal line; the wave path runs the other way, so it is reversed.
    var bottom: (index: Int, from: CGPoint, to: CGPoint)?
    var current = CGPoint.zero
    for (i, c) in body.enumerated() {
        switch c {
        case .move(let p): current = p
        case .line(let p):
            if p.y == current.y, abs(p.x - current.x) > bottom.map({ abs($0.to.x - $0.from.x) }) ?? 0 { bottom = (i, current, p) }
            current = p
        case .quad(_, let to): current = to
        case .cubic(_, _, let to): current = to
        case .close: break
        }
    }
    guard let segment = bottom, level > 0 else { return body }
    var segments: [(c1: CGPoint, c2: CGPoint, to: CGPoint)] = [], points: [CGPoint] = []
    for c in wave {
        switch c {
        case .move(let p): points = [p]
        case .cubic(let c1, let c2, let to): segments.append((c1, c2, to)); points.append(to)
        default: break
        }
    }
    // A wave that does not span exactly that segment would tear the outline, so the body stays as it is.
    guard !segments.isEmpty, segments.count + 1 == points.count, points.first == segment.to, points.last == segment.from else { return body }
    func lift(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: segment.from.y + (p.y - segment.from.y) * level) }
    var replacement: [PathCommand] = []
    for i in segments.indices.reversed() {
        replacement.append(.cubic(control1: lift(segments[i].c2), control2: lift(segments[i].c1), to: lift(points[i])))
    }
    var out = body
    out.replaceSubrange(segment.index...segment.index, with: replacement)
    return out
}

extension CGMutablePath {
    func add(_ commands: [PathCommand], transform t: CGAffineTransform) {
        for c in commands {
            switch c {
            case .move(let p): move(to: p, transform: t)
            case .line(let p): addLine(to: p, transform: t)
            case .quad(let control, let to): addQuadCurve(to: to, control: control, transform: t)
            case .cubic(let c1, let c2, let to): addCurve(to: to, control1: c1, control2: c2, transform: t)
            case .close: closeSubpath()
            }
        }
    }
}
