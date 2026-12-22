import Charts
import WattDropKit
import SwiftUI

/// The lines the chart can show, and the legend entries that switch them.
enum HistorySeries: String, CaseIterable, Identifiable {
    case input, mac, battery, devices
    var id: Self { self }

    var name: String {
        switch self {
        case .input: "Input"
        case .mac: "Mac"
        case .battery: "Battery"
        case .devices: "Devices"
        }
    }
}

/// Every colour this file uses for data. Text never takes one of these: it
/// stays neutral, and a swatch next to it says which line is meant.
private enum HistoryPalette {
    static let input = Color(Tone.adapter.base)
    static let mac = Color(Tone.mac.base)
    static let devices = Color(Tone.device.base)
    static let charging = Color(Tone.charging.base)
    static let discharging = Color(Tone.discharging.base)
}

/// Power over the last ten minutes, hour or day, with the energy it adds up to.
///
/// Takes plain values and holds no state, so it costs nothing until one of them
/// changes. The chart is the expensive part and depends only on `points`, which
/// change once per bucket if the caller fetches them no more often than that.
struct HistoryView: View {
    let points: [HistoryPoint]
    let totals: HistoryTotals
    /// The reading in force, for the legend. Nil shows a dash.
    var current: HistoryWatts?
    @Binding var window: PowerHistory.Window
    @Binding var hidden: Set<HistorySeries>
    var width: CGFloat = 313

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            WindowPicker(window: $window)
            HistoryChart(points: points, window: window, hidden: hidden)
                .equatable()
                .frame(height: 120)
            coverage
            legend
        }
        .frame(width: width)
        // The panel animates each reading. A chart that glides after every
        // bucket redraws hundreds of marks a frame to show nothing new.
        .transaction { $0.animation = nil }
    }

    /// Keeps its place when there is nothing to say: the popover would
    /// otherwise change height as a window fills up or is switched.
    private var coverage: some View {
        let isNeeded = totals.coveredSeconds > 0 && !totals.isComplete
        return Text("covered \(HistoryText.duration(totals.coveredSeconds)) of \(window.name)")
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .opacity(isNeeded ? 1 : 0)
            .accessibilityHidden(!isNeeded)
    }

    private var legend: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow { chip(.input); chip(.mac) }
            GridRow { chip(.battery); chip(.devices) }
        }
    }

    private func chip(_ series: HistorySeries) -> some View {
        LegendChip(
            series: series,
            watts: current.map { HistoryText.watts(series, $0) } ?? "–",
            energy: HistoryText.energy(series, totals),
            isShown: !hidden.contains(series)
        ) {
            hidden.formSymmetricDifference([series])
        }
    }
}

// MARK: - controls

/// Drawn by hand to match the panel, and because the system's segmented control
/// is an AppKit view that offscreen rendering cannot show.
private struct WindowPicker: View {
    @Binding var window: PowerHistory.Window

    var body: some View {
        HStack(spacing: 2) {
            ForEach(PowerHistory.Window.allCases, id: \.self) { item in
                let isSelected = item == window
                Button { window = item } label: {
                    Text(item.name)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 20)
                        .background(Capsule().fill(.primary.opacity(isSelected ? 0.14 : 0)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Last \(item.spokenName)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(.primary.opacity(0.07)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("History period")
    }
}

/// A legend entry that doubles as the switch for its line.
private struct LegendChip: View {
    let series: HistorySeries
    let watts: String
    let energy: String
    let isShown: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    swatch
                    Text(series.name)
                        .font(.system(size: 11))
                    Spacer(minLength: 4)
                    Text(watts)
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                }
                Text(energy)
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.leading, 14)
            }
            .lineLimit(1)
            .foregroundStyle(.primary)
            .opacity(isShown ? 1 : 0.5)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(.primary.opacity(isShown ? 0.07 : 0.03))
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(series.name)
        .accessibilityValue("\(watts) now, \(energy), \(isShown ? "shown" : "hidden")")
        .accessibilityHint("Shows or hides this line")
        .accessibilityAddTraits(.isToggle)
    }

    /// Hollow when the line is hidden, so the state does not rest on dimming.
    private var swatch: some View {
        ZStack {
            if isShown { Circle().fill(style) } else { Circle().strokeBorder(style, lineWidth: 1.5) }
        }
        .frame(width: 8, height: 8)
    }

    private var style: AnyShapeStyle {
        switch series {
        case .input: AnyShapeStyle(HistoryPalette.input)
        case .mac: AnyShapeStyle(HistoryPalette.mac)
        case .devices: AnyShapeStyle(HistoryPalette.devices)
        case .battery:
            // Green over red, the way the chart has it.
            AnyShapeStyle(LinearGradient(
                stops: [.init(color: HistoryPalette.charging, location: 0.5),
                        .init(color: HistoryPalette.discharging, location: 0.5)],
                startPoint: .top, endPoint: .bottom))
        }
    }
}

// MARK: - chart

/// Neutral inks for inside the chart, where `.primary` and `.secondary` would
/// resolve to shades of the accent colour.
private enum ChartInk {
    static let label = Color.primary.opacity(0.6)
    static let grid = Color.primary.opacity(0.1)
    static let zero = Color.primary.opacity(0.35)
}

/// Equatable so that a new current reading, which only the legend shows, does
/// not lay the chart out again.
private struct HistoryChart: View, Equatable {
    let points: [HistoryPoint]
    let window: PowerHistory.Window
    let hidden: Set<HistorySeries>

    var body: some View {
        if let first = points.first, let last = points.last, points.contains(where: { $0.watts != nil }) {
            chart(from: first.start, to: last.end)
        } else {
            empty
        }
    }

    private var empty: some View {
        VStack(spacing: 4) {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: 20))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 2)
            Text("Nothing recorded in the last \(window.spokenName)")
                .font(.system(size: 11, weight: .medium))
            Text("WattDrop records while the display is on.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func chart(from start: Date, to end: Date) -> some View {
        let scale = WattScale(points, hidden: hidden)
        return Chart {
            if !hidden.contains(.battery) {
                ForEach(HistoryCurve.batteryAreas(points)) { batteryMark($0) }
            }
            RuleMark(y: .value("Zero", 0))
                .foregroundStyle(ChartInk.zero)
                .lineStyle(StrokeStyle(lineWidth: 1))
            // Input goes first and wider: with a full battery it equals the
            // Mac's own line, and this way both still show.
            line(.input, \.input, HistoryPalette.input, width: 2.5)
            line(.devices, \.devices, HistoryPalette.devices, width: 1.5)
            line(.mac, \.mac, HistoryPalette.mac, width: 1.5)
        }
        .chartLegend(.hidden)
        .chartXScale(domain: start...end)
        .chartYScale(domain: scale.domain)
        .chartYAxis {
            AxisMarks(position: .trailing, values: scale.ticks) { tick in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(ChartInk.grid)
                AxisValueLabel {
                    if let watts = tick.as(Double.self) {
                        Text(watts < 0 ? "−\(Int(-watts)) W" : "\(Int(watts)) W")
                            .font(.system(size: 9)).foregroundStyle(ChartInk.label)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: window.ticks(from: start, to: end)) { tick in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(ChartInk.grid)
                // Centred under its line, a label at either end would be cut off.
                if let time = tick.as(Date.self),
                   min(time.timeIntervalSince(start), end.timeIntervalSince(time)) > window.length * 0.065 {
                    AxisValueLabel(format: .dateTime.hour().minute(), anchor: .top)
                        .font(.system(size: 9))
                        .foregroundStyle(ChartInk.label)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Power over the last \(window.spokenName)")
        .accessibilityValue(summary)
    }

    @ChartContentBuilder
    private func batteryMark(_ area: HistoryCurve.Area) -> some ChartContent {
        let color = area.isCharging ? HistoryPalette.charging : HistoryPalette.discharging
        ForEach(area.samples, id: \.date) { sample in
            AreaMark(x: .value("Time", sample.date), y: .value("Battery", sample.watts),
                     series: .value("Stretch", "area \(area.id)"), stacking: .unstacked)
                .foregroundStyle(color.opacity(0.35))
            LineMark(x: .value("Time", sample.date), y: .value("Battery", sample.watts),
                     series: .value("Stretch", "edge \(area.id)"))
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 1, lineJoin: .round))
        }
    }

    @ChartContentBuilder
    private func line(
        _ series: HistorySeries, _ value: KeyPath<HistoryWatts, Double>, _ color: Color, width: CGFloat
    ) -> some ChartContent {
        // A line that is zero throughout only thickens the axis; the legend
        // already says there was nothing.
        if !hidden.contains(series), points.contains(where: { ($0.watts?[keyPath: value] ?? 0) > 0 }) {
            ForEach(HistoryCurve.lines(points, value)) { run in
                ForEach(run.samples, id: \.date) { sample in
                    LineMark(x: .value("Time", sample.date), y: .value(series.name, sample.watts),
                             series: .value("Stretch", "\(series.rawValue) \(run.id)"))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }

    /// The shape of the chart in a sentence; the legend speaks the rest.
    private var summary: String {
        let shown = HistorySeries.allCases.filter { !hidden.contains($0) }
        guard !shown.isEmpty else { return "All lines hidden" }
        let peaks = shown.map { series in
            let peak = points.compactMap { $0.watts.map { abs($0[keyPath: series.value]) } }.max() ?? 0
            return "\(series.name) up to \(Int(peak.rounded())) watts"
        }
        return peaks.joined(separator: ", ")
    }
}

/// Round watt values around whatever is visible, always with zero among them.
private struct WattScale {
    let domain: ClosedRange<Double>
    let ticks: [Double]

    init(_ points: [HistoryPoint], hidden: Set<HistorySeries>) {
        var low = 0.0, high = 0.0
        for watts in points.lazy.compactMap(\.watts) {
            for series in HistorySeries.allCases where !hidden.contains(series) {
                low = min(low, watts[keyPath: series.value])
                high = max(high, watts[keyPath: series.value])
            }
        }
        // An idle Mac should look idle, not like noise blown up to full height.
        if high - low < 5 { high = low + 5 }
        let steps: [Double] = [2, 5, 10, 20, 30, 40, 50, 100]
        let step = steps.first { (high / $0).rounded(.up) - (low / $0).rounded(.down) <= 4 } ?? 200
        let bottom = (low / step).rounded(.down) * step
        let top = (high / step).rounded(.up) * step
        domain = bottom...top
        ticks = Array(stride(from: bottom, through: top, by: step))
    }
}

// MARK: - wording

private extension HistorySeries {
    var value: KeyPath<HistoryWatts, Double> {
        switch self {
        case .input: \.input
        case .mac: \.mac
        case .battery: \.battery
        case .devices: \.devices
        }
    }
}

private extension PowerHistory.Window {
    var name: String {
        switch self {
        case .tenMinutes: "10 min"
        case .oneHour: "1 h"
        case .day: "24 h"
        }
    }

    var spokenName: String {
        switch self {
        case .tenMinutes: "10 minutes"
        case .oneHour: "hour"
        case .day: "24 hours"
        }
    }

    /// Round clock times inside the range. Asked of the calendar one by one,
    /// because Charts counts its strides from wherever the range begins, and
    /// adding up seconds goes wrong when the clocks change.
    func ticks(from start: Date, to end: Date) -> [Date] {
        let (unit, every): (Calendar.Component, Int) = switch self {
        case .tenMinutes: (.minute, 2)
        case .oneHour: (.minute, 15)
        case .day: (.hour, 6)
        }
        let calendar = Calendar.current
        guard var time = calendar.dateInterval(of: unit, for: start)?.end else { return [] }
        var ticks: [Date] = []
        while time <= end {
            if calendar.component(unit, from: time) % every == 0 { ticks.append(time) }
            time += unit == .hour ? 3600 : 60
        }
        return ticks
    }
}

private enum HistoryText {
    static func watts(_ series: HistorySeries, _ watts: HistoryWatts) -> String {
        let value = watts[keyPath: series.value]
        let sign = series == .battery && abs(value) >= 0.05 ? (value > 0 ? "+" : "−") : ""
        return sign + String(format: "%.1f W", abs(value))
    }

    /// Both directions for the battery, since a net figure would hide a pack
    /// that was drained and filled again.
    static func energy(_ series: HistorySeries, _ totals: HistoryTotals) -> String {
        switch series {
        case .input: number(totals.input) + " Wh"
        case .mac: number(totals.mac) + " Wh"
        case .devices: number(totals.devices) + " Wh"
        case .battery: "+\(number(totals.charged)) / −\(number(totals.discharged)) Wh"
        }
    }

    private static func number(_ wattHours: Double) -> String {
        String(format: wattHours >= 100 ? "%.0f" : "%.1f", wattHours)
    }

    /// "18 h 20 m", "7 min" or "40 s". Rounded down, so that it never claims
    /// more than was measured.
    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        if total < 60 { return "\(total) s" }
        if total < 3600 { return "\(total / 60) min" }
        return "\(total / 3600) h \(total % 3600 / 60) m"
    }
}
