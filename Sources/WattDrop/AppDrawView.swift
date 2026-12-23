import AppKit
import WattDropKit
import SwiftUI

/// One row of the per-app draw list: an app, or what is not one.
struct DrawRow: Identifiable, Equatable {
    let id: Int32
    let name: String
    let watts: Double
    /// Nil for the system's rows, which use a symbol instead.
    let icon: NSImage?
    let isSystem: Bool
    var symbol = "gearshape.fill"
    /// What exactly the figure covers.
    var help: String?

    /// Icons are compared by identity: they never change for a given pid, and
    /// NSImage has no useful value equality.
    static func == (a: DrawRow, b: DrawRow) -> Bool {
        a.id == b.id && a.name == b.name && a.watts == b.watts && a.isSystem == b.isSystem
            && a.help == b.help
    }
}

extension DrawRow {
    static func rows(_ list: DrawRows, icon: (Int32) -> NSImage?) -> [DrawRow] {
        list.rows.map { row in
            let help = explanation(row, in: list)
            switch row.kind {
            case .app(let pid, let name):
                return DrawRow(id: row.id, name: name, watts: row.watts, icon: icon(pid),
                               isSystem: false, help: help)
            case .systemProcesses:
                return DrawRow(id: row.id, name: "System processes", watts: row.watts, icon: nil,
                               isSystem: true, help: help)
            case .otherHardware:
                return DrawRow(id: row.id, name: "Display & other hardware", watts: row.watts, icon: nil,
                               isSystem: true, symbol: "laptopcomputer", help: help)
            case .systemAndDisplay:
                return DrawRow(id: row.id, name: "System & display", watts: row.watts, icon: nil,
                               isSystem: true, help: help)
            }
        }
    }

    /// The rows below the apps are the ones people most often misread, so say
    /// plainly what is in each.
    private static func explanation(_ row: DrawRows.Row, in list: DrawRows) -> String {
        var text: String
        switch row.kind {
        case .app(_, let name):
            text = "\(name) \u{2013} CPU energy attributed to this app by the kernel"
            if list.isScaled { text += "." }
        case .systemProcesses:
            text = "CPU energy the kernel bills to processes that are not yours, measured by "
                + "WattDrop's helper. WindowServer, which draws the screen for every app, is here, "
                + "and so is any part of an app that runs as a system user: it is counted here and "
                + "not in the app's own row."
        case .otherHardware:
            text = "What is left once your apps and the system's processes are taken out: the "
                + "display, GPU, Neural Engine, memory, SSD, wireless, fans, power conversion "
                + "losses, and CPU energy billed to neither, such as that of programs that ran "
                + "for only a moment. Not an idle figure."
        case .systemAndDisplay:
            text = AppDrawList.systemRowExplanation
        }
        let isRemainder = row.kind == .otherHardware || row.kind == .systemAndDisplay
        if isRemainder, list.unlistedApps >= DrawRows.smallestApp {
            text += " It includes \(Format.appWatts(list.unlistedApps)) of apps too small, or too "
                + "far down, to be listed."
        }
        if list.isScaled {
            text += " The readings were taken a moment apart and added up to more than the Mac's "
                + "load, so the rows are scaled to fit it."
        }
        return text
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
/// on. All of it together is the Mac's own figure in the diagram above.
/// It is only as tall as its rows, and the panel follows.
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

    var body: some View {
        VStack(alignment: .leading, spacing: s(Ref.rowGap)) {
            ForEach(rows) { row in
                rowView(row)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(width: s(Ref.contentWidth), alignment: .top)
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
                    Image(systemName: row.isSystem ? row.symbol : "app.dashed")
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
        .help(row.help ?? (row.isSystem ? Self.systemRowExplanation
            : "\(row.name) \u{2013} CPU energy attributed to this app by the kernel"))
        .accessibilityElement(children: .combine)
    }
}
