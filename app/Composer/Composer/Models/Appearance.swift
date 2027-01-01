import AppKit
import SwiftUI
import DPUI

enum AppTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto
    case manuscript
    case noir
    case ember
    case forest
    case ocean
    case midnight

    var id: String { rawValue }

    /// The shared palette (DPUI) this theme draws its colors from.
    /// DataPoints reads the same one, so the seven themes can't drift
    /// between the apps.
    var palette: ThemePalette { ThemePalette(rawValue: rawValue) ?? .auto }

    var label: String { palette.label }
    var description: String { palette.description }
    var backgroundColor: Color { palette.backgroundColor }
    var textColor: Color { palette.textColor }
    var secondaryTextColor: Color { palette.secondaryTextColor }
    var accentColor: Color { palette.accentColor }

    /// Subtly distinct from `backgroundColor`. Used for editor title bars
    /// and formatting toolbars so they read as chrome rather than body.
    var chromeBackground: Color { palette.chromeBackground }
}

// ListDensity lives in DPUI (datapoints-common), shared with DataPoints.

enum AppTypeface: String, Codable, CaseIterable, Identifiable, Sendable {
    /// The faces of the chosen type theme: its headline face for titles and
    /// headings, its text face for everything else. Not offered in the
    /// picker; it is what applies unless the Typefaces setting is Advanced.
    case theme
    case system
    case newYork
    case helveticaNeue
    case avenir
    case avenirNext
    case optima
    case georgia
    case palatino
    case charter
    case iowan
    case baskerville
    case didot
    case americanTypewriter
    case sfMono
    // Bundled with DPUI (not shipped with macOS)
    case ebGaramond
    case courierPrime

    var id: String { rawValue }

    /// The faces the Typeface picker offers.
    static var choices: [AppTypeface] { allCases.filter { $0 != .theme } }

    var label: String {
        switch self {
        case .theme: return "Type Theme"
        case .system: return "System (San Francisco)"
        case .newYork: return "New York"
        case .helveticaNeue: return "Helvetica Neue"
        case .avenir: return "Avenir"
        case .avenirNext: return "Avenir Next"
        case .optima: return "Optima"
        case .georgia: return "Georgia"
        case .palatino: return "Palatino"
        case .charter: return "Charter"
        case .iowan: return "Iowan Old Style"
        case .baskerville: return "Baskerville"
        case .didot: return "Didot"
        case .americanTypewriter: return "American Typewriter"
        case .sfMono: return "SF Mono"
        case .ebGaramond: return "EB Garamond"
        case .courierPrime: return "Courier Prime"
        }
    }

    var fontDesign: Font.Design? {
        switch self {
        case .theme: return nil
        case .system: return .default
        case .newYork: return .serif
        case .sfMono: return .monospaced
        default: return nil
        }
    }

    var fontFamily: String? {
        switch self {
        case .theme, .system, .newYork, .sfMono: return nil
        case .helveticaNeue: return "Helvetica Neue"
        case .avenir: return "Avenir"
        case .avenirNext: return "Avenir Next"
        case .optima: return "Optima"
        case .georgia: return "Georgia"
        case .palatino: return "Palatino"
        case .charter: return "Charter"
        case .iowan: return "Iowan Old Style"
        case .baskerville: return "Baskerville"
        case .didot: return "Didot"
        case .americanTypewriter: return "American Typewriter"
        case .ebGaramond: return BundledFont.ebGaramond.family
        case .courierPrime: return BundledFont.courierPrime.family
        }
    }

    /// The face at `size`. With `.theme`, a title (`title: true`) takes the
    /// type theme's headline face and anything else its text face.
    func font(size: CGFloat, title: Bool = false, theme: TypeTheme = Typography.currentTypeTheme) -> Font {
        if self == .theme {
            return title ? theme.headlineFont(size: size) : Font(theme.textNSFont(size: size) as CTFont)
        }
        if let family = fontFamily {
            return .custom(family, size: size)
        }
        if let design = fontDesign {
            return .system(size: size, design: design)
        }
        return .system(size: size)
    }

    /// With `.theme`, semibold and heavier (draft headings) take the type
    /// theme's headline face; lighter weights take its text face.
    func nsFont(
        size: CGFloat, weight: NSFont.Weight = .regular,
        theme: TypeTheme = Typography.currentTypeTheme
    ) -> NSFont {
        switch self {
        case .theme:
            return weight.rawValue >= NSFont.Weight.semibold.rawValue
                ? theme.headlineNSFont(size: size)
                : theme.textNSFont(size: size)
        case .system:
            return .systemFont(ofSize: size, weight: weight)
        case .sfMono:
            return .monospacedSystemFont(ofSize: size, weight: weight)
        case .newYork:
            return Self.resolve(family: "New York", size: size, weight: weight)
        default:
            if let family = fontFamily {
                return Self.resolve(family: family, size: size, weight: weight)
            }
            return .systemFont(ofSize: size, weight: weight)
        }
    }

    private static func resolve(family: String, size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let descriptor = NSFontDescriptor(fontAttributes: [.family: family])
        let base = NSFont(descriptor: descriptor, size: size) ?? .systemFont(ofSize: size, weight: weight)
        if weight.rawValue >= NSFont.Weight.semibold.rawValue {
            return NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask)
        }
        return base
    }
}

// MARK: - Type themes as AppKit fonts

extension TypeTheme {
    /// The family the theme's article text is set in; nil for the system
    /// serif (New York), which has no family name to ask for.
    var textFamilyName: String? {
        if let face = textFace { return face.family }
        switch self {
        case .wire: return "Charter"
        case .metro: return "Avenir"
        default: return nil
        }
    }

    /// The text face at `size` points, regular weight.
    func textNSFont(size: CGFloat) -> NSFont {
        let scaled = size * textScale
        if let family = textFamilyName {
            // Ask by family and weight: a variable font's default instance
            // isn't always Regular.
            return NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: scaled)
                ?? Self.systemSerif(size: scaled, weight: .regular)
        }
        return Self.systemSerif(size: scaled, weight: .regular)
    }

    /// The headline face at `size` points, at the theme's headline weight.
    func headlineNSFont(size: CGFloat) -> NSFont {
        let scaled = size * headlineScale
        let weight = Self.nsWeight(css: headlineCSSWeight)
        if let face = headlineFace {
            // NSFontManager's scale: 5 regular, 8 semibold, 9 bold, 11 extra bold.
            let managerWeight = headlineCSSWeight >= 800 ? 11 : headlineCSSWeight >= 700 ? 9 : 8
            return NSFontManager.shared.font(
                withFamily: face.family, traits: [], weight: managerWeight, size: scaled)
                ?? .systemFont(ofSize: scaled, weight: weight)
        }
        return headlineDesign == .serif
            ? Self.systemSerif(size: scaled, weight: weight)
            : .systemFont(ofSize: scaled, weight: weight)
    }

    private static func nsWeight(css: Int) -> NSFont.Weight {
        css >= 800 ? .heavy : css >= 700 ? .bold : css >= 600 ? .semibold : .regular
    }

    private static func systemSerif(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        guard let serif = base.fontDescriptor.withDesign(.serif) else { return base }
        return NSFont(descriptor: serif, size: size) ?? base
    }
}

enum AppearanceDefaults {
    static func loadTheme() -> AppTheme {
        if let raw = UserDefaults.standard.string(forKey: "appTheme"),
           let t = AppTheme(rawValue: raw) {
            return t
        }
        return .auto
    }

    static func loadDensity() -> ListDensity {
        if let raw = UserDefaults.standard.string(forKey: "listDensity"),
           let d = ListDensity(rawValue: raw) {
            return d
        }
        return .comfortable
    }

    static func loadTypeTheme() -> TypeTheme {
        UserDefaults.standard.string(forKey: "typeTheme").flatMap(TypeTheme.init(rawValue:)) ?? .default
    }

    /// The Typeface picker's saved choice, used only under Advanced.
    static func loadTypeface() -> AppTypeface {
        let stored = UserDefaults.standard.string(forKey: "appTypeface").flatMap(AppTypeface.init(rawValue:))
        return stored == .theme ? .system : (stored ?? .system)
    }

    /// Whether the Typefaces setting is on Advanced. Off unless chosen, so a
    /// typeface saved before type themes doesn't override the theme.
    static func loadCustomTypeface() -> Bool {
        UserDefaults.standard.bool(forKey: "customTypeface")
    }
}
}
