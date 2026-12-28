import WattDropKit
import SwiftUI

/// The pack's vitals. All of it comes with every reading of the flows, so this
/// section costs nothing but its own drawing.
struct BatteryHealthView: View {
    let snapshot: PowerSnapshot
    let s: Scale

    @Environment(\.stage) private var stage

    var body: some View {
        VStack(spacing: 0) {
            if let health = snapshot.health {
                VStack(spacing: s(7)) {
                    BatteryCells(percent: snapshot.percent, health: health, height: s(58), isStill: stage == .still)
                    CellLegend(percent: snapshot.percent, health: health, size: s(Ref.nodeCaption))
                }
                .padding(.horizontal, s(Ref.rowInset))
                .padding(.vertical, s(5))
                .frame(width: s(Ref.contentWidth))
                InfoRow(symbol: "heart", name: "Capacity left", detail: snapshot.capacityText,
                        value: String(format: "%.0f%%", health), s: s)
                    .help("What the pack holds when full, against what it was designed for. "
                        + "System Settings may round it differently.")
            }
            if let cycles = snapshot.cycleCount {
                InfoRow(symbol: "arrow.triangle.2.circlepath", name: "Cycles",
                        detail: snapshot.designCycleCount.map { "designed for \($0)" },
                        value: "\(cycles)", s: s)
            }
            if let temperature = snapshot.temperature {
                InfoRow(symbol: "thermometer.medium", name: "Temperature", detail: nil,
                        value: String(format: "%.1f\u{00B0}C", temperature), s: s)
            }
        }
    }
}

/// What keeps the Mac from sleeping by itself.
struct AwakeRow: Identifiable, Equatable {
    let holder: AwakeHolder
    let duration: String?
    let icon: NSImage?
    var id: String { holder.id }

    static func == (a: Self, b: Self) -> Bool { a.holder == b.holder && a.duration == b.duration }
}

struct AwakeView: View {
    let rows: [AwakeRow]
    let s: Scale
    /// Nil for the panel's own.
    var width: CGFloat?

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if rows.isEmpty {
            Text("Nothing. The Mac can sleep when idle.")
                .font(.system(size: s(Ref.rowFontSize)))
                .foregroundStyle(Palette(scheme).muted)
                .padding(.horizontal, s(Ref.rowInset))
                .frame(height: s(Ref.rowHeight))
        } else {
            VStack(spacing: 0) {
                ForEach(rows) { row in
                    InfoRow(symbol: "gearshape", icon: row.icon, name: row.holder.name,
                            detail: detail(row.holder.reason), value: row.duration ?? "", s: s, width: width)
                }
            }
        }
    }

    private func detail(_ reason: AwakeHolder.Reason) -> String {
        switch reason {
        case .display: return "keeps display on"
        case .microphone: return "uses microphone"
        case .audio: return "plays audio"
        case .other: return "prevents sleep"
        }
    }
}

/// The last stretch without a cable, below the history chart.
struct BatterySessionView: View {
    let summary: BatterySession.Summary
    let s: Scale
    /// Nil for the panel's own.
    var width: CGFloat?

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme)
        VStack(alignment: .leading, spacing: s(6)) {
            Text(title)
                .font(.system(size: s(Ref.runtimeCaptionSize)))
                .foregroundStyle(palette.muted)
            HStack(spacing: 0) {
                figure(RuntimeEstimate.format(summary.seconds) ?? "--", "on battery")
                figure(String(format: "%.1f Wh", summary.usedWh), "used")
                figure(String(format: "%.1f W", summary.averageWatts), "average")
            }
        }
        .padding(.horizontal, s(Ref.runtimeInset))
        .padding(.vertical, s(8))
        .frame(width: width ?? s(Ref.contentWidth), alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: s(Ref.cardRadius), style: .continuous)
                .fill(palette.surface(.neutral)))
        .help("Measured from what the battery held, so time asleep counts too.")
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        if summary.isOver { return "Last time on battery" }
        return summary.startedUnseen ? "On battery since WattDrop started" : "Since unplugged"
    }

    private func figure(_ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: s(1)) {
            Text(value)
                .font(.system(size: s(Ref.rowFontSize), weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Palette(scheme).label)
            Text(caption)
                .font(.system(size: s(Ref.nodeCaption)))
                .foregroundStyle(Palette(scheme).muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Icon, name, a quieter detail, and a figure at the far end.
struct InfoRow: View {
    let symbol: String
    var icon: NSImage?
    let name: String
    let detail: String?
    let value: String
    let s: Scale
    /// Nil for the panel's own.
    var width: CGFloat?

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme)
        HStack(spacing: s(Ref.rowIconGap)) {
            Group {
                if let icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: symbol).font(.system(size: s(Ref.rowFontSize)))
                        .foregroundStyle(palette.muted)
                }
            }
            .frame(width: s(Ref.rowIcon), height: s(Ref.rowIcon))
            Text(name)
                .font(.system(size: s(Ref.rowFontSize)))
                .foregroundStyle(palette.label)
                .lineLimit(1)
                .truncationMode(.tail)
            if let detail {
                Text(detail)
                    .font(.system(size: s(Ref.nodeCaption)))
                    .foregroundStyle(palette.muted)
                    .fixedSize()
            }
            Spacer(minLength: 0)
            Text(value)
                .font(.system(size: s(Ref.rowFontSize), weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(palette.label)
                .fixedSize()
        }
        .padding(.horizontal, s(Ref.rowInset))
        .frame(width: width ?? s(Ref.contentWidth), height: s(Ref.rowHeight))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
