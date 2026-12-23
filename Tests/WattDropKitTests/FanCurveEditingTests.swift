import XCTest
@testable import WattDropKit

final class FanCurveEditingTests: XCTestCase {

    private typealias Point = FanCurve.Point
    private let limits = FanLimits(minimum: 2317, maximum: 6550)!

    private func curve(_ points: (Double, Double)...) -> FanCurve {
        FanCurve(points.map { Point(celsius: $0.0, rpm: $0.1) })!
    }
    private var simple: FanCurve { curve((50, 2500), (70, 4000), (90, 6000)) }

    // MARK: moving

    func testAPointGoesWhereItIsPut() {
        let moved = simple.moving(1, to: Point(celsius: 65, rpm: 3100), limits: limits)
        XCTAssertEqual(moved, curve((50, 2500), (65, 3100), (90, 6000)))
    }

    func testAPointStopsOneDegreeFromItsNeighbours() {
        XCTAssertEqual(simple.moving(1, to: Point(celsius: 20, rpm: 4000), limits: limits).points[1].celsius, 51)
        XCTAssertEqual(simple.moving(1, to: Point(celsius: 99, rpm: 4000), limits: limits).points[1].celsius, 89)
    }

    func testTheOuterPointsStopAtTheEndsOfTheScale() {
        XCTAssertEqual(simple.moving(0, to: Point(celsius: -40, rpm: 2500), limits: limits).points[0].celsius, 30)
        XCTAssertEqual(simple.moving(2, to: Point(celsius: 400, rpm: 6000), limits: limits).points[2].celsius, 100)
    }

    func testRaisingAPointPushesTheHotterOnesUp() {
        XCTAssertEqual(simple.moving(0, to: Point(celsius: 50, rpm: 5000), limits: limits),
                       curve((50, 5000), (70, 5000), (90, 6000)))
    }

    func testLoweringAPointPushesTheCoolerOnesDown() {
        XCTAssertEqual(simple.moving(2, to: Point(celsius: 90, rpm: 3000), limits: limits),
                       curve((50, 2500), (70, 3000), (90, 3000)))
    }

    func testSpeedStaysWithinTheLimits() {
        XCTAssertEqual(simple.moving(2, to: Point(celsius: 90, rpm: 9000), limits: limits).points[2].rpm, 6550)
        XCTAssertEqual(simple.moving(0, to: Point(celsius: 50, rpm: 0), limits: limits).points[0].rpm, 2317)
    }

    func testWhatIsNotANumberOrNotAPointChangesNothing() {
        XCTAssertEqual(simple.moving(1, to: Point(celsius: .nan, rpm: .infinity), limits: limits), simple)
        XCTAssertEqual(simple.moving(3, to: Point(celsius: 60, rpm: 3000), limits: limits), simple)
        XCTAssertEqual(simple.moving(-1, to: Point(celsius: 60, rpm: 3000), limits: limits), simple)
        XCTAssertEqual(simple.dragging(1, by: CGSize(width: CGFloat.nan, height: .nan), limits: limits), simple)
        XCTAssertEqual(simple.nudging(9, .faster, limits: limits), simple)
    }

    /// A valid curve can come from elsewhere with points closer than the editor
    /// would put them.
    func testAPointWithNoRoomKeepsItsTemperature() {
        let tight = curve((60, 3000), (60.4, 3500), (60.8, 4000))
        XCTAssertEqual(tight.moving(1, to: Point(celsius: 80, rpm: 3600), limits: limits),
                       curve((60, 3000), (60.4, 3600), (60.8, 4000)))
    }

    // MARK: dragging

    func testADragSettlesOnWholeDegreesAndRoundSpeeds() {
        let moved = simple.dragging(1, by: CGSize(width: 0.1, height: 0.1), limits: limits).points[1]
        XCTAssertEqual(moved, Point(celsius: 77, rpm: 4400))
    }

    /// Picking a point up, or sliding it sideways, must not round its speed.
    func testACoordinateThatHardlyMovedKeepsItsExactValue() {
        let exact = curve((50.5, 2511), (70, 4013), (90, 6000))
        XCTAssertEqual(exact.dragging(1, by: .zero, limits: limits), exact)
        XCTAssertEqual(exact.dragging(1, by: CGSize(width: 0.1, height: 0.001), limits: limits).points[1],
                       Point(celsius: 77, rpm: 4013))
        XCTAssertEqual(exact.dragging(0, by: CGSize(width: 0.001, height: 0.1), limits: limits).points[0].celsius, 50.5)
    }

    func testADragReachesBothEndsExactly() {
        XCTAssertEqual(simple.dragging(0, by: CGSize(width: 0, height: -2), limits: limits).points[0].rpm, 2317)
        XCTAssertEqual(simple.dragging(2, by: CGSize(width: 0, height: 2), limits: limits).points[2].rpm, 6550)
    }

    func testPushedPointsComeBackWithTheDrag() {
        XCTAssertNotEqual(simple.dragging(0, by: CGSize(width: 0, height: 0.9), limits: limits).points[2], simple.points[2])
        XCTAssertEqual(simple.dragging(0, by: CGSize(width: 0, height: 0.001), limits: limits), simple)
    }

    // MARK: nudging

    func testNudgesLandOnRoundNumbers() {
        let uneven = curve((50, 2317), (70, 4013), (90, 6000))
        XCTAssertEqual(uneven.nudging(1, .faster, limits: limits).points[1].rpm, 4050)
        XCTAssertEqual(uneven.nudging(1, .slower, limits: limits).points[1].rpm, 4000)
        XCTAssertEqual(uneven.nudging(1, .faster, far: true, limits: limits).points[1].rpm, 4250)
        XCTAssertEqual(uneven.nudging(1, .warmer, limits: limits).points[1].celsius, 71)
        XCTAssertEqual(uneven.nudging(1, .cooler, limits: limits).points[1].celsius, 69)
        XCTAssertEqual(uneven.nudging(1, .cooler, far: true, limits: limits).points[1].celsius, 65)
    }

    func testANudgeAlwaysMovesOnFromARoundNumber() {
        XCTAssertEqual(simple.nudging(1, .faster, limits: limits).points[1].rpm, 4050)
        XCTAssertEqual(simple.nudging(1, .slower, limits: limits).points[1].rpm, 3950)
        var point = simple
        for _ in 0..<200 { point = point.nudging(2, .faster, limits: limits) }
        XCTAssertEqual(point.points[2].rpm, 6550)
        for _ in 0..<200 { point = point.nudging(0, .slower, limits: limits) }
        XCTAssertEqual(point.points[0].rpm, 2317)
    }

    // MARK: adding and removing

    func testAPointIsAddedOnTheLine() throws {
        let added = try XCTUnwrap(simple.inserting(at: 60.2))
        XCTAssertEqual(added.index, 1)
        XCTAssertEqual(added.curve.points[1], Point(celsius: 60, rpm: 3250))
        for celsius in stride(from: 50.0, through: 100, by: 2.5) {
            XCTAssertEqual(added.curve.rpm(at: celsius)!, simple.rpm(at: celsius)!, accuracy: 1)
        }
    }

    func testAPointCanBeAddedBeyondTheLast() throws {
        let added = try XCTUnwrap(simple.inserting(at: 97))
        XCTAssertEqual(added.index, 3)
        XCTAssertEqual(added.curve.points[3], Point(celsius: 97, rpm: 6000))
        XCTAssertEqual(try XCTUnwrap(simple.inserting(at: 100)).curve.points.last?.celsius, 100)
    }

    func testNoPointIsAddedWhereThereIsNoLineOrNoRoom() {
        XCTAssertNil(simple.inserting(at: 49))
        XCTAssertNil(simple.inserting(at: 101))
        XCTAssertNil(simple.inserting(at: .nan))
        XCTAssertNil(curve((50, 3000), (51.5, 4000), (90, 5000)).inserting(at: 50.7))
        XCTAssertNil(curve((50, 3000), (100, 4000)).inserting(at: 100))
    }

    func testAPointBesideAnotherKeepsItsDistance() {
        XCTAssertEqual(simple.inserting(at: 50.1)?.curve.points[1].celsius, 51)
        XCTAssertEqual(simple.inserting(at: 69.9)?.curve.points[1].celsius, 69)
    }

    func testThereAreNeverMoreThanEightPointsNorFewerThanTwo() {
        var full = simple
        while let more = full.insertingInWidestGap() { full = more.curve }
        XCTAssertEqual(full.points.count, 8)
        XCTAssertNil(full.inserting(at: 60))
        var few = full
        while let less = few.removing(0) { few = less }
        XCTAssertEqual(few.points.count, 2)
        XCTAssertNil(simple.removing(7))
    }

    func testTheWidestGapIsFilledFirst() {
        XCTAssertEqual(curve((40, 2400), (50, 3000), (90, 6000)).insertingInWidestGap()?.curve.points[2].celsius, 70)
        XCTAssertEqual(curve((40, 2400), (50, 3000)).insertingInWidestGap()?.curve.points[2].celsius, 75)
    }

    // MARK: other limits

    func testACurveFitsAnotherFan() {
        let slow = FanLimits(minimum: 3000, maximum: 5000)!
        XCTAssertEqual(simple.fitted(to: slow), curve((50, 3000), (70, 4000), (90, 5000)))
    }

    // MARK: the plot

    func testThePlotSpansTheScale() {
        let plot = FanPlot(limits: limits)
        XCTAssertEqual(plot.position(Point(celsius: 30, rpm: 2317)), .zero)
        XCTAssertEqual(plot.position(Point(celsius: 100, rpm: 6550)), CGPoint(x: 1, y: 1))
        XCTAssertEqual(plot.x(120), 1)
        XCTAssertEqual(plot.y(0), 0)
        XCTAssertEqual(plot.y(.nan), 0)
        XCTAssertEqual(plot.speedTicks, [2317, 3000, 4000, 5000, 6000, 6550])
        XCTAssertEqual(FanPlot(limits: FanLimits(minimum: 1900, maximum: 4100)!).speedTicks, [1900, 3000, 4100])
    }

    func testTheDrawnFloorIsTheSafetyFloor() {
        let plot = FanPlot(limits: limits)
        let half = (FanSafety.begins + FanSafety.full) / 2
        let (a, b) = (plot.floor[0], plot.floor[1])
        XCTAssertEqual((a.x + b.x) / 2, plot.x(half), accuracy: 1e-9)
        XCTAssertEqual((a.y + b.y) / 2, plot.y(FanSafety.floor(at: half, limits: limits)!), accuracy: 1e-9)
    }

    func testHitting() {
        let plot = FanPlot(limits: limits)
        let reach = CGSize(width: 0.02, height: 0.05)
        let middle = plot.position(simple.points[1])
        XCTAssertEqual(plot.hit(middle, curve: simple, reach: reach), .point(1))
        XCTAssertEqual(plot.hit(CGPoint(x: middle.x + 0.019, y: middle.y), curve: simple, reach: reach), .point(1))
        XCTAssertEqual(plot.hit(CGPoint(x: middle.x, y: middle.y - 0.049), curve: simple, reach: reach), .point(1))
        XCTAssertNil(plot.hit(CGPoint(x: middle.x, y: middle.y - 0.3), curve: simple, reach: reach))
        XCTAssertNil(plot.hit(.zero, curve: simple, reach: reach), "there is no line below the first point")
        XCTAssertNil(plot.hit(middle, curve: simple, reach: .zero))

        let onLine = CGPoint(x: plot.x(60), y: plot.y(3250))
        guard case .line(let celsius) = plot.hit(onLine, curve: simple, reach: reach) else { return XCTFail("missed") }
        XCTAssertEqual(celsius, 60, accuracy: 0.01)
        guard case .line(let beyond) = plot.hit(CGPoint(x: 1, y: plot.y(6000)), curve: simple, reach: reach)
        else { return XCTFail("missed the end of the line") }
        XCTAssertEqual(beyond, 100, accuracy: 0.01)
    }

    func testTheNearerOfTwoPointsIsHit() {
        let plot = FanPlot(limits: limits)
        let close = curve((60, 4000), (61, 4000))
        let reach = CGSize(width: 0.05, height: 0.05)
        XCTAssertEqual(plot.hit(CGPoint(x: plot.x(60.4), y: plot.y(4000)), curve: close, reach: reach), .point(0))
        XCTAssertEqual(plot.hit(CGPoint(x: plot.x(60.6), y: plot.y(4000)), curve: close, reach: reach), .point(1))
    }

    func testPressingTakesHoldOfAPointOrMakesOne() throws {
        let plot = FanPlot(limits: limits)
        let reach = CGSize(width: 0.02, height: 0.05)
        let held = try XCTUnwrap(plot.grab(at: plot.position(simple.points[1]), curve: simple, reach: reach))
        XCTAssertEqual(held.curve(after: .zero), simple, "a click on a point changes nothing")
        XCTAssertEqual(held.curve(after: CGSize(width: 0.1, height: 0.1)).points[1], Point(celsius: 77, rpm: 4400))

        let made = try XCTUnwrap(plot.grab(at: CGPoint(x: plot.x(60), y: plot.y(3250)), curve: simple, reach: reach))
        XCTAssertEqual(made.index, 1)
        XCTAssertEqual(made.curve(after: .zero).points[1], Point(celsius: 60, rpm: 3250))
        XCTAssertEqual(made.curve(after: CGSize(width: 0, height: 0.2)).points[1].rpm, 4100)

        XCTAssertNil(plot.grab(at: CGPoint(x: 0.1, y: 0.9), curve: simple, reach: reach))
        var full = simple
        while let more = full.insertingInWidestGap() { full = more.curve }
        XCTAssertNil(plot.grab(at: CGPoint(x: 1, y: plot.y(6000)), curve: full, reach: CGSize(width: 0.001, height: 0.01)))
    }

    // MARK: preferences

    func testEachModeKeepsItsSetting() throws {
        var saved = FanPreferences(mode: .fixed, fixedRPM: 4200, curve: simple)
        XCTAssertEqual(saved.command(for: limits), .fixed(rpm: 4200))
        saved.mode = .curve
        XCTAssertEqual(saved.command(for: limits), .curve(simple))
        saved.mode = .automatic
        XCTAssertEqual(saved.command(for: limits), .automatic)
        let back = try JSONDecoder().decode(FanPreferences.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(back, saved)
    }

    func testNothingIsAskedOfAFanWhoseLimitsAreUnknown() {
        XCTAssertNil(FanPreferences(mode: .fixed, fixedRPM: 4200).command(for: nil))
        XCTAssertNil(FanPreferences(mode: .curve).command(for: nil))
        XCTAssertEqual(FanPreferences().command(for: nil), .automatic)
    }

    func testTheFirstFixedSpeedNeverSlowsTheFan() {
        XCTAssertEqual(FanPreferences().speed(for: limits, now: 2317), 4450)
        XCTAssertEqual(FanPreferences().speed(for: limits, now: 5810), 5800)
        XCTAssertEqual(FanPreferences(fixedRPM: 9000).speed(for: limits, now: 3000), 6550)
    }

    func testSnappingKeepsTheEnds() {
        XCTAssertEqual(limits.snapped(2330), 2317)
        XCTAssertEqual(limits.snapped(2349), 2350)
        XCTAssertEqual(limits.snapped(6540), 6550)
        XCTAssertEqual(limits.snapped(4012), 4000)
        XCTAssertEqual(limits.snapped(-5), 2317)
    }

    func testTheWarningNeedsBothAHotMacAndASlowerFan() {
        XCTAssertTrue(FanAdvice.slowsHotMac(chosen: 3000, rpm: 4500, hottest: 80))
        XCTAssertFalse(FanAdvice.slowsHotMac(chosen: 3000, rpm: 4500, hottest: 75))
        XCTAssertFalse(FanAdvice.slowsHotMac(chosen: 5000, rpm: 4500, hottest: 90))
        XCTAssertFalse(FanAdvice.slowsHotMac(chosen: 3000, rpm: 3015, hottest: 90), "the fan is on its target")
        XCTAssertFalse(FanAdvice.slowsHotMac(chosen: 3000, rpm: nil, hottest: 90))
        XCTAssertFalse(FanAdvice.slowsHotMac(chosen: 3000, rpm: 4500, hottest: nil))
    }

    // MARK: fuzzing

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// An edit that broke a curve would trap on the assertion in `rebuilt`;
    /// this checks the promises on top of that, from curves with points as
    /// close as a valid one can have them.
    func testNoSequenceOfEditsBreaksACurve() {
        var random = SplitMix(state: 20_261_223)
        func number(_ range: ClosedRange<Double>) -> Double {
            switch Int.random(in: 0..<40, using: &random) {
            case 0: return .nan
            case 1: return .infinity
            case 2: return -.infinity
            case 3: return range.lowerBound
            case 4: return range.upperBound
            default: return Double.random(in: range, using: &random)
            }
        }
        for _ in 0..<120 {
            var limits = self.limits
            var curve = FanCurve.standard(limits)
            if Bool.random(using: &random) {
                let start = Double.random(in: 30...99, using: &random)
                curve = FanCurve((0..<Int.random(in: 2...8, using: &random)).map {
                    Point(celsius: start + Double($0) * 0.1, rpm: 2317 + Double($0) * 500)
                })!
            }
            for _ in 0..<100 {
                let index = Int.random(in: -1...8, using: &random)
                let before = curve.points.count
                var expected = [before]
                switch Int.random(in: 0..<7, using: &random) {
                case 0:
                    curve = curve.moving(index, to: Point(celsius: number(-20...150), rpm: number(-1000...9000)), limits: limits)
                case 1:
                    curve = curve.dragging(index, by: CGSize(width: number(-1.5...1.5), height: number(-1.5...1.5)), limits: limits)
                case 2:
                    curve = curve.nudging(index, .allCases.randomElement(using: &random)!, far: .random(using: &random), limits: limits)
                case 3:
                    if let added = curve.inserting(at: number(20...110)) {
                        XCTAssertTrue(added.curve.points.indices.contains(added.index))
                        curve = added.curve
                        expected = [before + 1]
                    }
                case 4:
                    if let added = curve.insertingInWidestGap() { curve = added.curve; expected = [before + 1] }
                case 5:
                    if let less = curve.removing(index) { curve = less; expected = [before - 1] }
                default:
                    let low = Double.random(in: 1000...4000, using: &random)
                    limits = FanLimits(minimum: low, maximum: low + Double.random(in: 1...5000, using: &random))!
                    curve = curve.fitted(to: limits)
                }
                XCTAssertEqual([curve.points.count], expected)
                XCTAssertNotNil(FanCurve(curve.points))
                XCTAssertTrue(curve.points.allSatisfy { (limits.minimum...limits.maximum).contains($0.rpm) })

                let plot = FanPlot(limits: limits)
                let hit = plot.hit(CGPoint(x: number(-0.2...1.2), y: number(-0.2...1.2)), curve: curve,
                                   reach: CGSize(width: 0.1, height: 0.1))
                switch hit {
                case .point(let i): XCTAssertTrue(curve.points.indices.contains(i))
                case .line(let celsius): XCTAssertNotNil(curve.rpm(at: celsius + 1e-9))
                case nil: break
                }
            }
        }
    }

    func testAnEditMovesOnlyWhatItSays() {
        var random = SplitMix(state: 7)
        for _ in 0..<5000 {
            let index = Int.random(in: 0...2, using: &random)
            let wanted = Point(celsius: .random(in: 0...120, using: &random), rpm: .random(in: 0...9000, using: &random))
            let moved = simple.moving(index, to: wanted, limits: limits)
            XCTAssertEqual(moved.points[index].rpm, limits.clamp(wanted.rpm))
            for i in 0...2 where i != index {
                XCTAssertEqual(moved.points[i].celsius, simple.points[i].celsius)
                if i < index { XCTAssertLessThanOrEqual(moved.points[i].rpm, simple.points[i].rpm) }
                if i > index { XCTAssertGreaterThanOrEqual(moved.points[i].rpm, simple.points[i].rpm) }
            }
            XCTAssertTrue(zip(moved.points, moved.points.dropFirst()).allSatisfy { $1.celsius - $0.celsius >= 1 })
        }
    }

    /// The panel's two buttons, next to a window that knows more.
    func testFullSpeedAndBackKeepsTheCurve() {
        let limits = FanLimits(minimum: 2000, maximum: 6000)!
        let mine = FanPreferences(mode: .curve, fixedRPM: 3000, curve: .standard(limits))
        let full = mine.atFullSpeed(true, for: limits)
        XCTAssertEqual(full.command(for: limits), .fixed(rpm: 6000))
        let back = full.atFullSpeed(false, for: limits)
        XCTAssertEqual(back.command(for: limits), .automatic)
        XCTAssertEqual(back.curve, mine.curve)
    }
}
