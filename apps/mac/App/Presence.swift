import DeliaCore
import Foundation
import SwiftUI

/// `shared/config/presence.json`: the mascot and island timings (Mac design 6).
struct PresenceConfig: Decodable, Sendable {
    let waveFps: Int
    let levelIntervalMs: Int
    let blinkMinMs: Int
    let blinkMaxMs: Int
    let blinkMs: Int
    let readySpinMs: Int
    let readyCheckMs: Int
    let readyHideMs: Int
    let mascotPoints: Double
    func validate() throws {
        guard waveFps > 0, levelIntervalMs > 0, blinkMinMs > 0, blinkMaxMs >= blinkMinMs, blinkMs > 0, readySpinMs > 0,
              readyCheckMs >= readySpinMs, readyHideMs >= readyCheckMs, mascotPoints > 0 else { throw CaptureRuleError.invalid }
    }
}

/// `shared/brand/tokens/delia-colours.json`: the brand's colour tokens, bundled straight from `shared/`.
struct BrandColours: Decodable, Sendable {
    struct Mode: Decodable, Sendable { let bg, surface, text, muted, recording, success, accent: String }
    struct Brand: Decodable, Sendable { let coral, peach, eyes: String }
    struct Tokens: Decodable, Sendable { let dark: Mode; let light: Mode; let brand: Brand }
    let tokens: Tokens
}

/// `#RRGGBB` to a colour; a token that is not six hex digits is a configuration fault.
func hexColor(_ text: String) -> Color {
    guard text.count == 7, text.hasPrefix("#"), text.dropFirst().allSatisfy(\.isHexDigit),
          let value = UInt32(text.dropFirst(), radix: 16) else { preconditionFailure("colour token") }
    return Color(red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255, blue: Double(value & 0xff) / 255)
}
