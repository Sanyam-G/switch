import AppKit
import SwiftUI

/// Switch's colours, warm like its website and icon instead of system white and grey. Everything the picker and the
/// Settings, About and onboarding windows paint comes from here, each with a light and a dark value and a stronger
/// one under Increase Contrast. The accent stays the user's choice (Settings > Appearance > Accent).
enum Theme {
    /// The website's palette (switch-dev.sanyamgarg.com) and its dark counterparts, the same warm hues deepened toward
    /// espresso. Dark values stay red-brown (hue 340 to 15), never purple.
    private enum Palette {
        static let mauve: UInt32 = 0xEDE3E1      // the website's page
        static let surface: UInt32 = 0xF7F1EF    // the website's cards
        static let ink: UInt32 = 0x2B1E24        // the website's text
        static let inkSoft: UInt32 = 0x5A444A    // secondary text: AA on mauve, surface, the picker and its selection
        static let inkFaint: UInt32 = 0x705C63   // tertiary text, still AA on mauve and surface
        static let rose: UInt32 = 0xC08679       // from the icon
        static let cream: UInt32 = 0xEFE4CF      // from the icon
        static let mulberry: UInt32 = 0x4E3842   // the website's band
        static let pickerMauve: UInt32 = 0xE4D5D1 // a step deeper than mauve, since the material under it is near white
        static let field: UInt32 = 0xFCF9F8

        static let espresso: UInt32 = 0x261E20   // dark page
        static let espressoRaised: UInt32 = 0x32282A
        static let fieldDark: UInt32 = 0x3C3134
        static let pickerEspresso: UInt32 = 0x2A2023
        static let shadowWine: UInt32 = 0x140C0E
        static let linen: UInt32 = 0xF3EAE7      // dark text
        static let linenSoft: UInt32 = 0xD9CAC6
        static let linenFaint: UInt32 = 0xA59491

        static let inkContrast: UInt32 = 0x1A1014
        static let inkSoftContrast: UInt32 = 0x3F2E34
        static let linenContrast: UInt32 = 0xFFFBFA
        static let linenSoftContrast: UInt32 = 0xEDE3E0
    }

    // MARK: Text

    static let textNS = nsColor(light: .hex(Palette.ink), dark: .hex(Palette.linen),
                                lightContrast: .hex(Palette.inkContrast), darkContrast: .hex(Palette.linenContrast))
    static let textSecondaryNS = nsColor(light: .hex(Palette.inkSoft), dark: .hex(Palette.linenSoft),
                                         lightContrast: .hex(Palette.inkSoftContrast), darkContrast: .hex(Palette.linenSoftContrast))
    /// Build stamps, placeholders, separators and empty-state glyphs.
    static let textTertiaryNS = nsColor(light: .hex(Palette.inkFaint), dark: .hex(Palette.linenFaint),
                                        lightContrast: .hex(Palette.inkSoft), darkContrast: .hex(Palette.linenSoft))
    static let text = Color(nsColor: textNS)
    static let textSecondary = Color(nsColor: textSecondaryNS)
    static let textTertiary = Color(nsColor: textTertiaryNS)

    // MARK: Windows (Settings, About, onboarding)

    static let windowBackgroundNS = nsColor(light: .hex(Palette.mauve), dark: .hex(Palette.espresso))
    static let windowBackground = Color(nsColor: windowBackgroundNS)
    static let cardFill = color(light: .hex(Palette.surface), dark: .hex(Palette.espressoRaised))
    static let cardStroke = color(light: .hex(Palette.ink, alpha: 0.10), dark: .hex(Palette.linen, alpha: 0.07),
                                  lightContrast: .hex(Palette.ink, alpha: 0.35), darkContrast: .hex(Palette.linen, alpha: 0.30))
    /// Text fields on a card, like the hotkey recorders.
    static let fieldNS = nsColor(light: .hex(Palette.field), dark: .hex(Palette.fieldDark))
    static let fieldStrokeNS = nsColor(light: .hex(Palette.ink, alpha: 0.14), dark: .hex(Palette.linen, alpha: 0.12),
                                       lightContrast: .hex(Palette.ink, alpha: 0.40), darkContrast: .hex(Palette.linen, alpha: 0.35))
    /// Pills and other small fills on a card or the window.
    static let subtleFill = color(light: .hex(Palette.ink, alpha: 0.06), dark: .hex(Palette.linen, alpha: 0.08),
                                  lightContrast: .hex(Palette.ink, alpha: 0.12), darkContrast: .hex(Palette.linen, alpha: 0.16))
    /// The Background setting's sample desktop: the website's band through the icon's rose to its cream.
    static let previewGradient = [Color(nsColor: .hex(Palette.mulberry)), Color(nsColor: .hex(Palette.rose)),
                                  Color(nsColor: .hex(Palette.cream))]

    /// Paints a titled window's background, title bar included, in the theme.
    static func style(_ window: NSWindow) {
        window.backgroundColor = windowBackgroundNS
        window.titlebarAppearsTransparent = true
    }

    // MARK: Picker

    /// Laid over the picker's material, so the light theme reads warm instead of white. How much depends on the
    /// Background setting: Thin keeps the most desktop showing through.
    static let pickerTint = color(light: .hex(Palette.pickerMauve), dark: .hex(Palette.pickerEspresso))
    static func pickerTintOpacity(_ blur: SwitchPreferences.BackgroundBlur, increasedContrast: Bool) -> Double {
        let base: Double = switch blur {
        case .light: 0.62
        case .medium: 0.74
        case .heavy: 0.86
        }
        return min(base + (increasedContrast ? 0.18 : 0), 0.96)
    }
    /// Behind a thumbnail or icon.
    static let thumbnailWell = color(light: .hex(Palette.mulberry, alpha: 0.10), dark: .hex(Palette.shadowWine, alpha: 0.35))
    static let hintStrip = color(light: .hex(Palette.mulberry, alpha: 0.07), dark: .hex(Palette.shadowWine, alpha: 0.30),
                                 lightContrast: .hex(Palette.mulberry, alpha: 0.14), darkContrast: .hex(Palette.shadowWine, alpha: 0.50))
    static let keyCap = color(light: .hex(Palette.ink, alpha: 0.09), dark: .hex(Palette.linen, alpha: 0.12),
                              lightContrast: .hex(Palette.ink, alpha: 0.18), darkContrast: .hex(Palette.linen, alpha: 0.22))
    static let rowHover = color(light: .hex(Palette.ink, alpha: 0.06), dark: .hex(Palette.linen, alpha: 0.07))

    // MARK: -

    private static func color(light: NSColor, dark: NSColor, lightContrast: NSColor? = nil, darkContrast: NSColor? = nil) -> Color {
        Color(nsColor: nsColor(light: light, dark: dark, lightContrast: lightContrast, darkContrast: darkContrast))
    }

    private static func nsColor(light: NSColor, dark: NSColor, lightContrast: NSColor? = nil, darkContrast: NSColor? = nil) -> NSColor {
        NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
            case .darkAqua: dark
            case .accessibilityHighContrastDarkAqua: darkContrast ?? dark
            case .accessibilityHighContrastAqua: lightContrast ?? light
            default: light
            }
        }
    }
}

extension View {
    /// The theme's text colour for .primary below this view. Secondary and tertiary text name Theme.textSecondary and
    /// Theme.textTertiary: a hierarchical .secondary is only .primary at a lower opacity, which misses AA on the tints.
    func themedText() -> some View {
        foregroundStyle(Theme.text)
    }
}

private extension NSColor {
    static func hex(_ rgb: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255, alpha: alpha)
    }
}
