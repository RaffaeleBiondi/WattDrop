import XCTest
@testable import WattDropKit

final class FormatTests: XCTestCase {
    /// Two decimals whatever the size, or a column of figures cannot be added.
    func testDiagramFiguresAlwaysCarryTwoDecimals() {
        XCTAssertEqual(Format.flowWatts(87.77), "87.77 W")
        XCTAssertEqual(Format.flowWatts(16.9), "16.90 W")
        XCTAssertEqual(Format.flowWatts(104.69), "104.69 W")
        XCTAssertEqual(Format.flowWatts(5), "5.00 W")
    }

    /// A whole number of centiwatts must survive the trip through `Double`.
    func testCentiwattsPrintExactly() {
        for c in 0...12_000 {
            let flow = DisplayFlows.Flow(id: .mac, centiwatts: c)
            XCTAssertEqual(Format.flowWatts(flow.watts), "\(c / 100).\(c % 100 < 10 ? "0" : "")\(c % 100) W")
        }
    }

    func testAdapterRating() {
        XCTAssertEqual(Format.adapterRating(.rated(70)), "70 W rated")
        XCTAssertEqual(Format.adapterRating(.negotiated(68)), "up to 68 W")
    }

    func testAppWatts() {
        XCTAssertEqual(Format.appWatts(6.44), "6.4 W")
        XCTAssertEqual(Format.appWatts(12.4), "12 W")
    }
}
