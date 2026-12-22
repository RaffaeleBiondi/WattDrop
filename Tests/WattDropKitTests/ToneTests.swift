import XCTest
@testable import WattDropKit

/// Contrast is computed as WCAG defines it, on the colours the panel really
/// puts behind each piece of text.
final class ToneTests: XCTestCase {
    private let minimum = 4.5

    func testTheRatioItself() {
        let black = RGB(hex: 0x000000), white = RGB(hex: 0xFFFFFF)
        XCTAssertEqual(black.contrast(with: white), 21, accuracy: 0.01)
        XCTAssertEqual(white.contrast(with: white), 1, accuracy: 0.001)
        XCTAssertEqual(RGB(hex: 0x767676).contrast(with: white), 4.54, accuracy: 0.01)
    }

    func testBaseColoursAreTheAgreedOnes() {
        XCTAssertEqual(Tone.charging.base, RGB(hex: 0x22C55E))
        XCTAssertEqual(Tone.mac.base, RGB(hex: 0x3B82F6))
        XCTAssertEqual(Tone.adapter.base, RGB(hex: 0xA855F7))
        XCTAssertEqual(Tone.device.base, RGB(hex: 0xF59E0B))
        XCTAssertEqual(Tone.discharging.base, RGB(hex: 0xEF4444))
    }

    func testCardTextIsReadable() {
        for theme in Theme.allCases {
            for tone in Tone.allCases {
                let card = tone.surface(theme)
                XCTAssertGreaterThanOrEqual(
                    tone.text(theme).contrast(with: card), minimum, "\(tone) \(theme)")
                XCTAssertGreaterThanOrEqual(
                    theme.primaryText.contrast(with: card), minimum, "primary on \(tone) \(theme)")
            }
        }
    }

    func testHeadingsAreReadableAndStandOut() {
        for theme in Theme.allCases {
            for bar in [theme.bar, theme.barHover] {
                XCTAssertGreaterThanOrEqual(theme.primaryText.contrast(with: bar), 7, "\(theme)")
                XCTAssertGreaterThanOrEqual(theme.secondaryText.contrast(with: bar), minimum, "\(theme)")
            }
            XCTAssertLessThan(theme.bar.luminance, theme.backdrop.luminance, "sunk, not raised")
            XCTAssertGreaterThan(theme.barEdge.contrast(with: theme.bar), 1.3, "\(theme)")
        }
    }

    /// A ribbon's number sits somewhere along the gradient between two tones.
    func testRibbonNumbersAreReadable() {
        for theme in Theme.allCases {
            for a in Tone.allCases {
                for b in Tone.allCases {
                    for step in 0...4 {
                        let under = a.surface(theme).mixed(with: b.surface(theme), by: Double(step) / 4)
                        XCTAssertGreaterThanOrEqual(
                            theme.primaryText.contrast(with: under), minimum, "\(a)-\(b) \(theme)")
                    }
                }
            }
        }
    }

    /// Text straight on the popover, on the neutral cards and over the bars.
    func testPanelTextIsReadable() {
        for theme in Theme.allCases {
            for under in [theme.backdrop, Tone.neutral.surface(theme), Tone.mac.wash(theme), theme.track] {
                for text in [theme.primaryText, theme.secondaryText] {
                    XCTAssertGreaterThanOrEqual(text.contrast(with: under), minimum, "\(theme)")
                }
            }
            for under in [theme.backdrop, Tone.mac.wash(theme)] {
                XCTAssertGreaterThanOrEqual(
                    Tone.mac.text(theme).contrast(with: under), minimum, "\(theme)")
            }
        }
    }

    func testWhiteIsReadableOnThePillFill() {
        for tone in [Tone.charging, .discharging, .neutral] {
            XCTAssertGreaterThanOrEqual(
                RGB(hex: 0xFFFFFF).contrast(with: tone.pillBase), minimum, "\(tone)")
        }
    }
}
