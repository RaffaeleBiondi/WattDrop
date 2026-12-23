import Foundation

/// What was last chosen on the Fan page. Every mode keeps its own setting, so
/// going to another and back loses nothing.
public struct FanPreferences: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        case automatic, fixed, curve
    }

    public var mode: Mode
    /// Nil until a speed has been chosen.
    public var fixedRPM: Double?
    /// Nil while the curve is the standard one, which depends on the fan.
    public var curve: FanCurve?

    public init(mode: Mode = .automatic, fixedRPM: Double? = nil, curve: FanCurve? = nil) {
        self.mode = mode
        self.fixedRPM = fixedRPM
        self.curve = curve
    }

    /// The chosen speed. Before there is one, half way up or the present speed
    /// if that is faster, so that trying the mode out never slows a busy fan.
    public func speed(for limits: FanLimits, now rpm: Double? = nil) -> Double {
        if let fixedRPM { return limits.clamp(fixedRPM) }
        let middle = (limits.minimum + limits.maximum) / 2
        return limits.snapped(max(middle, rpm ?? 0))
    }

    /// The chosen curve, brought inside what this fan can do.
    public func curve(for limits: FanLimits) -> FanCurve {
        curve?.fitted(to: limits) ?? .standard(limits)
    }

    /// The two choices of the menu-bar panel. The curve is kept for another time.
    public func atFullSpeed(_ on: Bool, for limits: FanLimits) -> FanPreferences {
        FanPreferences(mode: on ? .fixed : .automatic, fixedRPM: on ? limits.maximum : fixedRPM, curve: curve)
    }

    /// What to ask of the helper. Nil if that takes limits nobody knows.
    public func command(for limits: FanLimits?) -> FanCommand? {
        switch mode {
        case .automatic: return .automatic
        case .fixed: return limits.map { .fixed(rpm: speed(for: $0)) }
        case .curve: return limits.map { .curve(curve(for: $0)) }
        }
    }
}

extension FanCommand {
    public var mode: FanPreferences.Mode {
        switch self {
        case .automatic: return .automatic
        case .fixed: return .fixed
        case .curve: return .curve
        }
    }
}

public enum FanAdvice {
    public static let hot: Double = 75
    /// A fan never sits exactly on its target.
    static let slack: Double = 100

    /// Whether a fixed speed would slow the fan down while the chip is hot.
    public static func slowsHotMac(chosen: Double, rpm: Double?, hottest: Double?) -> Bool {
        guard let rpm, let hottest else { return false }
        return hottest > hot && chosen < rpm - slack
    }
}

extension FanLimits {
    /// What a slider or a drag settles on. The ends count even though they are
    /// not round numbers.
    public static let step: Double = 50

    public func snapped(_ rpm: Double) -> Double {
        let inside = clamp(rpm)
        if inside - minimum < Self.step / 2 { return minimum }
        if maximum - inside < Self.step / 2 { return maximum }
        return clamp((inside / Self.step).rounded() * Self.step)
    }

    func nudged(_ rpm: Double, up: Bool, by step: Double) -> Double {
        clamp(nextMultiple(of: step, from: rpm, up: up))
    }
}

/// The next multiple of `step`, so that nudging lands on round numbers.
private func nextMultiple(of step: Double, from value: Double, up: Bool) -> Double {
    // The margin keeps a value that is a hair off a multiple from being
    // "moved" to that same multiple.
    let steps = value / step
    return (up ? (steps + 1e-6).rounded(.down) + 1 : (steps - 1e-6).rounded(.up) - 1) * step
}

// MARK: - editing

/// Every edit returns a valid curve inside the limits. A point stops at its
/// neighbours' temperatures and never passes them. Its speed pushes theirs
/// along instead, because the fan may not slow down as the Mac gets hotter.
extension FanCurve {
    /// Closest two points can be put, in degrees.
    public static let smallestGap: Double = 1

    public enum Direction: CaseIterable, Sendable { case warmer, cooler, faster, slower }

    public func fitted(to limits: FanLimits) -> FanCurve {
        rebuilt(points.map { Point(celsius: $0.celsius, rpm: limits.clamp($0.rpm)) })
    }

    /// As close to `wanted` as the neighbours and the limits allow. A
    /// coordinate that is not a number is left alone.
    public func moving(_ index: Int, to wanted: Point, limits: FanLimits) -> FanCurve {
        let start = fitted(to: limits)
        var moved = start.points
        guard moved.indices.contains(index) else { return start }

        let coolest = index == 0 ? Self.temperatures.lowerBound : moved[index - 1].celsius + Self.smallestGap
        let warmest = index == moved.count - 1
            ? Self.temperatures.upperBound : moved[index + 1].celsius - Self.smallestGap
        if wanted.celsius.isFinite, coolest <= warmest {
            moved[index].celsius = min(warmest, max(coolest, wanted.celsius))
        }
        if wanted.rpm.isFinite {
            let rpm = limits.clamp(wanted.rpm)
            for i in moved.indices {
                if i < index { moved[i].rpm = min(moved[i].rpm, rpm) }
                if i == index { moved[i].rpm = rpm }
                if i > index { moved[i].rpm = max(moved[i].rpm, rpm) }
            }
        }
        return rebuilt(moved)
    }

    /// `translation` is in unit space and counts from where the drag began, as
    /// does this curve: points that were pushed come back if the drag does. A
    /// coordinate that has hardly moved keeps its exact value.
    public func dragging(_ index: Int, by translation: CGSize, limits: FanLimits) -> FanCurve {
        guard points.indices.contains(index) else { return fitted(to: limits) }
        let warmer = translation.width * (Self.temperatures.upperBound - Self.temperatures.lowerBound)
        let faster = translation.height * (limits.maximum - limits.minimum)
        let from = points[index]
        return moving(index, to: Point(
            celsius: abs(warmer) < 0.5 ? from.celsius : (from.celsius + warmer).rounded(),
            // `snapped` takes a speed that is not a number for full speed.
            rpm: abs(faster) < FanLimits.step / 2 || !faster.isFinite
                ? from.rpm : limits.snapped(from.rpm + faster)), limits: limits)
    }

    public func nudging(_ index: Int, _ direction: Direction, far: Bool = false, limits: FanLimits) -> FanCurve {
        guard points.indices.contains(index) else { return fitted(to: limits) }
        var point = points[index]
        switch direction {
        case .warmer, .cooler:
            point.celsius = nextMultiple(of: far ? 5 : 1, from: point.celsius, up: direction == .warmer)
        case .faster, .slower:
            point.rpm = limits.nudged(point.rpm, up: direction == .faster, by: far ? 5 * FanLimits.step : FanLimits.step)
        }
        return moving(index, to: point, limits: limits)
    }

    /// A new point on the line, which leaves the shape as it is. Nil below the
    /// first point, where there is no line, and where there is no room.
    public func inserting(at celsius: Double) -> (curve: FanCurve, index: Int)? {
        guard points.count < Self.pointCount.upperBound, Self.temperatures.contains(celsius),
              rpm(at: celsius) != nil else { return nil }
        let index = points.firstIndex { $0.celsius > celsius } ?? points.count
        let isLast = index == points.count
        let coolest = points[index - 1].celsius + Self.smallestGap
        let warmest = isLast ? Self.temperatures.upperBound : points[index].celsius - Self.smallestGap
        guard coolest <= warmest else { return nil }
        let place = min(warmest, max(coolest, celsius.rounded()))
        guard let onLine = rpm(at: place) else { return nil }
        let ceiling = isLast ? onLine : points[index].rpm
        var added = points
        added.insert(Point(celsius: place, rpm: min(ceiling, max(points[index - 1].rpm, onLine.rounded()))), at: index)
        return (rebuilt(added), index)
    }

    /// For adding a point without having to aim.
    public func insertingInWidestGap() -> (curve: FanCurve, index: Int)? {
        let ends = points.map(\.celsius) + [Self.temperatures.upperBound]
        let widest = zip(ends, ends.dropFirst()).max { $0.1 - $0.0 < $1.1 - $1.0 }
        return widest.flatMap { inserting(at: ($0.0 + $0.1) / 2) }
    }

    /// Nil if too few would be left.
    public func removing(_ index: Int) -> FanCurve? {
        guard points.indices.contains(index), points.count > Self.pointCount.lowerBound else { return nil }
        var left = points
        left.remove(at: index)
        return rebuilt(left)
    }

    private func rebuilt(_ points: [Point]) -> FanCurve {
        guard let curve = FanCurve(points) else {
            assertionFailure("an edit broke the curve: \(points)")
            return self
        }
        return curve
    }
}

// MARK: - the plot

/// Where things are on the curve editor's plot, in unit space: temperature to
/// the right and speed upwards, both from 0 to 1.
public struct FanPlot: Equatable, Sendable {
    public enum Hit: Equatable, Sendable {
        case point(Int)
        /// On the line, at this temperature.
        case line(celsius: Double)
    }

    public let limits: FanLimits

    public init(limits: FanLimits) { self.limits = limits }

    /// Anything beyond the plot is drawn on its edge.
    public func x(_ celsius: Double) -> Double {
        let range = FanCurve.temperatures
        return share((celsius - range.lowerBound) / (range.upperBound - range.lowerBound))
    }

    public func y(_ rpm: Double) -> Double {
        share((rpm - limits.minimum) / (limits.maximum - limits.minimum))
    }

    public func position(_ point: FanCurve.Point) -> CGPoint {
        CGPoint(x: x(point.celsius), y: y(point.rpm))
    }

    /// The line as drawn: on from the last point at its speed to the edge.
    public func line(_ curve: FanCurve) -> [CGPoint] {
        let points = curve.points.map(position)
        guard let last = points.last, last.x < 1 else { return points }
        return points + [CGPoint(x: 1, y: last.y)]
    }

    /// The area the safety floor closes off, going round its corners.
    public var floor: [CGPoint] {
        [CGPoint(x: x(FanSafety.begins), y: 0), CGPoint(x: x(FanSafety.full), y: 1),
         CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 0)]
    }

    /// Speeds to label: both ends, and the thousands that keep clear of them.
    public var speedTicks: [Double] {
        let clear = (limits.maximum - limits.minimum) * 0.08
        let thousands = stride(from: (limits.minimum / 1000).rounded(.up) * 1000, to: limits.maximum, by: 1000)
        return [limits.minimum]
            + thousands.filter { $0 - limits.minimum >= clear && limits.maximum - $0 >= clear }
            + [limits.maximum]
    }

    /// What is under the pointer. `reach` is how far off it may be, in unit
    /// space, so that a circle on screen stays one on a plot that is not
    /// square. A point wins over the line it sits on.
    public func hit(_ location: CGPoint, curve: FanCurve, reach: CGSize) -> Hit? {
        guard reach.width > 0, reach.height > 0 else { return nil }
        // From here on, 1 is as far as the pointer reaches.
        func scaled(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x / reach.width, y: p.y / reach.height) }
        let target = scaled(location)

        let nearest = curve.points.enumerated()
            .map { (index: $0.offset, distance: distance(scaled(position($0.element)), target)) }
            .min { $0.distance < $1.distance }
        if let nearest, nearest.distance <= 1 { return .point(nearest.index) }

        let corners = line(curve)
        let closest = zip(corners, corners.dropFirst()).map { a, b -> (x: Double, distance: Double) in
            let (p, q) = (scaled(a), scaled(b))
            let (dx, dy) = (q.x - p.x, q.y - p.y)
            let length = dx * dx + dy * dy
            let along = length > 0 ? min(1, max(0, ((target.x - p.x) * dx + (target.y - p.y) * dy) / length)) : 0
            return (a.x + (b.x - a.x) * along,
                    distance(CGPoint(x: p.x + dx * along, y: p.y + dy * along), target))
        }.min { $0.distance < $1.distance }
        guard let closest, closest.distance <= 1 else { return nil }
        let range = FanCurve.temperatures
        // Rounding must not put the end of the line just beyond the range.
        return .line(celsius: min(range.upperBound, range.lowerBound + closest.x * (range.upperBound - range.lowerBound)))
    }

    /// What pressing the button here takes hold of: a point, or a new one put
    /// on the line. Nil where there is neither, or no room for another.
    public func grab(at location: CGPoint, curve: FanCurve, reach: CGSize) -> FanCurveDrag? {
        switch hit(location, curve: curve, reach: reach) {
        case .point(let index):
            return FanCurveDrag(index: index, origin: curve, limits: limits)
        case .line(let celsius):
            return curve.inserting(at: celsius).map { FanCurveDrag(index: $0.index, origin: $0.curve, limits: limits) }
        case nil:
            return nil
        }
    }

    private func share(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }
}

/// One point being dragged. All of the drag is measured from where it began.
public struct FanCurveDrag: Equatable, Sendable {
    public let index: Int
    /// The curve when the button went down, with the new point if it made one.
    public let origin: FanCurve
    let limits: FanLimits

    public func curve(after translation: CGSize) -> FanCurve {
        origin.dragging(index, by: translation, limits: limits)
    }
}
