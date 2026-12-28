import WattDropKit
import SwiftUI

/// Layout constants, in points on the 340 pt panel. Everything goes through
/// `Scale`, so the panel can be rendered at another width with the same
/// proportions.
enum Ref {
    static let width: CGFloat = 340

    /// Left and right margin shared by every section.
    static let hPadding: CGFloat = 14
    static var contentWidth: CGFloat { width - hPadding * 2 }   // 312

    static let topPadding: CGFloat = 16
    static let bottomPadding: CGFloat = 14
    /// Between the pill and the diagram; the charge handle overhangs the pill,
    /// so this looks smaller than it is.
    static let diagramGap: CGFloat = 16
    /// Between any two sections below the diagram.
    static let sectionGap: CGFloat = 14

    // MARK: battery pill
    static let pillHeight: CGFloat = 24
    static let pillTextInset: CGFloat = 11
    static let pillFontSize: CGFloat = 12
    /// The fill keeps its darker tone this far in, which is where the
    /// percentage sits, and only then lightens towards the tip.
    static let pillTextReach: CGFloat = 46
    /// Each status glyph has its own size: the plug reads large, the pause small.
    static let pillPlugSize: CGFloat = 13.5
    /// Chunkier than SF Symbols' `pause.fill`, so it is drawn directly.
    static let pauseBarWidth: CGFloat = 2.7
    static let pauseBarHeight: CGFloat = 8
    static let pauseBarGap: CGFloat = 2.7
    static let pauseBarRadius: CGFloat = 0.8
    static let pillBoltSize: CGFloat = 10
    static let pillPlaneSize: CGFloat = 12
    /// Leading space before the pause or bolt, and before the plane.
    static let pillPauseLead: CGFloat = -0.5
    static let pillPlaneLead: CGFloat = 6
    /// Width of the dashed "resume charging" marker and its dash pattern.
    static let dashWidth: CGFloat = 1.6
    static let dashOn: CGFloat = 2.7
    static let dashOff: CGFloat = 4
    /// The charge-target handle, which overhangs the pill top and bottom.
    static let thumbWidth: CGFloat = 4
    static let thumbHeight: CGFloat = 32

    // MARK: diagram
    static let nodeWidth: CGFloat = 88
    static let nodePadding: CGFloat = 8
    static let nodeShoulder: CGFloat = 11
    static let nodeRadius: CGFloat = 13
    static let filletRadius: CGFloat = 11
    /// How far a ribbon runs on under its card.
    static let ribbonTuck: CGFloat = 2
    /// Where along a ribbon the adapter's violet has fully given way. Short of
    /// the whole length, so that most of the ribbon shows where it is going.
    static let adapterFade: CGFloat = 0.6
    /// Side margin inside a card.
    static let nodeInset: CGFloat = 4
    /// What each card needs for its icon, its figure and its caption.
    static let minHeights = SankeyLayout.MinHeights(adapter: 60, battery: 48, mac: 48, device: 38)
    static let nodeIcon: CGFloat = 16
    static let nodeFigure: CGFloat = 13
    static let nodeCaption: CGFloat = 10
    static let deviceIcon: CGFloat = 10
    /// A ribbon's own number, on a bead of the ribbon's colour because the
    /// ribbon is often thinner than the text.
    static let ribbonFigure: CGFloat = 11
    static let ribbonBeadHeight: CGFloat = 18
    static let ribbonBeadInset: CGFloat = 7
    /// Direction mark near the far end of a ribbon, and the thickness it needs.
    static let chevronHeight: CGFloat = 7
    static let chevronInset: CGFloat = 13
    static let chevronRoom: CGFloat = 11

    // MARK: runtime card
    static let runtimeHeight: CGFloat = 32
    static let runtimeGlyph: CGFloat = 13
    static let runtimeFontSize: CGFloat = 13
    static let runtimeCaptionSize: CGFloat = 11
    static let runtimeInset: CGFloat = 12
    static let cardRadius: CGFloat = 10

    // MARK: sections and rows
    static let sectionFontSize: CGFloat = 12
    static let sectionHeading: CGFloat = 30
    static let sectionInset: CGFloat = 12
    static let sectionRadius: CGFloat = 9
    static let sectionChevron: CGFloat = 10
    /// Between one bar and the next, and below the contents of an open one.
    static let barGap: CGFloat = 6
    static let openGap: CGFloat = 8
    static let sectionRowGap: CGFloat = 6
    static let rowHeight: CGFloat = 24
    static let rowGap: CGFloat = 3
    static let rowInset: CGFloat = 7
    static let rowIcon: CGFloat = 15
    static let rowIconGap: CGFloat = 7
    static let rowFontSize: CGFloat = 12
    static let rowRadius: CGFloat = 7
    /// How many application rows to show before the system remainder.
    static let appRowCount = 4
}

extension Color {
    init(_ rgb: RGB) {
        self.init(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: 1)
    }
}

/// The panel's colours for one appearance. The values, and the test that keeps
/// text readable on them, are in the Kit; see `Tone`.
struct Palette {
    let theme: Theme

    init(_ scheme: ColorScheme) { theme = scheme == .dark ? .dark : .light }

    /// Icons, bars, fills.
    func base(_ tone: Tone) -> Color { Color(tone.base) }
    /// Cards and ribbons.
    func surface(_ tone: Tone) -> Color { Color(tone.surface(theme)) }
    /// Bars behind the app rows.
    func wash(_ tone: Tone) -> Color { Color(tone.wash(theme)) }
    /// The middle of a ribbon that finishes turning from one tone into another
    /// at `fade` of its length.
    func midway(_ a: Tone, _ b: Tone, fade: CGFloat) -> Color {
        Color(a.surface(theme).mixed(with: b.surface(theme), by: min(1, 0.5 / Double(fade))))
    }
    /// The same place without a figure on it, where the ribbon may be stronger.
    func stream(_ a: Tone, _ b: Tone, fade: CGFloat) -> Color {
        let by = min(1, 0.5 / Double(fade))
        return Color(a.surface(theme).mixed(with: b.surface(theme), by: by)
            .mixed(with: a.base.mixed(with: b.base, by: by), by: theme == .dark ? 0.26 : 0.24))
    }
    /// Figures on that surface.
    func text(_ tone: Tone) -> Color { Color(tone.text(theme)) }

    var label: Color { Color(theme.primaryText) }
    /// Secondary text: section headings and captions.
    var muted: Color { Color(theme.secondaryText) }
    var track: Color { Color(theme.track) }
    var backdrop: Color { Color(theme.backdrop) }
    func bar(hovered: Bool) -> Color { Color(hovered ? theme.barHover : theme.bar) }
    var barEdge: Color { Color(theme.barEdge) }
    /// Handle and dashed marker on the pill.
    var marker: Color { theme == .dark ? .white.opacity(0.62) : .black.opacity(0.45) }
}

/// Converts the constants above to points for a given panel width.
struct Scale {
    let factor: CGFloat
    init(panelWidth: CGFloat) { factor = panelWidth / Ref.width }
    /// Scale a single measurement.
    func callAsFunction(_ points: CGFloat) -> CGFloat { points * factor }

    var sankey: SankeyLayout.Config {
        let least = Ref.minHeights
        return .init(
            nodeWidth: self(Ref.nodeWidth), nodePadding: self(Ref.nodePadding),
            shoulder: self(Ref.nodeShoulder),
            minHeights: .init(adapter: self(least.adapter), battery: self(least.battery),
                              mac: self(least.mac), device: self(least.device)))
    }

    /// Height of the pill and a simple diagram, for a window made before its
    /// contents can be measured.
    var panelHeight: CGFloat {
        self(Ref.topPadding + Ref.pillHeight + Ref.diagramGap
            + 2.5 * Ref.minHeights.adapter + Ref.bottomPadding)
    }
}
