import SwiftUI
import WattDropKit

/// How the battery is wearing, in pictures: its cells, its cycles over the
/// years, and the last month of charges.
struct BatteryHealthPage: View {
    let snapshot: PowerSnapshot
    let diary: BatteryDiary
    let lastCalibration: Date?
    var setUp: Date? = MacAge.setUp()
    var now = Date()

    @Environment(\.colorScheme) private var scheme
    @Environment(\.isRenderedOffscreen) private var isRenderedOffscreen
    private var palette: Palette { Palette(scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let health = snapshot.health { cells(health) }
            if let trend = CycleTrend(diary, cycles: snapshot.cycleCount, design: snapshot.designCycleCount,
                                      setUp: setUp, now: now) {
                cycles(trend)
            }
            BatteryCard(title: "Charges") {
                if diary.charges.isEmpty, diary.days.count < 2 {
                    note("Nothing yet. WattDrop notes every charge from now on.")
                } else {
                    ChargesChart(diary: diary, now: now)
                }
            }
        }
    }

    private func cells(_ health: Double) -> some View {
        BatteryCard(title: "Capacity") {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(String(format: "%.0f%%", health))
                    .font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(palette.label)
                Text(["left", snapshot.capacityText].compactMap { $0 }.joined(separator: ", "))
                    .font(.system(size: 12)).foregroundStyle(palette.muted)
                Spacer(minLength: 0)
                if let temperature = snapshot.temperature {
                    Label(String(format: "%.1f\u{00B0}C", temperature), systemImage: "thermometer.medium")
                        .font(.system(size: 12)).monospacedDigit().foregroundStyle(palette.muted)
                }
            }
            .accessibilityElement(children: .combine)
            .help("What the pack holds when full, against what it was designed for. "
                + "System Settings may round it differently.")
            BatteryCells(percent: snapshot.percent, health: health, height: 104, isStill: isRenderedOffscreen)
            CellLegend(percent: snapshot.percent, health: health, size: 11)
        }
    }

    private func cycles(_ trend: CycleTrend) -> some View {
        BatteryCard(title: "Cycles") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                tile("\(snapshot.cycleCount ?? 0)", trend.design.map { "of \($0) designed for" } ?? "so far")
                tile(trend.perMonth.map { String(format: $0 < 10 ? "%.1f" : "%.0f", $0) }, "a month on average")
                tile(trend.reachesDesign?.formatted(.dateTime.month(.abbreviated).year()), "design figure, at this pace")
                tile(completion.value, completion.caption).help("macOS does not say when earlier cycles were completed.")
                tile(diary.lastFull.map(day), "last charged to 100%")
                tile(lastCalibration.map(day), "last recalibration").help("Seen by WattDrop's helper.")
            }
            if let next = diary.nextCycle {
                VStack(alignment: .leading, spacing: 5) {
                    GeometryReader { space in
                        Capsule().fill(palette.track)
                        Capsule().fill(palette.base(.mac).gradient).frame(width: max(8, space.size.width * next))
                    }
                    .frame(height: 8)
                    note("About \(Int(next * 100))% of the way to cycle \((snapshot.cycleCount ?? 0) + 1).")
                }
                .accessibilityElement(children: .combine)
            }
            CycleChart(trend: trend, now: now).frame(height: 190).padding(.top, 4)
            if let start = trend.start {
                note("macOS keeps the count, not its history. The dashed line only joins "
                    + (diary.replaced == nil ? "the day this Mac was set up" : "the day the battery was replaced")
                    + " (\(day(start))) to the count when WattDrop began to watch. The dotted one goes on at the same pace.")
            }
        }
    }

    private var completion: (value: String?, caption: String) {
        guard let last = diary.lastCompletion else { return (nil, "last cycle completed") }
        // Only as exact as WattDrop was there to see it.
        let isExact = last.before.timeIntervalSince(last.after) < 86_400
        return (day(last.before), isExact ? "cycle \(last.cycles) completed" : "cycle \(last.cycles) completed by")
    }

    private func day(_ date: Date) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now) { return "Today" }
        let isRecent = now.timeIntervalSince(date) < 300 * 86_400
        return date.formatted(isRecent ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year())
    }

    private func tile(_ value: String?, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value ?? "Not seen yet")
                .font(.system(size: value == nil ? 13 : 17, weight: value == nil ? .regular : .semibold))
                .monospacedDigit()
                .foregroundStyle(value == nil ? palette.muted : palette.label)
                .frame(height: 21, alignment: .leading)
            Text(caption).font(.system(size: 11)).foregroundStyle(palette.muted)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.backdrop.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
    }
}

private struct BatteryCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme), shape = RoundedRectangle(cornerRadius: Ref.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.label)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.bar(hovered: false), in: shape)
        .overlay(shape.strokeBorder(palette.barEdge, lineWidth: 1))
    }
}

extension PowerSnapshot {
    /// Both in watt-hours: what is left of what there was.
    var capacityText: String? {
        guard let full = fullWh, let health, health > 0 else { return nil }
        return String(format: "%.0f of %.0f Wh", full, full / health * 100)
    }
}

/// Made-up months of use, for drawing the page.
enum DiaryPreview {
    static func sample(cycles: Int, now: Date = Date()) -> BatteryDiary {
        var diary = BatteryDiary(), level = 80.0
        let calendar = Calendar.current, today = calendar.startOfDay(for: now)
        let first = cycles - 16
        for back in stride(from: 40, through: 0, by: -1) {
            guard let start = calendar.date(byAdding: .day, value: -back, to: today) else { continue }
            func add(_ hour: Double, _ percent: Double, _ plugged: Bool) {
                let date = start + hour * 3600
                guard date < now else { return }
                diary.add(.init(date: date, percent: percent, isPluggedIn: plugged,
                                cycles: first + (40 - back) * 16 / 40, health: 92.6))
            }
            let low = Double(18 + (back * 23) % 47), high = back % 6 == 0 ? 100.0 : 80
            add(8, level, false)
            add(18, low, false)
            add(18.2, low + 1, true)
            add(20, high, true)
            level = high - 4
        }
        return diary
    }
}
