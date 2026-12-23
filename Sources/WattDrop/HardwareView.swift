import WattDropKit
import SwiftUI

private enum HardwareStyle {
    /// The Mac's blue. Every component shares it: the rows are named, so a
    /// colour each would only suggest a meaning that is not there.
    static let bar = Color(Tone.mac.base)
    /// Efficiency cores, against the full blue of the faster ones.
    static let efficiency = bar.opacity(0.55)
    static let unattributed = Color(Tone.neutral.base).opacity(0.6)
    static let track = Color.primary.opacity(0.08)
    static let text = Color.primary
    static let secondary = Color.secondary
}

/// Where the Mac's own power goes, by component.
///
/// Takes finished values and draws them; it reads nothing and starts nothing.
/// The caller provides the heading, so that it matches the other sections.
struct HardwareView: View {
    let breakdown: HardwareBreakdown
    var width: CGFloat = 313

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(breakdown.rows) { row in
                HardwareRowView(row: row, in: breakdown, width: width)
            }
            if let fans = HardwareFormat.fans(breakdown.fans) {
                line("fanblades", breakdown.fans.count > 1 ? "Fans" : "Fan", fans,
                     help: "Fan speed. No sensor reports what the fans use, so their power is in Unattributed.")
            }
            if let pressure = breakdown.thermalPressure {
                line("thermometer.medium", "Thermal pressure",
                     pressure.isThrottling ? "Slowing down to cool off" : "Not throttling",
                     help: "Whether macOS is holding the chip back because of heat. It calls the present "
                        + "state \u{201C}\(pressure.rawValue)\u{201D}.")
            }
            if !breakdown.rows.isEmpty { footnote }
        }
        .frame(width: width, alignment: .leading)
    }

    /// Something worth knowing that has no watts.
    private func line(_ symbol: String, _ title: String, _ value: String, help: String) -> some View {
        HStack(spacing: 7) {
            RowIcon(symbol: symbol)
            Text(title)
                .foregroundStyle(HardwareStyle.text)
            Spacer(minLength: 8)
            Text(value)
                .monospacedDigit()
                .foregroundStyle(HardwareStyle.secondary)
        }
        .font(.system(size: 12))
        .contentShape(Rectangle())
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    /// Until the counters have run for a moment, what is missing is not known,
    /// and naming a component only to show it a second later would be wrong.
    @ViewBuilder private var footnote: some View {
        if breakdown.isSettling {
            footnoteText("Measuring\u{2026}")
        } else if !breakdown.unavailable.isEmpty {
            footnoteText("Not available on this Mac: "
                + breakdown.unavailable.map(\.title).joined(separator: ", "))
                .help("macOS gives no usable power reading for these, which is not the same as "
                    + "using none. Whatever they use is in Unattributed.")
        }
    }

    private func footnoteText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(HardwareStyle.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct HardwareRowView: View {
    let row: HardwareRow
    let isScaled: Bool
    /// The display has a row of its own, so it is not in the remainder.
    let hasDisplay: Bool
    let width: CGFloat
    private let cores = CoreNames.current

    init(row: HardwareRow, in breakdown: HardwareBreakdown, width: CGFloat) {
        self.row = row
        isScaled = breakdown.isScaled
        hasDisplay = breakdown.rows.contains { $0.component == .display }
        self.width = width
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                RowIcon(symbol: row.component.symbol)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(row.component.title)
                        .foregroundStyle(isRemainder ? HardwareStyle.secondary : HardwareStyle.text)
                    if row.provenance == .partial {
                        Text("your processes")
                            .font(.system(size: 10))
                            .foregroundStyle(HardwareStyle.secondary)
                    }
                }
                Spacer(minLength: 8)
                Text(HardwareFormat.watts(row.watts))
                    .fontWeight(.semibold)
                    .foregroundStyle(isRemainder ? HardwareStyle.secondary : HardwareStyle.text)
                Text(HardwareFormat.percent(row.share))
                    .foregroundStyle(HardwareStyle.secondary)
                    .frame(width: 34, alignment: .trailing)
            }
            .font(.system(size: 12))
            .monospacedDigit()
            .lineLimit(1)

            bar

            if let split = row.split {
                HStack(spacing: 12) {
                    legend("\(cores.performance) cores", split.performanceWatts, HardwareStyle.bar)
                    legend("\(cores.efficiency) cores", split.efficiencyWatts, HardwareStyle.efficiency)
                }
            }
        }
        .contentShape(Rectangle())
        .help(explanation)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
        .accessibilityValue(spokenValue)
        .accessibilityHint(explanation)
    }

    private var isRemainder: Bool { row.provenance == .remainder }

    /// The full width stands for the Mac's whole load in every row, so bars can
    /// be compared with each other and laid end to end would fill it.
    private var bar: some View {
        ZStack(alignment: .leading) {
            Rectangle().fill(HardwareStyle.track)
            if let split = row.split, row.watts > 0 {
                HStack(spacing: 0) {
                    Rectangle().fill(HardwareStyle.bar)
                        .frame(width: filled * min(1, split.performanceWatts / row.watts))
                    Rectangle().fill(HardwareStyle.efficiency)
                }
                .frame(width: filled)
            } else {
                Rectangle()
                    .fill(isRemainder ? HardwareStyle.unattributed : HardwareStyle.bar)
                    .frame(width: filled)
            }
        }
        .frame(width: width, height: 4)
        .clipShape(Capsule())
    }

    /// A trace of colour for anything above zero, and none for zero itself.
    private var filled: CGFloat { row.watts > 0 ? max(2, width * row.share) : 0 }

    private func legend(_ name: String, _ watts: Double, _ colour: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(colour).frame(width: 6, height: 6)
            Text("\(name) \(HardwareFormat.watts(watts))").monospacedDigit()
        }
        .font(.system(size: 10))
        .foregroundStyle(HardwareStyle.secondary)
    }

    // MARK: - what the number covers

    private var explanation: String {
        var text: String
        switch (row.component, row.provenance) {
        case (.cpu, .partial):
            text = "CPU energy the kernel bills to your own processes. System processes, such as "
                + "WindowServer, cannot be read and are in Unattributed. The chip's counter for the "
                + "whole CPU cannot be used on this Mac."
        case (.cpu, _):
            text = "The whole CPU, system processes included, from the chip's own energy counter."
        case (.gpu, _):
            text = "The GPU, from the chip's own energy counter."
        case (.neuralEngine, _):
            text = "The Neural Engine, from the chip's own energy counter. Zero means idle."
        case (.memory, _):
            text = "The memory chips."
        case (.display, _):
            text = "The built-in display, from a sensor that follows its brightness. Whatever that "
                + "sensor leaves out is in Unattributed."
        default:
            text = "The rest of what the Mac uses: everything without a row of its own, such as the "
                + (hasDisplay ? "" : "display, ")
                + "SSD, wireless, fans and power conversion losses. Not an idle figure."
        }
        if row.split?.isEstimate == true {
            text += " Only the total is measured. How it divides between \(cores.performance) and "
                + "\(cores.efficiency) cores is an estimate, from the energy the kernel bills to "
                + "processes on each."
        }
        if isScaled {
            text += " The sensors were read a moment apart and added up to more than the Mac's load, "
                + "so the rows are scaled to fit it."
        }
        return text
    }

    private var spokenLabel: String {
        row.provenance == .partial ? "\(row.component.title), your processes only" : row.component.title
    }

    private var spokenValue: String {
        var text = "\(spoken(row.watts)), \(HardwareFormat.percent(row.share)) of the Mac's load"
        if let split = row.split {
            text += ". \(cores.performance) cores \(spoken(split.performanceWatts)), "
                + "\(cores.efficiency) cores \(spoken(split.efficiencyWatts))"
        }
        return text
    }

    /// As on screen, a small reading is not read out as zero.
    private func spoken(_ watts: Double) -> String {
        if watts <= 0 { return "0 watts" }
        return watts < 0.05 ? "less than 0.1 watts" : String(format: "%.1f watts", watts)
    }
}

private struct RowIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12))
            .foregroundStyle(HardwareStyle.secondary)
            .frame(width: 16, height: 15)
    }
}

private extension HardwareComponent {
    var title: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .neuralEngine: "Neural Engine"
        case .memory: "Memory"
        case .display: "Display"
        case .ssd: "SSD"
        case .wifi: "Wi-Fi"
        case .bluetooth: "Bluetooth"
        case .unattributed: "Unattributed"
        }
    }

    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .gpu: "cube"
        case .neuralEngine: "brain"
        case .memory: "memorychip"
        case .display: "sun.max"
        case .ssd: "internaldrive"
        case .wifi, .bluetooth: "wifi"
        case .unattributed: "circle.dashed"
        }
    }
}
