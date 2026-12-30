import Foundation

// Colours are plain numbers here, not `Color`s, so their contrast can be
// computed in a test instead of judged by eye.

public struct RGB: Equatable, Sendable {
    public let red, green, blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255,
                  green: Double(hex >> 8 & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }

    /// `amount` 0 leaves the colour alone, 1 replaces it with `other`.
    public func mixed(with other: RGB, by amount: Double) -> RGB {
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * amount }
        return RGB(red: mix(red, other.red), green: mix(green, other.green), blue: mix(blue, other.blue))
    }

    /// WCAG relative luminance.
    public var luminance: Double {
        func linear(_ c: Double) -> Double {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG contrast ratio, 1...21.
    public func contrast(with other: RGB) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    static let white = RGB(hex: 0xFFFFFF)
    static let black = RGB(hex: 0x000000)
}

/// Light or dark, and the colours that belong to the panel rather than to
/// anything flowing through it.
public enum Theme: CaseIterable, Sendable {
    case light, dark

    /// What the popover's material settles to over an ordinary desktop. The
    /// real one shifts with the wallpaper; tints are blended against this.
    public var backdrop: RGB {
        self == .dark ? RGB(hex: 0x2C2D32) : RGB(hex: 0xF3F3F5)
    }
    public var primaryText: RGB {
        self == .dark ? RGB(hex: 0xF5F5F7) : RGB(hex: 0x1D1D1F)
    }
    public var secondaryText: RGB {
        self == .dark ? RGB(hex: 0xB9BAC2) : RGB(hex: 0x55565C)
    }
    /// Unfilled part of the battery pill.
    public var track: RGB {
        self == .dark ? RGB(hex: 0x46474E) : RGB(hex: 0xDCDCE1)
    }
    /// Section headings: sunk below the panel, so that they read as bars to
    /// pull down and not as captions.
    public var bar: RGB {
        self == .dark ? RGB(hex: 0x26272C) : RGB(hex: 0xE2E2E8)
    }
    /// The same under the pointer.
    public var barHover: RGB {
        self == .dark ? RGB(hex: 0x303138) : RGB(hex: 0xD8D8E0)
    }
    public var barEdge: RGB {
        self == .dark ? RGB(hex: 0x4E4F58) : RGB(hex: 0xC6C6CF)
    }
}

/// One colour per role, the same everywhere in the panel.
public enum Tone: CaseIterable, Sendable {
    case adapter, mac, charging, discharging, device, awake, neutral

    /// Icons, bars and fills.
    public var base: RGB {
        switch self {
        case .adapter: return RGB(hex: 0xA855F7)
        case .mac: return RGB(hex: 0x3B82F6)
        case .charging: return RGB(hex: 0x22C55E)
        case .discharging: return RGB(hex: 0xEF4444)
        case .device: return RGB(hex: 0xF59E0B)
        // Time to stay awake, which is not power and so has a colour of its own.
        case .awake: return RGB(hex: 0x06B6D4)
        case .neutral: return RGB(hex: 0x8E8E93)
        }
    }

    /// Cards and ribbons. Blended ahead of time rather than drawn translucent:
    /// where a ribbon runs under its card two translucent layers would add up
    /// to a darker stripe, and two opaque ones of the same colour do not show.
    public func surface(_ theme: Theme) -> RGB {
        let amount: Double
        switch (theme, self) {
        case (.dark, .neutral): amount = 0.16
        case (.light, .neutral): amount = 0.13
        case (.dark, _): amount = 0.30
        case (.light, _): amount = 0.22
        }
        return theme.backdrop.mixed(with: base, by: amount)
    }

    /// The bars behind the app rows: the same tint, quieter, so a list of them
    /// does not outweigh the diagram.
    public func wash(_ theme: Theme) -> RGB {
        theme.backdrop.mixed(with: base, by: theme == .dark ? 0.19 : 0.13)
    }

    /// Figures on this tone's surface.
    public func text(_ theme: Theme) -> RGB {
        if self == .neutral { return theme.secondaryText }
        return theme == .dark ? base.mixed(with: .white, by: 0.68) : base.mixed(with: .black, by: 0.56)
    }

    /// The pill's fill where white text sits on it. The full colour is too
    /// light for that, so it appears only towards the tip.
    public var pillBase: RGB {
        switch self {
        case .charging: return base.mixed(with: .black, by: 0.38)
        case .discharging: return base.mixed(with: .black, by: 0.18)
        case .awake: return base.mixed(with: .black, by: 0.36)
        case .neutral: return RGB(hex: 0x6B6C73)
        default: return base.mixed(with: .black, by: 0.4)
        }
    }
}
