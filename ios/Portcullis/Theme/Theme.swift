import SwiftUI
import UIKit

/// Semantic color tokens (ported from the Expo app's `theme/palette.ts`). Every token defines a
/// light and a dark value; views never hard-code colors.
extension Color {
  static let background = dynamic(0xF5F6F1, 0x0D1310)
  static let card = dynamic(0xFFFFFF, 0x17211C)
  static let ink = dynamic(0x193C31, 0xE4EEE8)
  /// 5.2:1 on `background`, 5.6:1 on `card` (WCAG AA).
  static let muted = dynamic(0x5C6B62, 0x9BAAA1)
  static let accent = dynamic(0x216F50, 0x5CC896)
  /// Text and icons drawn on `accent`, `danger`, `protection` and `protectionAlert`.
  static let onAccent = dynamic(0xFFFFFF, 0x04140C)
  static let accentSoft = dynamic(0xE8EFD9, 0x1D3328)
  static let protection = dynamic(0x174638, 0x174638)
  static let protectionAlert = dynamic(0x9B581A, 0x7E4513)
  static let protectionEyebrow = Color(hex: 0xDBE9B2)
  static let protectionCopy = Color(hex: 0xF6F8F6)
  static let protectionGlass = Color.white.opacity(0.22)
  static let alert = dynamic(0xFFF0D7, 0x33261A)
  static let alertInk = dynamic(0x9B581A, 0xF2B06B)
  static let preySolid = Color(hex: 0xFF9F0A)
  static let border = dynamic(0xE0E6DB, 0x2A3631)
  static let danger = dynamic(0xA12D34, 0xFF7B7F)
  static let placeholder = dynamic(0x76837B, 0x6F7C75)
  static let skeleton = dynamic(0xDCE3DC, 0x26302B)
  static let warningInk = dynamic(0x8F4D00, 0xFFB547)
  static let warningSoft = dynamic(0xFF9F0A, 0xFF9F0A, lightAlpha: 0.15, darkAlpha: 0.2)
  static let errorSoft = dynamic(0xA12D34, 0xFF7B7F, lightAlpha: 0.10, darkAlpha: 0.18)
  static let tintSoft = dynamic(0x216F50, 0x5CC896, lightAlpha: 0.12, darkAlpha: 0.2)
  static let separator = dynamic(0x000000, 0xFFFFFF, lightAlpha: 0.1, darkAlpha: 0.12)
  /// Media surfaces (video letterbox, frame overlays) stay dark in both schemes.
  static let media = dynamic(0x0B1B14, 0x050B08)
  static let onMedia = Color.white
  static let mediaScrim = Color.black.opacity(0.55)
  static let mediaGlass = Color.white.opacity(0.28)
  static let mediaTrack = Color.white.opacity(0.35)
  /// Detection boxes, filmstrip and track: a cat without prey, and a cat with prey.
  static let detectionCat = Color(hex: 0x34D27B)
  static let detectionCatLabel = Color(hex: 0x0A7A49)
  static let detectionPrey = Color(hex: 0xFF9F0A)
  static let detectionPreyLabel = Color(hex: 0xB35F00)
  static let detectionNone = dynamic(0xC7CCD4, 0x767680, lightAlpha: 0.5, darkAlpha: 0.36)

  init(hex: UInt32, alpha: Double = 1) {
    self.init(
      .sRGB,
      red: Double((hex >> 16) & 0xff) / 255,
      green: Double((hex >> 8) & 0xff) / 255,
      blue: Double(hex & 0xff) / 255,
      opacity: alpha
    )
  }

  static func dynamic(_ light: UInt32, _ dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) -> Color {
    Color(
      uiColor: UIColor { traits in
        let (hex, alpha) = traits.userInterfaceStyle == .dark ? (dark, darkAlpha) : (light, lightAlpha)
        return UIColor(
          red: CGFloat((hex >> 16) & 0xff) / 255,
          green: CGFloat((hex >> 8) & 0xff) / 255,
          blue: CGFloat(hex & 0xff) / 255,
          alpha: alpha
        )
      })
  }
}

/// Tones of feature icons, notices and titles.
enum Tone {
  case accent, success, warning, error, neutral

  /// Gradient (start, end) of feature icons; legible in both schemes.
  var gradient: [Color] {
    switch self {
    case .accent, .success: return [Color(hex: 0x0A8550), Color(hex: 0x087A80)]
    case .warning: return [Color(hex: 0xB35F00), Color(hex: 0xA8380B)]
    case .error: return [Color(hex: 0xD02F25), Color(hex: 0xA3241C)]
    case .neutral: return [Color(hex: 0x6B6B74), Color(hex: 0x52525B)]
    }
  }

  var ink: Color {
    switch self {
    case .accent, .success: return .accent
    case .warning: return .warningInk
    case .error: return .danger
    case .neutral: return .muted
    }
  }

  var soft: Color {
    switch self {
    case .accent, .success: return .tintSoft
    case .warning: return .warningSoft
    case .error: return .errorSoft
    case .neutral: return Color.secondary.opacity(0.12)
    }
  }
}

/// Spacing on a 16 pt base (8 pt half steps for tight pairs).
enum Space {
  static let xs: CGFloat = 4
  static let s: CGFloat = 8
  static let m: CGFloat = 16
  static let l: CGFloat = 24
  static let xl: CGFloat = 32
  static let xxl: CGFloat = 48
}

enum Radius {
  static let s: CGFloat = 10
  static let m: CGFloat = 16
  static let l: CGFloat = 24
}
