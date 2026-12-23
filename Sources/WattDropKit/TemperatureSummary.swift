import Foundation

/// How warm a sensor is for what it sits on. Nil for parts whose limits nobody
/// has published.
public enum TemperatureLevel: Int, Comparable, Sendable {
    case normal, warm, hot

    public init?(_ celsius: Double, in group: TemperatureReading.Group) {
        let limits: (warm: Double, hot: Double)
        switch group {
        // Where the fan's safety floor begins, and where it reaches full speed.
        case .superCores, .efficiencyCores, .gpu: limits = (FanSafety.begins, FanSafety.full)
        // A battery ages faster in the heat, and should not charge above 45.
        case .battery: limits = (38, 45)
        case .other: return nil
        }
        self = celsius >= limits.hot ? .hot : celsius >= limits.warm ? .warm : .normal
    }

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// All the readings of one moment, by group.
public struct TemperatureSummary: Equatable, Sendable {
    public struct Group: Equatable, Sendable, Identifiable {
        public let group: TemperatureReading.Group
        public let hottest: TemperatureReading
        public let average: Double
        public let count: Int
        public var id: TemperatureReading.Group { group }
        public var maximum: Double { hottest.celsius }
        public var level: TemperatureLevel? { TemperatureLevel(maximum, in: group) }
    }

    /// Only groups that have a reading, always in the order of
    /// `TemperatureReading.Group`.
    public let groups: [Group]
    /// The hottest CPU or GPU sensor. Nil without any.
    public let hottestChip: TemperatureReading?

    public init(_ readings: [TemperatureReading]) {
        let byGroup = Dictionary(grouping: readings, by: \.group)
        groups = TemperatureReading.Group.allCases.compactMap { group in
            guard let all = byGroup[group], let hottest = all.max(by: { $0.celsius < $1.celsius }) else { return nil }
            return Group(group: group, hottest: hottest,
                         average: all.reduce(0) { $0 + $1.celsius } / Double(all.count), count: all.count)
        }
        hottestChip = readings.filter(\.group.isChip).max { $0.celsius < $1.celsius }
    }
}

extension TemperatureReading.Group {
    /// On the processor itself, which is what the fan has to keep cool.
    public var isChip: Bool {
        switch self {
        case .superCores, .efficiencyCores, .gpu: return true
        case .battery, .other: return false
        }
    }
}

/// The highest reading of each group since a page was opened.
///
/// Old points are merged two by two once there are too many, so that the line
/// always covers the whole time and never grows. A merged point keeps the
/// higher value: a peak must not vanish because time has passed.
public struct TemperatureHistory: Equatable, Sendable {
    public struct Point: Equatable, Sendable {
        public let time: TimeInterval
        public let celsius: Double

        public init(time: TimeInterval, celsius: Double) {
            self.time = time
            self.celsius = celsius
        }
    }

    public static let maximumPoints = 240

    private var points: [TemperatureReading.Group: [Point]] = [:]

    public init() {}

    /// - Parameter time: On a clock that stands still during sleep, such as
    ///   `ProcessInfo.systemUptime`. A reading that is not later than the last
    ///   one is ignored.
    public mutating func add(_ summary: TemperatureSummary, at time: TimeInterval) {
        for group in summary.groups {
            var line = points[group.group] ?? []
            if let last = line.last, time <= last.time { continue }
            line.append(Point(time: time, celsius: group.maximum))
            points[group.group] = line.count > Self.maximumPoints ? Self.halved(line) : line
        }
    }

    /// The first and the last point stay as they are: they are where the page
    /// was opened and what the sensor reads now.
    private static func halved(_ line: [Point]) -> [Point] {
        let end = line.count - 1
        var kept = [line[0]]
        for i in stride(from: 1, to: end, by: 2) {
            let next = i + 1 < end ? line[i + 1] : line[i]
            kept.append(next.celsius > line[i].celsius ? next : line[i])
        }
        kept.append(line[end])
        return kept
    }

    public subscript(_ group: TemperatureReading.Group) -> [Point] { points[group] ?? [] }
}

extension Array where Element == TemperatureReading {
    /// Those with `query` in their name, their key or the title of their group,
    /// in the same order. All of them for an empty query.
    public func matching(_ query: String, in catalog: TemperatureCatalog = .current) -> [TemperatureReading] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return self }
        return filter { reading in
            [reading.name ?? "", reading.key, catalog.title(of: reading.group)]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }
}
