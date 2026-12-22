import XCTest
@testable import WattDropKit

final class HistoryCurveTests: XCTestCase {

    private let start = Date(timeIntervalSinceReferenceDate: 780_000_000)

    /// One point every 10 s; nil is a gap.
    private func points(_ battery: [Double?]) -> [HistoryPoint] {
        battery.enumerated().map { i, watts in
            HistoryPoint(
                start: start + Double(i) * 10, width: 10, coveredSeconds: watts == nil ? 0 : 10,
                watts: watts.map { HistoryWatts(input: 1, mac: 2, battery: $0, devices: 3) })
        }
    }

    func testLinesBreakAtGaps() {
        let runs = HistoryCurve.lines(points([nil, 5, 6, nil, nil, 7, nil]), \.battery)
        XCTAssertEqual(runs.count, 2)
        XCTAssertEqual(runs[0].samples.map(\.watts), [5, 5, 6, 6])
        XCTAssertEqual(Set(runs.map(\.id)).count, 2)
    }

    /// A lone bucket has to show as something, so a run spans its whole time
    /// and not just the middle of its buckets.
    func testARunReachesTheEdgesOfItsBuckets() {
        let run = HistoryCurve.lines(points([nil, 5, nil]), \.battery)[0]
        XCTAssertEqual(run.samples.first?.date, start + 10)
        XCTAssertEqual(run.samples.last?.date, start + 20)
    }

    /// Green must stop, and red begin, exactly where the battery turns round.
    func testTheBatteryAreaIsCutWhereItCrossesZero() {
        let areas = HistoryCurve.batteryAreas(points([10, -10]))
        XCTAssertEqual(areas.map(\.isCharging), [true, false])
        XCTAssertEqual(areas[0].samples.last?.watts, 0)
        XCTAssertEqual(areas[0].samples.last?.date, start + 10)
        XCTAssertEqual(areas[1].samples.first, areas[0].samples.last)
        XCTAssertTrue(areas[0].samples.allSatisfy { $0.watts >= 0 })
        XCTAssertTrue(areas[1].samples.allSatisfy { $0.watts <= 0 })
    }

    func testAnIdleBatteryDrawsNoArea() {
        XCTAssertTrue(HistoryCurve.batteryAreas(points([0, 0, 0])).isEmpty)
        XCTAssertEqual(HistoryCurve.batteryAreas(points([5, 0, 0, 0, 5])).count, 2)
    }

    func testAreasBreakAtGaps() {
        XCTAssertEqual(HistoryCurve.batteryAreas(points([5, nil, 5])).count, 2)
    }
}
