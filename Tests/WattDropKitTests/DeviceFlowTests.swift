import XCTest
@testable import WattDropKit

/// How devices fit into a snapshot whose other figures must keep adding up.
final class DeviceFlowTests: XCTestCase {

    func testAnImplausiblePackTemperatureIsLeftOut() {
        XCTAssertEqual(PowerReader.packTemperature(36), 36)
        for value in [nil, 0, -1, 129, .nan] as [Double?] {
            XCTAssertNil(PowerReader.packTemperature(value))
        }
    }

    private func device(_ id: String, _ watts: Double) -> DevicePower {
        DevicePower(id: id, name: id, kind: .other, port: id, watts: watts)
    }

    func testDevicesWithinTheLoadAreLeftAlone() {
        let devices = [device("a", 4), device("b", 6)]
        XCTAssertEqual(PowerReader.fit(devices, within: 30), devices)
        XCTAssertEqual(PowerReader.fit([], within: 0), [])
    }

    /// A phone starts drawing a moment before the system total shows it.
    func testDevicesAheadOfTheLoadAreScaledToIt() {
        let out = PowerReader.fit([device("a", 4), device("b", 12)], within: 8)
        XCTAssertEqual(out[0].watts, 2, accuracy: 1e-9)
        XCTAssertEqual(out[1].watts, 6, accuracy: 1e-9)
        XCTAssertEqual(PowerReader.fit([device("a", 4)], within: 0).map(\.watts), [0])
    }

    /// A held load with fresh devices could show more leaving the Mac than it
    /// uses.
    func testTheGuardHoldsDevicesWithTheLoad() {
        var sampleGuard = SampleGuard()
        let good = PowerSnapshot.chargingWithPhone
        var dropped = good
        dropped.adapterPower = 0
        dropped.systemLoad = 0
        dropped.devices = []

        let held = sampleGuard.reconcile(dropped, previous: good)
        XCTAssertEqual(held.devices, good.devices)
        XCTAssertEqual(held.systemLoad, good.systemLoad)
        // Once only: the second time it is the truth.
        XCTAssertEqual(sampleGuard.reconcile(dropped, previous: held).devices, [])
    }

    func testAPlausibleReadingKeepsItsOwnDevices() {
        var sampleGuard = SampleGuard()
        var fresh = PowerSnapshot.chargingWithPhone
        fresh.devices = []
        XCTAssertEqual(sampleGuard.reconcile(fresh, previous: .chargingWithPhone).devices, [])
    }
}
