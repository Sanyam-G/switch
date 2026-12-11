import AppKit
import SwiftUI

/// Switch's colours. Light mode is warm like the website and icon instead of system white and grey; dark mode keeps
/// the system's own dark window, cards and text, with at most a faint warm cast on the picker. Everything the picker
/// and the Settings, About and onboarding windows paint comes from here, with a stronger light value under Increase
/// Contrast (the system colours handle it in dark). The accent stays the user's choice (Settings > Appearance > Accent).
enum Theme {
    /// The website's palette (switch-dev.sanyamgarg.com) and a few steps of it for text and fields.
    private enum Palette {
        static let mauve: UInt32 = 0xEDE3E1      // the website's page
        static let surface: UInt32 = 0xF7F1EF    // the website's cards
        static let ink: UInt32 = 0x2B1E24        // the website's text
        static let inkSoft: UInt32 = 0x5A444A    // secondary text: AA on mauve, surface, the picker and its selection
        static let inkFaint: UInt32 = 0x705C63   // tertiary text, still AA on mauve and surface
        static let rose: UInt32 = 0xC08679       // from the icon
        static let mulberry: UInt32 = 0x4E3842   // the website's band
        static let field: UInt32 = 0xFCF9F8
        static let espresso: UInt32 = 0x5A3A2E   // the dark picker's faint warm cast

        static let inkContrast: UInt32 = 0x1A1014
        static let inkSoftContrast: UInt32 = 0x3F2E34
    }

    // MARK: Text

    static let textNS = nsColor(light: .hex(Palette.ink), dark: .labelColor, lightContrast: .hex(Palette.inkContrast))
    static let textSecondaryNS = nsColor(light: .hex(Palette.inkSoft), dark: .secondaryLabelColor,
                                         lightContrast: .hex(Palette.inkSoftContrast))
    /// Build stamps, placeholders, separators and empty-state glyphs.
    static let textTertiaryNS = nsColor(light: .hex(Palette.inkFaint), dark: .tertiaryLabelColor,
                                        lightContrast: .hex(Palette.inkSoft))
    static let text = Color(nsColor: textNS)
    static let textSecondary = Color(nsColor: textSecondaryNS)
    static let textTertiary = Color(nsColor: textTertiaryNS)

    // MARK: Windows (Settings, About, onboarding)

    static let windowBackgroundNS = nsColor(light: .hex(Palette.mauve), dark: .windowBackgroundColor)
    static let windowBackground = Color(nsColor: windowBackgroundNS)
    static let cardFill = color(light: .hex(Palette.surface), dark: NSColor.controlBackgroundColor.withAlphaComponent(0.5))
    static let cardStroke = color(light: .hex(Palette.ink, alpha: 0.10), dark: NSColor.labelColor.withAlphaComponent(0.06),
                                  lightContrast: .hex(Palette.ink, alpha: 0.35))
    /// Text fields on a card, like the hotkey recorders.
    static let fieldNS = nsColor(light: .hex(Palette.field), dark: NSColor.controlBackgroundColor.withAlphaComponent(0.6))
    static let fieldStrokeNS = nsColor(light: .hex(Palette.ink, alpha: 0.14), dark: .separatorColor,
                                       lightContrast: .hex(Palette.ink, alpha: 0.40))
    /// Pills and other small fills on a card or the window.
    static let subtleFill = color(light: .hex(Palette.ink, alpha: 0.06), dark: NSColor.labelColor.withAlphaComponent(0.06),
                                  lightContrast: .hex(Palette.ink, alpha: 0.12))

    /// Paints a titled window's background, title bar included, in the theme.
    static func style(_ window: NSWindow) {
        window.backgroundColor = windowBackgroundNS
        window.titlebarAppearsTransparent = true
    }

    // MARK: Picker

    /// Laid over the picker's material: enough to turn its white warm, too little to change how much of the desktop
    /// shows through, so Thin, Regular and Thick stay as see-through as the system draws them. Dark gets a bare cast.
    static let pickerTint = color(light: .hex(Palette.rose, alpha: 0.14), dark: .hex(Palette.espresso, alpha: 0.06),
                                  lightContrast: .hex(Palette.rose, alpha: 0.22))
    /// Behind a thumbnail or icon.
    static let thumbnailWell = color(light: .hex(Palette.mulberry, alpha: 0.10), dark: NSColor.black.withAlphaComponent(0.22))
    static let hintStrip = color(light: .hex(Palette.mulberry, alpha: 0.07), dark: NSColor.black.withAlphaComponent(0.18),
                                 lightContrast: .hex(Palette.mulberry, alpha: 0.14))
    static let keyCap = color(light: .hex(Palette.ink, alpha: 0.09), dark: NSColor.labelColor.withAlphaComponent(0.10),
                              lightContrast: .hex(Palette.ink, alpha: 0.18))
    static let rowHover = color(light: .hex(Palette.ink, alpha: 0.06), dark: NSColor.labelColor.withAlphaComponent(0.06))

    // MARK: -

    private static func color(light: NSColor, dark: @autoclosure @escaping () -> NSColor, lightContrast: NSColor? = nil) -> Color {
        Color(nsColor: nsColor(light: light, dark: dark(), lightContrast: lightContrast))
    }

    /// `dark` is built when a colour is resolved, under that appearance: a system colour with its alpha changed has
    /// to be made then, or it keeps whatever appearance was current when the theme loaded.
    private static func nsColor(light: NSColor, dark: @autoclosure @escaping () -> NSColor, lightContrast: NSColor? = nil) -> NSColor {
        NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
            case .darkAqua, .accessibilityHighContrastDarkAqua:
                var resolved = NSColor.black
                appearance.performAsCurrentDrawingAppearance { resolved = dark().usingColorSpace(.sRGB) ?? dark() }
                return resolved
            case .accessibilityHighContrastAqua: return lightContrast ?? light
            default: return light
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
