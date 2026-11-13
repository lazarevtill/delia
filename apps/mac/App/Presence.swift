import DeliaCore
import Foundation
import SwiftUI

/// `shared/config/presence.json`: the mascot and island timings (Mac design 6).
struct PresenceConfig: Decodable, Sendable, Equatable {
    let waveFps: Int
    let levelIntervalMs: Int
    let blinkMinMs: Int
    let blinkMaxMs: Int
    let blinkMs: Int
    let readySpinMs: Int
    let readyCheckMs: Int
    let readyHideMs: Int
    /// The island's hover card fades in and out over this; Reduce Motion shows it at once.
    let hoverCardTransitionMs: Int
    /// The Home screen's "Ready." fades out over this; Reduce Motion hides it at once.
    let readyFadeMs: Int
    let mascotPoints: Double
    /// The island's open card is at least this wide, so a screen without a notch has room for its buttons.
    let hoverCardMinWidthPoints: Double
    func validate() throws {
        // The level is read no faster than the wave may redraw (docs/brand/motion.md).
        guard waveFps > 0, levelIntervalMs > 0, Double(levelIntervalMs) >= 1000 / Double(waveFps), blinkMinMs > 0, blinkMaxMs >= blinkMinMs,
              blinkMs > 0, readySpinMs > 0, readyCheckMs >= readySpinMs, readyHideMs >= readyCheckMs, hoverCardTransitionMs > 0, readyFadeMs > 0,
              mascotPoints > 0, hoverCardMinWidthPoints > 0 else { throw CaptureRuleError.invalid }
    }
}

/// `shared/brand/tokens/delia-colours.json`: the brand's colour tokens, bundled straight from `shared/`.
struct BrandColours: Decodable, Sendable, Equatable {
    struct Mode: Decodable, Sendable, Equatable { let bg, surface, text, muted, recording, success, accent: String }
    struct Brand: Decodable, Sendable, Equatable { let coral, peach, eyes: String }
    struct Tokens: Decodable, Sendable, Equatable { let dark: Mode; let light: Mode; let brand: Brand }
    let tokens: Tokens
    /// Every token is `#RRGGBB`, so drawing never meets one `hexColor` cannot read.
    func validate() throws {
        let modes = [tokens.dark, tokens.light].flatMap { [$0.bg, $0.surface, $0.text, $0.muted, $0.recording, $0.success, $0.accent] }
        guard (modes + [tokens.brand.coral, tokens.brand.peach, tokens.brand.eyes]).allSatisfy(isHexColour) else { throw CaptureRuleError.invalid }
    }
    /// The tokens of the window's appearance.
    func mode(_ scheme: ColorScheme) -> Mode { scheme == .dark ? tokens.dark : tokens.light }
}

/// The mascot's art, the brand colours and the presence timings, read once at startup (Mac design 6).
struct MascotResources: Sendable {
    let art: MascotArtSet
    let colours: BrandColours
    let presence: PresenceConfig
    /// A missing, unreadable or invalid file is `StartupFailure.checkConfiguration`.
    static func load(_ bundle: Bundle) throws -> MascotResources {
        func json<T: Decodable>(_ name: String) throws -> T {
            guard let url = bundle.url(forResource: name, withExtension: "json") else { throw CocoaError(.fileNoSuchFile) }
            return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
        }
        do {
            let loaded = MascotResources(art: try .load(bundle), colours: try json("delia-colours"), presence: try json("presence"))
            try loaded.colours.validate(); try loaded.presence.validate()
            guard loaded.art.base.stops.allSatisfy({ isHexColour($0.color) }) else { throw CaptureRuleError.invalid }
            return loaded
        } catch { throw StartupFailure.checkConfiguration }
    }
}

func isHexColour(_ text: String) -> Bool { text.wholeMatch(of: /#[0-9A-Fa-f]{6}/) != nil }

/// `#RRGGBB` to a colour; a token that is not six hex digits is a configuration fault, rejected at startup.
func hexColor(_ text: String) -> Color {
    guard isHexColour(text), let value = UInt32(text.dropFirst(), radix: 16) else { preconditionFailure("colour token") }
    return Color(red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255, blue: Double(value & 0xff) / 255)
}
