import WattDropKit
import SwiftUI

private enum TemperatureFormat {
    static func celsius(_ value: Double) -> String { String(format: "%.1f\u{00B0}C", value) }
    static func spoken(_ value: Double) -> String { String(format: "%.0f degrees Celsius", value) }
}

private extension TemperatureReading.Group {
    var symbol: String {
        switch self {
        case .superCores: return "cpu"
        case .efficiencyCores: return "leaf"
        case .gpu: return "cube"
        case .battery: return "batteryblock"
        case .other: return "thermometer.medium"
        }
    }
}

private extension TemperatureLevel {
    /// Nil when there is nothing to point out.
    var word: String? {
        switch self {
        case .normal: return nil
        case .warm: return "warm"
        case .hot: return "hot"
        }
    }

    var symbol: String? {
        switch self {
        case .normal: return nil
        case .warm: return "thermometer.high"
        case .hot: return "flame.fill"
        }
    }

    func color(_ palette: Palette) -> Color {
        switch self {
        case .normal: return palette.label
        case .warm: return palette.text(.device)
        case .hot: return palette.text(.discharging)
        }
    }
}

/// "hot" or "warm" with a symbol, so that the colour is never the only sign.
private struct LevelMark: View {
    let level: TemperatureLevel?
    let s: Scale

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let level, let word = level.word, let symbol = level.symbol {
            HStack(spacing: s(2)) {
                Image(systemName: symbol)
                Text(word)
            }
            .font(.system(size: s(Ref.nodeCaption), weight: .medium))
            .foregroundStyle(level.color(Palette(scheme)))
            .fixedSize()
        }
    }
}

// MARK: - panel

/// One row per group, for the panel. The figure is the group's hottest sensor.
struct TemperatureRows: View {
    let readings: [TemperatureReading]
    let s: Scale
    var catalog = TemperatureCatalog.current

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let summary = TemperatureSummary(readings)
        if summary.groups.isEmpty {
            Text("No temperatures yet.")
                .font(.system(size: s(Ref.rowFontSize)))
                .foregroundStyle(Palette(scheme).muted)
                .padding(.horizontal, s(Ref.rowInset))
                .frame(height: s(Ref.rowHeight))
        } else {
            VStack(spacing: 0) {
                ForEach(summary.groups) { row($0) }
            }
        }
    }

    /// Laid out like `InfoRow`.
    private func row(_ group: TemperatureSummary.Group) -> some View {
        let palette = Palette(scheme)
        return HStack(spacing: s(Ref.rowIconGap)) {
            Image(systemName: group.group.symbol)
                .font(.system(size: s(Ref.rowFontSize)))
                .foregroundStyle(palette.muted)
                .frame(width: s(Ref.rowIcon), height: s(Ref.rowIcon))
            Text(catalog.title(of: group.group))
                .font(.system(size: s(Ref.rowFontSize)))
                .foregroundStyle(palette.label)
                .lineLimit(1)
            Text(group.detail)
                .font(.system(size: s(Ref.nodeCaption)))
                .monospacedDigit()
                .foregroundStyle(palette.muted)
                .fixedSize()
            Spacer(minLength: 0)
            LevelMark(level: group.level, s: s)
            Text(TemperatureFormat.celsius(group.maximum))
                .font(.system(size: s(Ref.rowFontSize), weight: .semibold))
                .monospacedDigit()
                .foregroundStyle((group.level ?? .normal).color(palette))
                .fixedSize()
        }
        .padding(.horizontal, s(Ref.rowInset))
        .frame(width: s(Ref.contentWidth), height: s(Ref.rowHeight))
        .contentShape(Rectangle())
        .help(group.explanation)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(catalog.title(of: group.group))
        .accessibilityValue(group.spoken)
    }
}

private extension TemperatureSummary.Group {
    /// The other sensors have nothing in common that an average could describe.
    var detail: String {
        group == .other ? "hottest: \(hottestName)" : "avg \(TemperatureFormat.celsius(average))"
    }

    /// The key where nobody has identified the sensor.
    var hottestName: String { hottest.name ?? hottest.key }

    var explanation: String {
        "The hottest of \(count) \(count == 1 ? "sensor" : "sensors") is \(hottestName)."
            + (group == .other ? "" : " Next to it, the average of them all.")
    }

    var spoken: String {
        var text = "hottest \(hottestName), \(TemperatureFormat.spoken(maximum))"
        if group != .other { text += ", average \(TemperatureFormat.spoken(average))" }
        if let word = level?.word { text += ", \(word)" }
        return text
    }
}

// MARK: - window

/// Every sensor, for a page of the window. Takes the width it is given.
///
/// Draws what it is handed and reads nothing. It keeps the lines itself, so
/// they begin when the page opens and go when it closes.
struct TemperaturePage: View {
    let readings: [TemperatureReading]
    var catalog = TemperatureCatalog.current

    @State private var query: String
    @State private var open: Set<TemperatureReading.Group>
    @State private var history: TemperatureHistory

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The last three are where the page starts from, for renders.
    init(readings: [TemperatureReading], catalog: TemperatureCatalog = .current, query: String = "",
         open: Set<TemperatureReading.Group> = [], history: TemperatureHistory = .init()) {
        self.readings = readings
        self.catalog = catalog
        _query = State(initialValue: query)
        _open = State(initialValue: open)
        _history = State(initialValue: history)
    }

    var body: some View {
        // Figures in the headings stay those of the whole group while searching.
        let summary = TemperatureSummary(readings)
        let found = Dictionary(grouping: readings.matching(query, in: catalog), by: \.group)
        VStack(alignment: .leading, spacing: 10) {
            heading(summary)
            search
            ForEach(summary.groups) { group in
                if let sensors = found[group.group] {
                    GroupCard(group: group, title: catalog.title(of: group.group), sensors: sensors,
                              line: history[group.group], isOpen: isSearching || open.contains(group.group),
                              canToggle: !isSearching) { toggle(group.group) }
                }
            }
            if found.isEmpty {
                Text(readings.isEmpty ? "No temperatures yet." : "No sensor matches \u{201C}\(query)\u{201D}.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette(scheme).muted)
                    .padding(.horizontal, Ref.sectionInset)
            }
            footnote
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: readings, initial: true) { _, new in
            history.add(TemperatureSummary(new), at: ProcessInfo.processInfo.systemUptime)
        }
    }

    private var isSearching: Bool { query.contains { !$0.isWhitespace } }

    private func toggle(_ group: TemperatureReading.Group) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            _ = open.contains(group) ? open.remove(group) : open.insert(group).memberAfterInsert
        }
    }

    @ViewBuilder private func heading(_ summary: TemperatureSummary) -> some View {
        if let hottest = summary.hottestChip {
            let palette = Palette(scheme)
            let level = TemperatureLevel(hottest.celsius, in: hottest.group)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(TemperatureFormat.celsius(hottest.celsius))
                    .font(.system(size: 26, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle((level ?? .normal).color(palette))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text("Hottest on the chip")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.label)
                        LevelMark(level: level, s: Scale(panelWidth: Ref.width))
                    }
                    Text(hottest.name ?? hottest.key)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.muted)
                }
            }
            .padding(.horizontal, Ref.sectionInset)
            .accessibilityElement(children: .combine)
        }
    }

    private var search: some View {
        let palette = Palette(scheme)
        let shape = RoundedRectangle(cornerRadius: Ref.sectionRadius, style: .continuous)
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(palette.muted)
            TextField("Search by name or key", text: $query)
                .textFieldStyle(.plain)
                .accessibilityLabel("Search sensors")
            if isSearching {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.muted)
                    .accessibilityLabel("Clear search")
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .frame(height: 28)
        .overlay(shape.strokeBorder(palette.barEdge, lineWidth: 1))
    }

    private var footnote: some View {
        Text("Apple does not say what its sensors measure. Those that nobody has identified show only their key.")
            .font(.system(size: 10))
            .foregroundStyle(Palette(scheme).muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Ref.sectionInset)
    }
}

private struct GroupCard: View {
    let group: TemperatureSummary.Group
    let title: String
    let sensors: [TemperatureReading]
    let line: [TemperatureHistory.Point]
    let isOpen: Bool
    let canToggle: Bool
    let toggle: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        let palette = Palette(scheme)
        let shape = RoundedRectangle(cornerRadius: Ref.sectionRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            Button(action: toggle) { heading(palette) }
                .buttonStyle(.plain)
                // Not `disabled`, which would dim the figures.
                .allowsHitTesting(canToggle)
                .background(palette.bar(hovered: isHovered), in: shape)
                .overlay(shape.strokeBorder(palette.barEdge, lineWidth: 1))
                .onHover { isHovered = $0 }
                .help(group.explanation)
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits([.isHeader, .isButton])
                .accessibilityLabel(title)
                .accessibilityValue("\(group.spoken), \(isOpen ? "expanded" : "collapsed")")
                .accessibilityAction { if canToggle { toggle() } }
            if isOpen {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 24), count: 2), spacing: 0) {
                    ForEach(sensors) { SensorRow(reading: $0) }
                }
                .padding(.horizontal, Ref.sectionInset)
                .padding(.bottom, 6)
            }
        }
    }

    private func heading(_ palette: Palette) -> some View {
        HStack(spacing: 8) {
            Image(systemName: group.group.symbol)
                .foregroundStyle(palette.muted)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.semibold).foregroundStyle(palette.label)
                Text(count).font(.system(size: 10)).foregroundStyle(palette.muted)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            LevelMark(level: group.level, s: Scale(panelWidth: Ref.width))
            HistoryLine(points: line)
                .stroke(palette.base(.mac), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                .frame(width: 110, height: 22)
                .help("The hottest sensor of the group since this page was opened.")
            figure("max", group.maximum, (group.level ?? .normal).color(palette), .semibold)
            // Kept empty rather than left out, so that the columns line up.
            figure("avg", group.group == .other ? nil : group.average, palette.label, .regular)
            Image(systemName: "chevron.down")
                .font(.system(size: Ref.sectionChevron, weight: .semibold))
                .foregroundStyle(palette.muted)
                .rotationEffect(.degrees(isOpen ? 180 : 0))
        }
        .font(.system(size: 12))
        .padding(.horizontal, Ref.sectionInset)
        .frame(height: 40)
        .contentShape(Rectangle())
    }

    private var count: String {
        let all = "\(group.count) \(group.count == 1 ? "sensor" : "sensors")"
        guard sensors.count == group.count else { return "\(sensors.count) of \(all)" }
        return group.group == .other ? "\(all), hottest: \(group.hottestName)" : all
    }

    private func figure(_ caption: String, _ celsius: Double?, _ color: Color, _ weight: Font.Weight) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            if let celsius {
                Text(TemperatureFormat.celsius(celsius))
                    .fontWeight(weight).monospacedDigit().foregroundStyle(color)
                Text(caption).font(.system(size: 10)).foregroundStyle(Palette(scheme).muted)
            }
        }
        .frame(width: 54, alignment: .trailing)
    }
}

private struct SensorRow: View {
    let reading: TemperatureReading

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme)
        let level = TemperatureLevel(reading.celsius, in: reading.group)
        HStack(spacing: 6) {
            if let name = reading.name {
                Text(name).foregroundStyle(palette.label).lineLimit(1).truncationMode(.middle)
                Text(reading.key).font(.system(size: 10, design: .monospaced)).foregroundStyle(palette.muted)
                    .fixedSize()
            } else {
                Text(reading.key).font(.system(size: 11, design: .monospaced)).foregroundStyle(palette.muted)
            }
            Spacer(minLength: 0)
            if let level, let symbol = level.symbol {
                Image(systemName: symbol).font(.system(size: 9)).foregroundStyle(level.color(palette))
            }
            Text(TemperatureFormat.celsius(reading.celsius))
                .monospacedDigit()
                .foregroundStyle((level ?? .normal).color(palette))
                .fixedSize()
        }
        .font(.system(size: 12))
        .frame(height: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(reading.name ?? "Unidentified sensor \(reading.key)")
        .accessibilityValue([TemperatureFormat.spoken(reading.celsius), level?.word]
            .compactMap { $0 }.joined(separator: ", "))
    }
}

/// A group's temperature since the page was opened. The scale is its own, but
/// never spans less than ten degrees, or noise would look like a heat wave.
private struct HistoryLine: Shape {
    let points: [TemperatureHistory.Point]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard points.count > 1, let first = points.first, let last = points.last, last.time > first.time,
              let low = points.map(\.celsius).min(), let high = points.map(\.celsius).max()
        else { return path }
        let span = max(10, high - low)
        let bottom = (low + high - span) / 2
        path.addLines(points.map { point in
            CGPoint(x: rect.minX + rect.width * (point.time - first.time) / (last.time - first.time),
                    y: rect.maxY - rect.height * (point.celsius - bottom) / span)
        })
        return path
    }
}
