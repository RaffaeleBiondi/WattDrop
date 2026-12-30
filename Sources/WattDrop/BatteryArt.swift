import Charts
import SwiftUI
import WattDropKit

/// The battery as a hundred cells, each one percent of what it was built to
/// hold: lit while charged, faint when empty, dark and cracked where worn out.
///
/// A picture of the capacity, not of the pack, which has a handful of cells.
struct BatteryCells: View {
    let percent: Double
    let health: Double
    var columns = 25
    let height: CGFloat
    /// Pictures start out lit.
    var isStill = false

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lit = 0.0

    static let count = 100
    static func healthy(_ health: Double) -> Int { min(count, max(0, Int(health.rounded()))) }

    private var tone: Tone { health < 80 ? .device : .charging }

    var body: some View {
        let palette = Palette(scheme), radius = height * 0.16
        HStack(spacing: height * 0.03) {
            Cells(progress: isStill ? 1 : lit, charged: Double(Self.healthy(health)) * percent / 100,
                  healthy: Self.healthy(health), columns: columns,
                  bright: palette.base(tone), glow: Color(tone.base.mixed(with: RGB(hex: 0xFFFFFF), by: 0.28)),
                  faint: palette.base(tone).opacity(scheme == .dark ? 0.2 : 0.22),
                  dark: scheme == .dark ? .black.opacity(0.42) : .black.opacity(0.17),
                  crack: palette.base(.discharging).opacity(0.75))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.9).delay(0.12), value: lit)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.5), value: percent)
                .padding(height * 0.085)
                .background(palette.track.opacity(0.35), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(palette.barEdge, lineWidth: max(1, height * 0.018)))
            // The battery's contact.
            UnevenRoundedRectangle(bottomTrailingRadius: height * 0.05, topTrailingRadius: height * 0.05)
                .fill(palette.barEdge)
                .frame(width: height * 0.05, height: height * 0.34)
        }
        .frame(height: height)
        // Not `withAnimation`, which would carry the text around it along.
        .onAppear { lit = 1 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery capacity")
        .accessibilityValue("\(Self.healthy(health))% left, \(Self.count - Self.healthy(health))% worn out")
        .help("Each cell stands for 1% of what the battery was built to hold. "
            + "\(Self.count - Self.healthy(health)) of 100 are worn out.")
    }
}

/// Lights up from the left, column by column.
private struct Cells: View, Animatable {
    var progress: Double
    var charged: Double
    let healthy: Int
    let columns: Int
    let bright: Color
    let glow: Color
    let faint: Color
    let dark: Color
    let crack: Color

    var animatableData: AnimatablePair<Double, Double> {
        get { .init(progress, charged) }
        set { (progress, charged) = (newValue.first, newValue.second) }
    }

    var body: some View {
        Canvas { context, size in
            let rows = BatteryCells.count / columns
            let gap = max(1, size.height / CGFloat(rows) * 0.16)
            let width = (size.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
            let height = (size.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
            let radius = min(width, height) * 0.26
            var lamps = Path(), cracks = Path()
            for i in 0..<BatteryCells.count {
                let cell = CGRect(x: CGFloat(i / rows) * (width + gap),
                                  y: CGFloat(i % rows) * (height + gap), width: width, height: height)
                let shape = Path(roundedRect: cell, cornerRadius: radius, style: .continuous)
                if i >= healthy {
                    context.fill(shape, with: .color(dark))
                    // A jagged line, leaning one way and then the other.
                    let lean: CGFloat = i % 2 == 0 ? 1 : -1, middle = CGPoint(x: cell.midX, y: cell.midY)
                    let reach = CGSize(width: width * 0.22 * lean, height: height * 0.3)
                    cracks.move(to: CGPoint(x: middle.x - reach.width, y: middle.y - reach.height))
                    cracks.addLine(to: CGPoint(x: middle.x + reach.width * 0.45, y: middle.y - reach.height * 0.15))
                    cracks.addLine(to: CGPoint(x: middle.x - reach.width * 0.45, y: middle.y + reach.height * 0.15))
                    cracks.addLine(to: CGPoint(x: middle.x + reach.width, y: middle.y + reach.height))
                } else {
                    context.fill(shape, with: .color(faint))
                    // The last one lights in part.
                    let light = min(1, max(0, charged * progress - Double(i)))
                    if light == 1 {
                        lamps.addPath(shape)
                    } else if light > 0 {
                        context.fill(shape, with: .color(bright.opacity(light)))
                    }
                }
            }
            context.stroke(cracks, with: .color(crack),
                           style: StrokeStyle(lineWidth: max(0.8, min(width, height) * 0.075), lineCap: .round, lineJoin: .round))
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: bright.opacity(0.55), radius: gap * 1.1))
                layer.fill(lamps, with: .linearGradient(
                    Gradient(colors: [bright, glow]),
                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            }
        }
    }
}

/// What the three kinds of cell mean.
struct CellLegend: View {
    let percent: Double
    let health: Double
    let size: CGFloat

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme), healthy = BatteryCells.healthy(health)
        let tone: Tone = health < 80 ? .device : .charging
        let charged = Int((Double(healthy) * percent / 100).rounded())
        HStack(spacing: size * 1.3) {
            item(palette.base(tone), "charged", charged)
            item(palette.base(tone).opacity(0.3), "empty", healthy - charged)
            item(scheme == .dark ? .black.opacity(0.5) : .black.opacity(0.25), "worn out", BatteryCells.count - healthy)
        }
        .accessibilityHidden(true)      // the cells say it
    }

    private func item(_ color: Color, _ name: String, _ count: Int) -> some View {
        HStack(spacing: size * 0.45) {
            RoundedRectangle(cornerRadius: size * 0.2).fill(color).frame(width: size * 0.75, height: size * 0.75)
            Text("\(count) \(name)")
        }
        .font(.system(size: size))
        .monospacedDigit()
        .foregroundStyle(Palette(scheme).muted)
        .fixedSize()
    }
}

// MARK: - charts

/// Uncovers a chart from the left, once, when it first shows.
private struct DrawsIn: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isRenderedOffscreen) private var isRenderedOffscreen
    @State private var isIn = false

    func body(content: Content) -> some View {
        let shows = isIn || isRenderedOffscreen || reduceMotion
        content
            .mask {
                Rectangle().padding(-20).scaleEffect(x: shows ? 1 : 0, anchor: .leading)
                    .animation(.smooth(duration: 0.9).delay(0.1), value: isIn)
            }
            .onAppear { isIn = true }
    }
}

/// Cycles since the Mac was new, and on to what the battery is designed for.
struct CycleChart: View {
    let trend: CycleTrend
    let now: Date

    @Environment(\.colorScheme) private var scheme

    private var latest: CycleTrend.Point { trend.seen[trend.seen.count - 1] }
    private var first: CycleTrend.Point { trend.seen[0] }

    /// Not so far ahead that the past is squeezed into a corner.
    private var end: Date {
        let past = trend.start.map { now.timeIntervalSince($0) } ?? 0
        let limit = now + max(past, 180 * 86_400)
        return min(trend.reachesDesign ?? limit, limit)
    }

    private var top: Double { max(Double(trend.design ?? 0), latest.cycles * 1.2, 10) * 1.06 }

    var body: some View {
        let palette = Palette(scheme), color = palette.base(.mac)
        Chart {
            if let start = trend.start, start < first.date {
                ForEach([CycleTrend.Point(date: start, cycles: 0), first]) { point in
                    AreaMark(x: .value("Date", point.date), y: .value("Cycles", point.cycles), series: .value("", "before"))
                        .foregroundStyle(.linearGradient(colors: [color.opacity(0.26), color.opacity(0.02)],
                                                         startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Date", point.date), y: .value("Cycles", point.cycles), series: .value("", "before"))
                        .foregroundStyle(color.opacity(0.75))
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, dash: [5, 5]))
                }
            }
            ForEach(trend.seen) { point in
                LineMark(x: .value("Date", point.date), y: .value("Cycles", point.cycles), series: .value("", "seen"))
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round))
            }
            if let pace = trend.perMonth {
                let ahead = latest.cycles + pace * end.timeIntervalSince(now) / (365.25 / 12 * 86_400)
                ForEach([latest, CycleTrend.Point(date: end, cycles: ahead)]) { point in
                    LineMark(x: .value("Date", point.date), y: .value("Cycles", point.cycles), series: .value("", "ahead"))
                        .foregroundStyle(palette.muted.opacity(0.7))
                        .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [1, 5]))
                }
            }
            if let design = trend.design {
                RuleMark(y: .value("Design", design))
                    .foregroundStyle(palette.base(.device).opacity(0.8))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .bottom, alignment: .leading, spacing: 3) {
                        Text("designed for \(design)").font(.system(size: 10)).foregroundStyle(palette.text(.device))
                    }
            }
            PointMark(x: .value("Date", latest.date), y: .value("Cycles", latest.cycles))
                .symbolSize(70)
                .foregroundStyle(color)
                .annotation(position: .topLeading, spacing: 2) {
                    Text("\(Int(latest.cycles)) now")
                        .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(palette.text(.mac))
                }
        }
        .chartXScale(domain: (trend.start ?? first.date - 86_400)...max(end, now + 86_400))
        .chartYScale(domain: 0...top)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                AxisGridLine().foregroundStyle(palette.barEdge.opacity(0.5))
                AxisValueLabel().font(.system(size: 10)).foregroundStyle(palette.muted)
            }
        }
        .chartYAxis { quietAxis(palette) }
        .modifier(DrawsIn())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cycles over time")
        .accessibilityValue("\(Int(latest.cycles)) now")
    }
}

private func quietAxis(_ palette: Palette, unit: String = "") -> some AxisContent {
    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
        AxisGridLine().foregroundStyle(palette.barEdge.opacity(0.5))
        AxisValueLabel {
            if let number = value.as(Double.self) {
                Text("\(Int(number))\(unit)").font(.system(size: 10)).monospacedDigit().foregroundStyle(palette.muted)
            }
        }
    }
}

/// The last month: each charge as a bar from where it began to where it ended,
/// and below it what each day drew.
struct ChargesChart: View {
    let diary: BatteryDiary
    let now: Date

    @Environment(\.colorScheme) private var scheme
    /// The day under the pointer.
    @State private var hovered: Date?

    static let days = 30
    private let calendar = Calendar.current

    /// Two weeks until there is more to show.
    private var range: ClosedRange<Date> {
        let today = calendar.startOfDay(for: now), oldest = diary.days.first?.start ?? today
        let known = Int(today.timeIntervalSince(oldest) / 86_400) + 1
        let shown = min(Self.days, max(14, known))
        return (calendar.date(byAdding: .day, value: 1 - shown, to: today) ?? today)...(today + 86_400)
    }

    private var charges: [BatteryDiary.Charge] { diary.charges.filter { range.contains($0.end) } }
    private var days: [BatteryDiary.Day] { diary.days.filter { range.contains($0.start) } }
    private var barWidth: CGFloat { range.upperBound.timeIntervalSince(range.lowerBound) > 20 * 86_400 ? 5 : 8 }

    var body: some View {
        let palette = Palette(scheme)
        VStack(alignment: .leading, spacing: 8) {
            Text(caption)
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(palette.muted)
                .contentTransition(.identity)
            chart(levels(palette), top: 100, height: 120, showsDates: false)
            Text("Drawn per day, in cycles").font(.system(size: 11)).foregroundStyle(palette.muted).padding(.top, 4)
            chart(use(palette), top: max(1, (days.map(\.drained).max() ?? 0) / 100 * 1.1), height: 74, showsDates: true)
        }
    }

    private var caption: String {
        guard let hovered, let day = days.first(where: { calendar.isDate($0.start, inSameDayAs: hovered) }) else {
            return "Each bar runs from the level a charge began at to where it ended. Point at a day for its figures."
        }
        let made = charges.filter { calendar.isDate($0.end, inSameDayAs: hovered) }
            .map { String(format: "%.0f\u{2192}%.0f%%", $0.from, $0.to) }.joined(separator: ", ")
        return day.start.formatted(.dateTime.weekday(.wide).day().month(.wide))
            + ": " + (made.isEmpty ? "not charged" : "charged " + made)
            + String(format: ", %.0f%% drawn", day.drained)
    }

    private func isAside(_ date: Date) -> Bool { hovered.map { !calendar.isDate(date, inSameDayAs: $0) } ?? false }

    private func levels(_ palette: Palette) -> some ChartContent {
        ForEach(charges) { charge in
            BarMark(x: .value("Date", charge.end), yStart: .value("From", charge.from), yEnd: .value("To", charge.to),
                    width: .fixed(barWidth))
                .cornerRadius(barWidth / 2)
                .foregroundStyle(.linearGradient(
                    colors: [palette.base(.charging), palette.base(.charging).opacity(0.45)], startPoint: .top, endPoint: .bottom))
                .opacity(isAside(charge.end) ? 0.35 : 1)
        }
    }

    private func use(_ palette: Palette) -> some ChartContent {
        ForEach(days) { day in
            BarMark(x: .value("Day", day.start + 43_200), y: .value("Cycles", day.drained / 100), width: .fixed(barWidth * 1.4))
                .cornerRadius(3)
                .foregroundStyle(palette.base(.mac).opacity(isAside(day.start) ? 0.3 : 0.85))
        }
    }

    private func chart(_ content: some ChartContent, top: Double, height: CGFloat, showsDates: Bool) -> some View {
        let palette = Palette(scheme)
        return Chart { content }
            .chartXScale(domain: range)
            .chartYScale(domain: 0...top)
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: range.upperBound.timeIntervalSince(range.lowerBound) > 20 * 86_400 ? 5 : 2)) { _ in
                    AxisGridLine().foregroundStyle(palette.barEdge.opacity(0.35))
                    if showsDates {
                        AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                            .font(.system(size: 10)).foregroundStyle(palette.muted)
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: top == 100 ? [0, 50, 100] : [0, 0.5, 1]) { value in
                    AxisGridLine().foregroundStyle(palette.barEdge.opacity(0.5))
                    AxisValueLabel {
                        if let number = value.as(Double.self) {
                            // As wide in both, so that the days line up.
                            Text(top == 100 ? "\(Int(number))%" : String(format: "%g", number))
                                .font(.system(size: 10)).monospacedDigit().foregroundStyle(palette.muted)
                                .frame(width: 30, alignment: .trailing)
                        }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { space in
                    Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                        guard case .active(let place) = phase, let plot = proxy.plotFrame,
                              let date: Date = proxy.value(atX: place.x - space[plot].minX) else { return hovered = nil }
                        let day = calendar.startOfDay(for: date)
                        if hovered != day { hovered = day }
                    }
                }
            }
            .frame(height: height)
            .modifier(DrawsIn())
            .accessibilityHidden(!showsDates)
    }
}
