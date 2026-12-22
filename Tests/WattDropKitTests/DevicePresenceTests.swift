import XCTest
@testable import WattDropKit

final class DevicePresenceTests: XCTestCase {

    func testALeakIsNotADevice() {
        var p = DevicePresence()
        XCTAssertFalse(p.update(watts: 0.09, connected: true, at: 0))
        XCTAssertTrue(p.update(watts: 0.10, connected: true, at: 1))
    }

    /// A phone that has finished charging draws next to nothing in between
    /// sips. It must not blink in and out of the diagram.
    func testADeviceSurvivesAShortLull() {
        var p = DevicePresence()
        _ = p.update(watts: 5, connected: true, at: 0)
        XCTAssertTrue(p.update(watts: 0, connected: true, at: 1))
        XCTAssertTrue(p.update(watts: 0, connected: true, at: 5.9))
        XCTAssertTrue(p.update(watts: 0.03, connected: true, at: 6.5), "still drawing")
        XCTAssertTrue(p.update(watts: 0, connected: true, at: 7))
        XCTAssertTrue(p.update(watts: 0, connected: true, at: 11.9))
        XCTAssertFalse(p.update(watts: 0, connected: true, at: 12))
    }

    /// Between the two thresholds nothing changes, whichever side it came from.
    func testTheBandBetweenTheThresholdsHoldsTheState() {
        var absent = DevicePresence(), present = DevicePresence()
        _ = present.update(watts: 1, connected: true, at: 0)
        for second in 1...20 {
            XCTAssertFalse(absent.update(watts: 0.05, connected: true, at: TimeInterval(second)))
            XCTAssertTrue(present.update(watts: 0.05, connected: true, at: TimeInterval(second)))
        }
    }

    func testAPulledCableIsBelievedAtOnce() {
        var p = DevicePresence()
        _ = p.update(watts: 5, connected: true, at: 0)
        XCTAssertFalse(p.update(watts: 5, connected: false, at: 0.5), "the sensor lags the cable")
    }

    /// Fifteen seconds between readings say nothing about when the draw ended.
    func testASlowCadenceStillWaitsForASecondLook() {
        var p = DevicePresence()
        _ = p.update(watts: 5, connected: true, at: 0)
        XCTAssertTrue(p.update(watts: 0, connected: true, at: 15))
        XCTAssertFalse(p.update(watts: 0, connected: true, at: 30))
    }

    /// A failed reading is neither a draw nor a lull that can go on for ever.
    func testAMissingReadingCountsAsALull() {
        var p = DevicePresence()
        XCTAssertFalse(p.update(watts: nil, connected: true, at: 0))
        _ = p.update(watts: 5, connected: true, at: 1)
        XCTAssertTrue(p.update(watts: nil, connected: true, at: 2))
        XCTAssertFalse(p.update(watts: nil, connected: true, at: 7))
    }
}

final class LookScheduleTests: XCTestCase {

    private func looks(at times: [TimeInterval]) -> [TimeInterval] {
        var s = LookSchedule()
        s.restart(at: times[0])
        return times.filter { s.isDue(at: $0) }
    }

    func testLooksThinOutAndStop() {
        XCTAssertEqual(looks(at: (100...160).map(TimeInterval.init)), [100, 101, 103, 106, 110])
    }

    /// With the panel closed the next reading comes after the window is over.
    /// One look is still owed, since enumeration was not finished at the first.
    func testASlowCadenceGetsOneLateLook() {
        XCTAssertEqual(looks(at: [0, 15, 30, 45]), [0, 15])
    }

    func testNothingIsDueUntilStartedOrAfterFinishing() {
        var s = LookSchedule()
        XCTAssertFalse(s.isDue(at: 5))
        s.restart(at: 5)
        XCTAssertTrue(s.isDue(at: 5))
        s.finish()
        XCTAssertFalse(s.isDue(at: 6))
        s.restart(at: 7)
        XCTAssertTrue(s.isDue(at: 7))
    }
}
