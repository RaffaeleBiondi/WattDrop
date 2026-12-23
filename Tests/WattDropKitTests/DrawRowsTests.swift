import XCTest
@testable import WattDropKit

final class DrawRowsTests: XCTestCase {

    private func apps(_ watts: Double...) -> [AppPower] {
        watts.enumerated().map { AppPower(pid: Int32($0.offset + 1), name: "App \($0.offset + 1)", watts: $0.element) }
    }

    func testWithoutAReportOneRowHoldsTheRest() {
        let list = DrawRows(apps: apps(5, 2), limit: 4, systemProcesses: nil, macLoad: 20)
        XCTAssertEqual(list.rows.map(\.kind), [
            .app(pid: 1, name: "App 1"), .app(pid: 2, name: "App 2"), .systemAndDisplay])
        XCTAssertEqual(list.rows.last!.watts, 13, accuracy: 1e-9)
        XCTAssertFalse(list.isScaled)
        XCTAssertEqual(list.unlistedApps, 0)
    }

    func testWithAReportExactlyTwoRowsFollowTheApps() {
        let list = DrawRows(apps: apps(5, 2), limit: 4, systemProcesses: 3, macLoad: 20)
        XCTAssertEqual(list.rows.suffix(2).map(\.kind), [.systemProcesses, .otherHardware])
        XCTAssertEqual(list.rows.suffix(2).map(\.watts), [3, 10])
    }

    /// A measured zero is a reading and keeps its row.
    func testIdleSystemProcessesKeepTheirRow() {
        let list = DrawRows(apps: [], limit: 4, systemProcesses: 0, macLoad: 20)
        XCTAssertEqual(list.rows.map(\.watts), [0, 20])
    }

    func testAppsWithoutARowAreInTheRemainder() {
        let list = DrawRows(apps: apps(0.04, 1, 6, 2, 3), limit: 3, systemProcesses: 4, macLoad: 20)
        XCTAssertEqual(list.rows.prefix(3).map(\.watts), [6, 3, 2])
        XCTAssertEqual(list.unlistedApps, 1.04, accuracy: 1e-9)
        XCTAssertEqual(list.rows.last!.watts, 5, accuracy: 1e-9)
    }

    func testExcessIsScaledToTheLoad() {
        let list = DrawRows(apps: apps(8, 4, 2), limit: 2, systemProcesses: 6, macLoad: 10)
        XCTAssertTrue(list.isScaled)
        XCTAssertEqual(list.rows[0].watts, 4, accuracy: 1e-9)
        XCTAssertEqual(list.rows[1].watts, 2, accuracy: 1e-9)
        XCTAssertEqual(list.rows[2].watts, 3, accuracy: 1e-9)
        // All that is left is the app without a row.
        XCTAssertEqual(list.rows[3].watts, 1, accuracy: 1e-9)
        XCTAssertEqual(list.unlistedApps, 1, accuracy: 1e-9)
    }

    func testRowsAlwaysAddUpToTheLoad() {
        for load in [0.001, 0.3, 7, 12, 40, 200] {
            for system in [nil, 0, 0.02, 5, 90] as [Double?] {
                for limit in [0, 1, 4] {
                    let list = DrawRows(apps: apps(6, 0.01, 3, 0.4, 2, 1), limit: limit,
                                        systemProcesses: system, macLoad: load)
                    XCTAssertEqual(list.rows.reduce(0) { $0 + $1.watts }, load, accuracy: 1e-9)
                    XCTAssertTrue(list.rows.allSatisfy { $0.watts >= 0 })
                    XCTAssertEqual(Set(list.rows.map(\.id)).count, list.rows.count)
                    XCTAssertLessThanOrEqual(list.rows.count, limit + (system == nil ? 1 : 2))
                }
            }
        }
    }

    func testNoLoadHasNoRows() {
        for load in [0, -3, .nan, .infinity] as [Double] {
            XCTAssertTrue(DrawRows(apps: apps(1), limit: 4, systemProcesses: 1, macLoad: load).rows.isEmpty)
        }
    }

    func testNonsenseIsLeftOut() {
        let list = DrawRows(apps: apps(.nan, -1, 2, .infinity), limit: 4, systemProcesses: .nan, macLoad: 10)
        XCTAssertEqual(list.rows.map(\.kind), [.app(pid: 3, name: "App 3"), .systemAndDisplay])
        XCTAssertEqual(list.rows.map(\.watts), [2, 8])
    }
}
