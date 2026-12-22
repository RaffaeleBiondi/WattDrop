import XCTest
@testable import WattDropKit

/// Every number on the diagram comes from `DisplayFlows`, so what is pinned
/// here is that the printed figures add up to the last digit.
final class DisplayFlowsTests: XCTestCase {

    private static let states: [PowerSnapshot] = [
        .sample, .charging, .onBattery, .full,
        .chargingWithPhone, .chargingWithThree, .onBatteryWithTwo, .assistWithPhone,
    ]

    private func total(_ flows: [DisplayFlows.Flow]) -> Int {
        flows.reduce(0) { $0 + $1.centiwatts }
    }

    func testSourcesAndSinksBalanceExactly() {
        for state in Self.states {
            let flows = DisplayFlows(state)
            XCTAssertFalse(flows.sources.isEmpty)
            XCTAssertEqual(total(flows.sources), total(flows.sinks))
        }
    }

    /// Rounding each figure by itself is what makes 12.35 + 3.18 read 15.52.
    /// Awkward thirds of a watt would expose it at once.
    func testBalanceSurvivesFiguresThatRoundBadly() {
        for step in 0..<400 {
            let offset = Double(step) * 0.00371
            let devices = (1...3).map {
                DevicePower(id: "p\($0)", name: "d", kind: .other, port: "",
                            watts: Double($0) / 3 + offset)
            }
            for battery in [9.12 + offset / 3, -(9.12 + offset / 3)] {
                let load = 40.005 + offset * 7
                let flows = DisplayFlows(PowerSnapshot(
                    externalConnected: true, adapterPower: load + battery,
                    batteryPower: battery, systemLoad: load, devices: devices))
                XCTAssertEqual(total(flows.sources), total(flows.sinks))
            }
        }
    }

    func testFiguresAreTheOnesInTheSnapshot() {
        let flows = DisplayFlows(.chargingWithPhone)
        XCTAssertEqual(flows.sources.map(\.id), [.adapter])
        XCTAssertEqual(flows.sources.map(\.centiwatts), [6737])
        XCTAssertEqual(flows.sinks.map(\.id), [.mac, .battery, .device("Port-USB-C@1")])
        XCTAssertEqual(flows.sinks.map(\.centiwatts), [4193, 1310, 1234])
    }

    func testBothSourcesWhenTheAdapterIsNotEnough() {
        let flows = DisplayFlows(.assistWithPhone)
        XCTAssertEqual(flows.sources.map(\.id), [.adapter, .battery])
        XCTAssertEqual(flows.sources.map(\.centiwatts), [6737, 2155])
        XCTAssertEqual(flows.sinks.map(\.centiwatts), [7658, 1234])
        XCTAssertEqual(flows.battery, .discharging)
    }

    func testUnpluggedTheBatteryCarriesEverything() {
        let flows = DisplayFlows(.onBatteryWithTwo)
        XCTAssertEqual(flows.sources.map(\.id), [.battery])
        XCTAssertEqual(flows.sources[0].centiwatts, total(flows.sinks))
        XCTAssertEqual(flows.sinks.count, 3)
    }

    /// Just after the cable comes out the pack can still read as filling. With
    /// no adapter there is nothing to fill it from.
    func testUnpluggedTheBatteryIsNeverASink() {
        let flows = DisplayFlows(PowerSnapshot(
            externalConnected: false, batteryPower: 5, systemLoad: 20))
        XCTAssertEqual(flows.sources.map(\.id), [.battery])
        XCTAssertEqual(flows.sinks.map(\.id), [.mac])
        XCTAssertEqual(flows.sources[0].centiwatts, 2000)
    }

    /// Two sensors read a moment apart can claim the battery gives more than
    /// everything takes. The adapter must not come out negative.
    func testBatteryNeverGivesMoreThanIsUsed() {
        let flows = DisplayFlows(PowerSnapshot(
            externalConnected: true, batteryPower: -30, systemLoad: 20))
        XCTAssertEqual(flows.sources.map(\.id), [.battery])
        XCTAssertEqual(flows.sources[0].centiwatts, 2000)
    }

    /// A dropped trickle goes to whoever remains, or the sums would be off by
    /// the crumbs.
    func testTricklesAreDroppedAndTheRestStillBalances() {
        let flows = DisplayFlows(PowerSnapshot(
            externalConnected: true, adapterPower: 20, batteryPower: -0.01, systemLoad: 20.01,
            devices: [DevicePower(id: "a", name: "", kind: .other, port: "", watts: 0.01)]))
        XCTAssertEqual(flows.sources.map(\.id), [.adapter])
        XCTAssertEqual(flows.sinks.map(\.id), [.mac])
        XCTAssertEqual(total(flows.sources), total(flows.sinks))
        XCTAssertEqual(flows.battery, .holding)
    }

    func testBatteryState() {
        XCTAssertEqual(DisplayFlows(.charging).battery, .charging)
        XCTAssertEqual(DisplayFlows(.sample).battery, .discharging)
        XCTAssertEqual(DisplayFlows(.onBattery).battery, .discharging)
        XCTAssertEqual(DisplayFlows(.full).battery, .holding)
    }

    func testNothingFlowing() {
        XCTAssertTrue(DisplayFlows(PowerSnapshot()).isEmpty)
        XCTAssertTrue(DisplayFlows(PowerSnapshot(
            externalConnected: true, batteryPower: .nan, systemLoad: .nan)).isEmpty)
    }
}
