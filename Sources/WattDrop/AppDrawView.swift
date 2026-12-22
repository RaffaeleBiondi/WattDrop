import AppKit
import WattDropKit
import SwiftUI

/// One row of the per-app draw list, plus the system remainder.
struct DrawRow: Identifiable, Equatable {
    let id: Int32
    let name: String
    let watts: Double
    /// Nil for the system remainder, which uses a symbol instead.
    let icon: NSImage?
    let isSystem: Bool

    /// Icons are compared by identity: they never change for a given pid, and
    /// NSImage has no useful value equality.
    static func == (a: DrawRow, b: DrawRow) -> Bool {
        a.id == b.id && a.name == b.name && a.watts == b.watts && a.isSystem == b.isSystem
    }
}

/// The pack's remaining energy divided by what the machine is actually drawing:
/// how long it would last from now on battery alone.
struct RuntimeCard: View {
    let text: String?
    let isPluggedIn: Bool
    var charge: ChargeText?
    let s: Scale

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            if let charge { row("bolt.fill", charge.time, charge.caption) }
            row("hourglass", text ?? "--", isPluggedIn ? "left if you unplug" : "left on battery")
        }
        .background(
            RoundedRectangle(cornerRadius: s(Ref.cardRadius), style: .continuous)
                .fill(Palette(scheme).surface(.neutral))
        )
    }

    private func row(_ symbol: String, _ value: String, _ caption: String) -> some View {
        let palette = Palette(scheme)
        return HStack(spacing: s(Ref.rowIconGap)) {
            Image(systemName: symbol)
                .font(.system(size: s(Ref.runtimeGlyph), weight: .medium))
                .foregroundStyle(palette.muted)
                .frame(width: s(Ref.rowIcon))
            Text(value)
                .font(.system(size: s(Ref.runtimeFontSize), weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(palette.label)
            Spacer(minLength: 0)
            Text(caption)
                .font(.system(size: s(Ref.runtimeCaptionSize)))
                .foregroundStyle(palette.muted)
        }
        .padding(.horizontal, s(Ref.runtimeInset))
        .frame(width: s(Ref.contentWidth), height: s(Ref.runtimeHeight))
        .accessibilityElement(children: .combine)
    }
}

/// How long charging still takes, in words. The nearer goal comes first: many
/// Macs stop at 80%.
struct ChargeText: Equatable {
    let time: String
    let caption: String

    init?(_ estimate: ChargeEstimate?) {
        guard let estimate, let full = RuntimeEstimate.format(max(60, estimate.toFull)) else { return nil }
        if let near = estimate.toEighty, let eighty = RuntimeEstimate.format(max(60, near)) {
            time = eighty
            caption = "to 80% \u{00B7} \(full) to full"
        } else {
            time = full
            caption = "to full at this rate"
        }
    }
}

/// The list: the heaviest apps, then everything else the machine spends power
/// on. The two together account for the Mac's own figure in the diagram above.
struct AppDrawList: View {
    let rows: [DrawRow]
    let s: Scale

    @Environment(\.colorScheme) private var scheme
    private var palette: Palette { Palette(scheme) }

    /// The remainder is the number people most often misread, so say plainly
    /// what is in it.
    static let systemRowExplanation = """
        The display, GPU, and everything the kernel does not bill to one of \
        your apps. WindowServer is the big one: it runs as a system user, so \
        its power cannot be read or charged to the app that caused it, even \
        though app drawing is what keeps it busy. Not an idle figure.
        """

    /// Bars compare applications with each other. The system remainder is
    /// usually the largest number on screen - a laptop spends most of its power
    /// on the display and the idle floor - and letting it set the scale would
    /// flatten every app bar to nothing.
    private var maxAppWatts: Double {
        max(rows.filter { !$0.isSystem }.map(\.watts).max() ?? 1, 0.001)
    }

    /// Fixed so the panel does not resize as apps come and go.
    private var rowsAreaHeight: CGFloat {
        CGFloat(Ref.appRowCount + 1) * s(Ref.rowHeight) + CGFloat(Ref.appRowCount) * s(Ref.rowGap)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: s(Ref.rowGap)) {
            ForEach(rows) { row in
                rowView(row)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            Spacer(minLength: 0)
        }
        .frame(width: s(Ref.contentWidth), height: rowsAreaHeight, alignment: .top)
    }

    private func rowView(_ row: DrawRow) -> some View {
        // No bar behind the remainder: it is on a different scale from the
        // apps and would read as a comparison it is not.
        let share = row.isSystem ? 0 : min(1, max(0, row.watts / maxAppWatts))

        return HStack(spacing: s(Ref.rowIconGap)) {
            Group {
                if let icon = row.icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: row.isSystem ? "gearshape.fill" : "app.dashed")
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(palette.muted)
                }
            }
            .frame(width: s(Ref.rowIcon), height: s(Ref.rowIcon))

            Text(row.name)
                .font(.system(size: s(Ref.rowFontSize)))
                .foregroundStyle(row.isSystem ? palette.muted : palette.label)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: s(Ref.rowIconGap))

            Text(Format.appWatts(row.watts))
                .font(.system(size: s(Ref.rowFontSize), weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(row.isSystem ? palette.muted : palette.text(.mac))
        }
        .padding(.horizontal, s(Ref.rowInset))
        .frame(width: s(Ref.contentWidth), height: s(Ref.rowHeight))
        .background(alignment: .leading) {
            if !row.isSystem {
                RoundedRectangle(cornerRadius: s(Ref.rowRadius), style: .continuous)
                    .fill(palette.wash(.mac))
                    .frame(width: max(s(Ref.rowRadius) * 2, s(Ref.contentWidth) * share))
            }
        }
        .contentShape(Rectangle())
        .help(row.isSystem ? Self.systemRowExplanation : "\(row.name) \u{2013} CPU energy attributed to this app by the kernel")
        .accessibilityElement(children: .combine)
    }
}
