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

    var label: String {
        switch self {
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
        case .system: return .default
        case .newYork: return .serif
        case .sfMono: return .monospaced
        default: return nil
        }
    }

    var fontFamily: String? {
        switch self {
        case .system, .newYork, .sfMono: return nil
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

    func font(size: CGFloat) -> Font {
        if let family = fontFamily {
            return .custom(family, size: size)
        }
        if let design = fontDesign {
            return .system(size: size, design: design)
        }
        return .system(size: size)
    }

    func nsFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        switch self {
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

    static func loadTypeface() -> AppTypeface {
        if let raw = UserDefaults.standard.string(forKey: "appTypeface"),
           let f = AppTypeface(rawValue: raw) {
            return f
        }
        return .system
    }
}
