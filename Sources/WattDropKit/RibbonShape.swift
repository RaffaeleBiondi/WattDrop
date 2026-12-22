import SwiftUI

// Geometry that has to interpolate, so it lives beside the layout it comes from
// and is covered by the same tests.

/// How a card and the ribbons on its edge share the bare stretch between them:
/// some for the card's round corner, the rest for the fillet that eases the
/// ribbon into the card.
public struct CardJoint: Equatable, Sendable {
    public var cornerRadius: CGFloat
    public var filletRadius: CGFloat

    public init(cornerRadius: CGFloat, filletRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        self.filletRadius = filletRadius
    }

    /// 1 when both curves fit in full, 0 when the ribbon reaches the card's end
    /// and the corner has to be square.
    private func room(_ shoulder: CGFloat) -> CGFloat {
        min(1, max(0, shoulder) / max(0.001, cornerRadius + filletRadius))
    }
    public func corner(shoulder: CGFloat) -> CGFloat { cornerRadius * room(shoulder) }
    public func fillet(shoulder: CGFloat) -> CGFloat { filletRadius * room(shoulder) }
}

/// The Sankey ribbon, as an *animatable* shape.
///
/// `Path(...)` is a static view: SwiftUI has no way to interpolate between two
/// of them, so a ribbon built that way jumps straight to each new reading while
/// the node cards beside it glide, which is what made the panel look jerky.
/// Exposing the edge positions and fillets as `animatableData` lets SwiftUI
/// tween the geometry every frame instead.
public struct RibbonShape: Shape {
    /// Radii of the concave fillets at the four corners. Zero is a plain corner.
    public struct Fillets: Equatable, Sendable {
        public var startTop: CGFloat
        public var startBottom: CGFloat
        public var endTop: CGFloat
        public var endBottom: CGFloat

        public init(startTop: CGFloat = 0, startBottom: CGFloat = 0,
                    endTop: CGFloat = 0, endBottom: CGFloat = 0) {
            self.startTop = startTop
            self.startBottom = startBottom
            self.endTop = endTop
            self.endBottom = endBottom
        }
    }

    /// Where the ribbon leaves the source node.
    public var startTop: CGFloat
    public var startBottom: CGFloat
    /// Where it enters the target node.
    public var endTop: CGFloat
    public var endBottom: CGFloat
    public var fillets: Fillets
    /// Horizontal span. Fixed by the column layout, so it is not animated.
    public var x0: CGFloat
    public var x1: CGFloat
    /// How far the ribbon carries on underneath each card, so that no sliver of
    /// background can show between the two.
    public var tuck: CGFloat

    /// A flow too small to see is still a flow: never drawn thinner than this.
    /// The one exception to the common scale, so it is kept well below what a
    /// watt or two would need; the figure on the card says how little it is.
    public static let hairline: CGFloat = 3

    public init(startTop: CGFloat, startBottom: CGFloat, endTop: CGFloat, endBottom: CGFloat,
                fillets: Fillets = Fillets(), x0: CGFloat, x1: CGFloat, tuck: CGFloat = 0) {
        self.startTop = startTop
        self.startBottom = startBottom
        self.endTop = endTop
        self.endBottom = endBottom
        self.fillets = fillets
        self.x0 = x0
        self.x1 = x1
        self.tuck = tuck
    }

    public typealias Four = AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>>

    public var animatableData: AnimatablePair<Four, Four> {
        get {
            AnimatablePair(
                Four(.init(startTop, startBottom), .init(endTop, endBottom)),
                Four(.init(fillets.startTop, fillets.startBottom), .init(fillets.endTop, fillets.endBottom))
            )
        }
        set {
            startTop = newValue.first.first.first
            startBottom = newValue.first.first.second
            endTop = newValue.first.second.first
            endBottom = newValue.first.second.second
            fillets.startTop = newValue.second.first.first
            fillets.startBottom = newValue.second.first.second
            fillets.endTop = newValue.second.second.first
            fillets.endBottom = newValue.second.second.second
        }
    }

    /// Coordinates are absolute within the diagram, so the proposed rect is
    /// only used to size the view, not to place the path.
    public func path(in rect: CGRect) -> Path {
        let (top0, bottom0) = Self.atLeastHairline(startTop, startBottom)
        let (top1, bottom1) = Self.atLeastHairline(endTop, endBottom)
        // `outward` points from the ribbon to the bare card: up along the top
        // edge, down along the bottom one.
        let upper = edge(from: top0, to: top1, outward: -1, fillets.startTop, fillets.endTop)
        let lower = edge(from: bottom0, to: bottom1, outward: 1, fillets.startBottom, fillets.endBottom)

        var p = Path()
        p.move(to: CGPoint(x: x0 - tuck, y: upper.start.y))
        p.addLine(to: upper.start)
        for c in upper.curves { p.addCurve(to: c.p3, control1: c.p1, control2: c.p2) }
        p.addLine(to: CGPoint(x: x1 + tuck, y: upper.end.y))
        p.addLine(to: CGPoint(x: x1 + tuck, y: lower.end.y))
        p.addLine(to: lower.end)
        for c in lower.curves.reversed() { p.addCurve(to: c.p0, control1: c.p2, control2: c.p1) }
        p.addLine(to: CGPoint(x: x0 - tuck, y: lower.start.y))
        p.closeSubpath()
        return p
    }

    /// Height of the ribbon's centre line at a given x, for whatever rides on it.
    public func centre(atX x: CGFloat) -> CGFloat {
        let line = Self.sweep(x0: x0, y0: (startTop + startBottom) / 2, x1: x1, y1: (endTop + endBottom) / 2)
        return line.point(line.parameter(atX: x)).y
    }

    // MARK: - curves

    private struct Edge {
        var start: CGPoint
        var curves: [Cubic]
        var end: CGPoint
    }

    /// One long side: fillet, sweep, fillet. The sweep is trimmed to where the
    /// fillets meet it, and they leave along its tangent, so there is no corner
    /// anywhere on the way.
    private func edge(from y0: CGFloat, to y1: CGFloat, outward: CGFloat,
                      _ r0: CGFloat, _ r1: CGFloat) -> Edge {
        let sweep = Self.sweep(x0: x0, y0: y0, x1: x1, y1: y1)
        let limit = (x1 - x0) / 3
        let (a, b) = (min(max(0, r0), limit), min(max(0, r1), limit))
        let from = a > 0 ? sweep.parameter(atX: x0 + a) : 0
        let to = b > 0 ? sweep.parameter(atX: x1 - b) : 1
        let body = sweep.trimmed(from: from, to: to)

        var out = Edge(start: body.p0, curves: [body], end: body.p3)
        if a > 0 {
            let foot = CGPoint(x: x0, y: y0 + outward * a)
            let slope = Self.direction(body.p0, body.p1)
            out.start = foot
            out.curves.insert(Cubic(
                p0: foot,
                p1: CGPoint(x: x0, y: foot.y - outward * a * Self.arc),
                p2: CGPoint(x: body.p0.x - slope.dx * a * Self.arc, y: body.p0.y - slope.dy * a * Self.arc),
                p3: body.p0), at: 0)
        }
        if b > 0 {
            let foot = CGPoint(x: x1, y: y1 + outward * b)
            let slope = Self.direction(body.p2, body.p3)
            out.end = foot
            out.curves.append(Cubic(
                p0: body.p3,
                p1: CGPoint(x: body.p3.x + slope.dx * b * Self.arc, y: body.p3.y + slope.dy * b * Self.arc),
                p2: CGPoint(x: x1, y: foot.y - outward * b * Self.arc),
                p3: foot))
        }
        return out
    }

    /// Bezier handle length that makes a quarter circle.
    private static let arc: CGFloat = 0.5523

    /// The S between two heights, level at both ends.
    private static func sweep(x0: CGFloat, y0: CGFloat, x1: CGFloat, y1: CGFloat) -> Cubic {
        let mid = (x0 + x1) / 2
        return Cubic(p0: CGPoint(x: x0, y: y0), p1: CGPoint(x: mid, y: y0),
                     p2: CGPoint(x: mid, y: y1), p3: CGPoint(x: x1, y: y1))
    }

    private static func atLeastHairline(_ top: CGFloat, _ bottom: CGFloat) -> (CGFloat, CGFloat) {
        guard bottom - top < hairline else { return (top, bottom) }
        let middle = (top + bottom) / 2
        return (middle - hairline / 2, middle + hairline / 2)
    }

    private static func direction(_ a: CGPoint, _ b: CGPoint) -> CGVector {
        let (dx, dy) = (b.x - a.x, b.y - a.y)
        let length = max(1e-9, (dx * dx + dy * dy).squareRoot())
        return CGVector(dx: dx / length, dy: dy / length)
    }
}

/// A cubic Bezier that can be cut.
struct Cubic {
    var p0, p1, p2, p3: CGPoint

    func point(_ t: CGFloat) -> CGPoint { split(t).0.p3 }

    /// Where the curve reaches `x`, for curves that only ever move rightwards.
    func parameter(atX x: CGFloat) -> CGFloat {
        var (low, high): (CGFloat, CGFloat) = (0, 1)
        for _ in 0..<30 {
            let t = (low + high) / 2
            if point(t).x < x { low = t } else { high = t }
        }
        return (low + high) / 2
    }

    func trimmed(from a: CGFloat, to b: CGFloat) -> Cubic {
        guard a > 0 || b < 1, a < b else { return self }
        let head = b < 1 ? split(b).0 : self
        return a > 0 ? head.split(a / b).1 : head
    }

    /// De Casteljau.
    private func split(_ t: CGFloat) -> (Cubic, Cubic) {
        func mix(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
        let (a, b, c) = (mix(p0, p1), mix(p1, p2), mix(p2, p3))
        let (d, e) = (mix(a, b), mix(b, c))
        let m = mix(d, e)
        return (Cubic(p0: p0, p1: a, p2: d, p3: m), Cubic(p0: m, p1: e, p2: c, p3: p3))
    }
}

/// Timing shared by everything that moves.
public enum Motion {
    /// How often the sensors are read.
    public static let sampleInterval: TimeInterval = 1.0
    /// How often the per-app list is rebuilt.
    public static let appInterval: TimeInterval = 3.0

    /// A critically damped spring, tuned to settle well inside the gap between
    /// readings.
    ///
    /// The sensors only change about once a second, so there is no more detail
    /// to be had by animating for longer - a slower curve just delays the
    /// number. A spring starts fast, decelerates into rest, and blends its
    /// velocity when a new reading interrupts it mid-flight, so there is none
    /// of the jerk an ease-in-out gets from restarting while still moving.
    ///
    /// `dampingFraction` is exactly 1: anything less overshoots, and a ribbon
    /// that springs past its wattage before settling back is showing a reading
    /// the machine never had.
    public static let flow = Animation.spring(response: 0.42, dampingFraction: 1.0)
    public static let appFlow = Animation.spring(response: 0.5, dampingFraction: 1.0)

    /// The least change worth gliding through, as a share of everything flowing:
    /// about a point of ribbon on the panel.
    static let visibleShare = 0.01

    /// Whether going from one reading to the next moves anything enough to see.
    /// Sensor noise mostly does not, and settles without an animation.
    public static func isVisible(from old: PowerSnapshot, to new: PowerSnapshot) -> Bool {
        guard old.externalConnected == new.externalConnected, old.isCharging == new.isCharging,
              old.devices.map(\.id) == new.devices.map(\.id),
              abs(old.percent - new.percent) < 1 else { return true }
        let changes = [old.adapterPower - new.adapterPower, old.batteryPower - new.batteryPower,
                       old.macLoad - new.macLoad]
            + zip(old.devices, new.devices).map { $0.watts - $1.watts }
        let total = max(new.adapterPower, new.systemLoad)
        return changes.contains { abs($0) > visibleShare * total }
    }
}

public extension RibbonShape {
    /// Builds the shape for a laid-out link.
    init(_ link: SankeyLink, joint: CardJoint = CardJoint(cornerRadius: 0, filletRadius: 0),
         tuck: CGFloat = 0) {
        func fillet(_ shoulder: CGFloat?) -> CGFloat { shoulder.map(joint.fillet) ?? 0 }
        self.init(
            startTop: link.startY.lowerBound,
            startBottom: link.startY.upperBound,
            endTop: link.endY.lowerBound,
            endBottom: link.endY.upperBound,
            fillets: Fillets(
                startTop: fillet(link.startShoulders.top), startBottom: fillet(link.startShoulders.bottom),
                endTop: fillet(link.endShoulders.top), endBottom: fillet(link.endShoulders.bottom)
            ),
            x0: link.xRange.lowerBound,
            x1: link.xRange.upperBound,
            tuck: tuck
        )
    }
}
