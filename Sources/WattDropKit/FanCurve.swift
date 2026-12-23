import Foundation

/// What the fan can do, as the Mac reports it.
public struct FanLimits: Codable, Equatable, Sendable {
    public let minimum: Double
    public let maximum: Double

    /// Nil unless the two make sense together.
    public init?(minimum: Double, maximum: Double) {
        guard minimum.isFinite, maximum.isFinite, minimum > 0, maximum > minimum, maximum < 20_000 else { return nil }
        self.minimum = minimum
        self.maximum = maximum
    }

    public func clamp(_ rpm: Double) -> Double {
        rpm.isFinite ? min(maximum, max(minimum, rpm)) : maximum
    }
}

/// Fan speed against temperature, as straight lines between points.
///
/// Below the first point the fan is Apple's, which is the only way it can stop.
public struct FanCurve: Codable, Equatable, Sendable {
    public struct Point: Codable, Equatable, Sendable {
        public var celsius: Double
        public var rpm: Double

        public init(celsius: Double, rpm: Double) {
            self.celsius = celsius
            self.rpm = rpm
        }
    }

    public static let temperatures: ClosedRange<Double> = 30...100
    public static let pointCount: ClosedRange<Int> = 2...8

    public let points: [Point]

    /// Sorts the points. Nil if there are too few or too many, if two share a
    /// temperature, if one is out of range, or if the fan would slow down as the
    /// Mac gets hotter.
    public init?(_ points: [Point]) {
        let sorted = points.sorted { $0.celsius < $1.celsius }
        guard Self.pointCount.contains(sorted.count),
              sorted.allSatisfy({ Self.temperatures.contains($0.celsius) && $0.rpm.isFinite && $0.rpm > 0 }),
              zip(sorted, sorted.dropFirst()).allSatisfy({ $0.celsius < $1.celsius && $0.rpm <= $1.rpm })
        else { return nil }
        self.points = sorted
    }

    /// Goes through the same checks as `init`: this arrives over XPC.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: CodingKeys.self).decode([Point].self, forKey: .points)
        guard let curve = FanCurve(raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "invalid curve"))
        }
        self = curve
    }

    private enum CodingKeys: String, CodingKey { case points }

    /// Nil below the first point, where the fan is Apple's.
    public func rpm(at celsius: Double) -> Double? {
        guard let first = points.first, let last = points.last, celsius >= first.celsius else { return nil }
        guard celsius < last.celsius else { return last.rpm }
        for (a, b) in zip(points, points.dropFirst()) where celsius < b.celsius {
            return a.rpm + (b.rpm - a.rpm) * (celsius - a.celsius) / (b.celsius - a.celsius)
        }
        return last.rpm
    }

    /// Errs on the side of cooling.
    public static func standard(_ limits: FanLimits) -> FanCurve {
        let span = limits.maximum - limits.minimum
        return FanCurve([
            Point(celsius: 55, rpm: limits.minimum),
            Point(celsius: 70, rpm: limits.minimum + span * 0.4),
            Point(celsius: 80, rpm: limits.minimum + span * 0.75),
            Point(celsius: 90, rpm: limits.maximum),
        ])!
    }
}

/// The least the fan may do, whatever was asked of it.
///
/// Nothing while the chip is cool, then a straight line to full speed. On an M5
/// under full load Apple's own control was seen at 5870 of 6550 rpm at 93
/// degrees, so this asks for about the same.
public enum FanSafety {
    public static let begins: Double = 82
    public static let full: Double = 95

    public static func floor(at celsius: Double, limits: FanLimits) -> Double? {
        guard celsius.isFinite else { return limits.maximum }
        guard celsius > begins else { return nil }
        let share = min(1, (celsius - begins) / (full - begins))
        return limits.minimum + (limits.maximum - limits.minimum) * share
    }
}
