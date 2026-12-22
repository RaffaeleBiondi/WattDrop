import XCTest
@testable import WattDropKit

final class MotionTests: XCTestCase {

    func testSensorNoiseDoesNotAnimate() {
        let old = PowerSnapshot.chargingWithPhone
        var new = old
        new.adapterPower += 0.2
        new.systemLoad += 0.2
        XCTAssertFalse(Motion.isVisible(from: old, to: old))
        XCTAssertFalse(Motion.isVisible(from: old, to: new))
    }

    func testARealChangeOfAnyFlowAnimates() {
        let old = PowerSnapshot.chargingWithPhone
        var load = old
        load.adapterPower += 3
        load.systemLoad += 3
        XCTAssertTrue(Motion.isVisible(from: old, to: load))

        var phone = old        // the total stays, only its division changes
        phone.devices[0].watts -= 2
        XCTAssertTrue(Motion.isVisible(from: old, to: phone))
    }

    func testANewArrangementAnimatesHoweverSmall() {
        let old = PowerSnapshot.chargingWithPhone
        var gone = old
        gone.devices = []
        XCTAssertTrue(Motion.isVisible(from: old, to: gone))

        var unplugged = old
        unplugged.externalConnected = false
        XCTAssertTrue(Motion.isVisible(from: old, to: unplugged))
    }
}
