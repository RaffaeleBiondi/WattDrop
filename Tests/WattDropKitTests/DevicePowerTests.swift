import XCTest
@testable import WattDropKit

final class DevicePowerTests: XCTestCase {

    func testAccessoriesAreTakenOutOfTheMacsOwnLoad() {
        let s = PowerSnapshot.chargingWithPhone
        XCTAssertEqual(s.deviceLoad, 12.34, accuracy: 1e-9)
        XCTAssertEqual(s.macLoad, 41.93, accuracy: 1e-9)
        XCTAssertEqual(s.macLoad + s.deviceLoad, s.systemLoad, accuracy: 1e-9)
    }

    /// Port and system sensors are not read at the same instant.
    func testAccessoriesNeverExceedTheWholeLoad() {
        var s = PowerSnapshot.chargingWithPhone
        s.systemLoad = 8
        XCTAssertEqual(s.deviceLoad, 8)
        XCTAssertEqual(s.macLoad, 0)
    }

    func testWithoutAccessoriesTheMacIsTheWholeLoad() {
        XCTAssertEqual(PowerSnapshot.sample.macLoad, PowerSnapshot.sample.systemLoad)
    }

    /// Captured from a real 70 W adapter, whose contract reads 68 W.
    func testTheRatingComesFromTheNameNotTheContract() {
        XCTAssertEqual(PowerSnapshot.chargingWithPhone.adapterRating, .rated(70))
    }

    func testANamelessAdapterFallsBackToItsContract() {
        var s = PowerSnapshot.chargingWithPhone
        s.adapterName = "pd charger"
        XCTAssertEqual(s.adapterRating, .negotiated(68))
        s.adapterName = nil
        XCTAssertEqual(s.adapterRating, .negotiated(68))
        s.adapterWatts = nil
        XCTAssertNil(s.adapterRating)
    }

    func testFixturesBalance() {
        for s in [PowerSnapshot.chargingWithPhone, .chargingWithThree, .onBatteryWithTwo, .assistWithPhone] {
            XCTAssertEqual(s.adapterPower - s.batteryPower, s.systemLoad, accuracy: 1e-9)
        }
    }
}
