import XCTest
@testable import WattDropKit

/// Fixtures mirror the shape of a real `AppleSmartBattery` entry on Apple
/// Silicon, captured from `ioreg -arn AppleSmartBattery`.
private func props(
    telemetry: [String: Any]? = nil,
    external: Bool = true,
    charging: Bool = false,
    fullyCharged: Bool = false,
    current: Int = 79,
    maxCap: Int = 100,
    voltage: Int = 13228,
    amperage: Int = 0,
    notChargingReason: Int = 0
) -> [String: Any] {
    var d: [String: Any] = [
        "ExternalConnected": external,
        "IsCharging": charging,
        "FullyCharged": fullyCharged,
        "CurrentCapacity": current,
        "MaxCapacity": maxCap,
        "Voltage": voltage,
        "Amperage": amperage,
        "DesignCapacity": 6249,
        "NominalChargeCapacity": 6055,
        "CycleCount": 23,
        "Temperature": 2982,
        "TimeRemaining": 65535,
        "AdapterDetails": ["Watts": 94, "Name": "96W USB-C Power Adapter"],
        "ChargerData": ["NotChargingReason": notChargingReason],
    ]
    if let telemetry { d["PowerTelemetryData"] = telemetry }
    return d
}

/// The same node on macOS 27.3, where the capacity keys exist only inside
/// `BatteryData`, and neither `Temperature` nor `CellVoltage` is published.
private func macOS27Props() -> [String: Any] {
    [
        "ExternalConnected": false,
        "IsCharging": false,
        "FullyCharged": false,
        "CurrentCapacity": 58,
        "MaxCapacity": 100,
        "Voltage": 12078,
        "Amperage": -1200,
        "CycleCount": 87,
        "BatteryData": [
            "DesignCapacity": 6249,
            "NominalChargeCapacity": 5751,
            "AppleRawMaxCapacity": 5599,
            "AppleRawCurrentCapacity": 3192,
        ],
    ]
}

final class SmartBatteryReaderTests: XCTestCase {

    /// The reference screenshot's state: a load bigger than the adapter can
    /// cover, with the battery making up the difference.
    func testDischargingOnACMatchesReference() {
        let s = SmartBatteryReader.snapshot(from: props(
            telemetry: [
                "SystemPowerIn": 87770,
                "BatteryPower": -16920,
                "SystemLoad": 104690,
            ],
            notChargingReason: 4194305
        ))
        XCTAssertEqual(s.adapterPower, 87.77, accuracy: 0.001)
        XCTAssertEqual(s.batteryPower, -16.92, accuracy: 0.001)
        XCTAssertEqual(s.systemLoad, 104.69, accuracy: 0.001)
        XCTAssertEqual(s.batteryOutput, 16.92, accuracy: 0.001)
        XCTAssertEqual(s.batteryInput, 0)
        XCTAssertTrue(s.chargingPaused)
        XCTAssertEqual(s.percent, 79)
    }

    /// Conservation of energy is the invariant the whole diagram rests on.
    func testFlowsBalance() {
        let s = SmartBatteryReader.snapshot(from: props(
            telemetry: ["SystemPowerIn": 87770, "BatteryPower": -16920, "SystemLoad": 104690]
        ))
        XCTAssertEqual(s.adapterPower - s.batteryPower, s.systemLoad, accuracy: 0.01)
    }

    /// When the firmware samples the three figures a moment apart they can
    /// disagree; the load is recomputed so the ribbons still add up.
    func testInconsistentSamplesAreReconciled() {
        let s = SmartBatteryReader.snapshot(from: props(
            telemetry: ["SystemPowerIn": 90000, "BatteryPower": -10000, "SystemLoad": 70000]
        ))
        XCTAssertEqual(s.systemLoad, 100, accuracy: 0.01)
        XCTAssertEqual(s.adapterPower - s.batteryPower, s.systemLoad, accuracy: 0.01)
    }

    func testChargingHasPositiveBatteryPower() {
        let s = SmartBatteryReader.snapshot(from: props(
            telemetry: ["SystemPowerIn": 60000, "BatteryPower": 25000, "SystemLoad": 35000],
            charging: true
        ))
        XCTAssertEqual(s.batteryInput, 25, accuracy: 0.001)
        XCTAssertEqual(s.batteryOutput, 0)
        XCTAssertFalse(s.chargingPaused, "charging is not paused")
    }

    /// Unplugged, the adapter node must vanish and the battery must cover the
    /// whole load, even if the firmware still reports a stale adapter figure.
    func testUnpluggedZeroesTheAdapter() {
        let s = SmartBatteryReader.snapshot(from: props(
            telemetry: ["SystemPowerIn": 12000, "BatteryPower": -14500, "SystemLoad": 14500],
            external: false
        ))
        XCTAssertEqual(s.adapterPower, 0)
        XCTAssertEqual(s.batteryOutput, 14.5, accuracy: 0.001)
        XCTAssertEqual(s.systemLoad, 14.5, accuracy: 0.001)
        XCTAssertFalse(s.chargingPaused)
    }

    /// Intel Macs and any machine without PowerTelemetryData fall back to
    /// pack voltage x pack current, where a negative amperage is a discharge.
    func testFallsBackToVoltageTimesAmperage() {
        let s = SmartBatteryReader.snapshot(from: props(
            telemetry: nil, amperage: -2000
        ))
        // 13.228 V x -2.0 A = -26.456 W
        XCTAssertEqual(s.batteryPower, -26.456, accuracy: 0.01)
    }

    func testFullyChargedIsNotReportedAsPaused() {
        let s = SmartBatteryReader.snapshot(from: props(
            telemetry: ["SystemPowerIn": 19000, "BatteryPower": 0, "SystemLoad": 19000],
            fullyCharged: true, current: 100, notChargingReason: 4194305
        ))
        XCTAssertFalse(s.chargingPaused)
        XCTAssertEqual(s.percent, 100)
    }

    func testHealthAndVitals() {
        let s = SmartBatteryReader.snapshot(from: props(telemetry: ["SystemPowerIn": 0, "BatteryPower": 0, "SystemLoad": 0]))
        XCTAssertEqual(s.health ?? 0, 6055.0 / 6249.0 * 100, accuracy: 0.01)
        XCTAssertEqual(s.cycleCount, 23)
        XCTAssertEqual(s.temperature ?? 0, 29.82, accuracy: 0.01)
        XCTAssertNil(s.timeRemaining, "65535 means unknown")
        XCTAssertEqual(s.adapterWatts, 94)
    }

    /// macOS 27 moved the capacity keys into `BatteryData`. Missing them there
    /// leaves the panel with no health and no runtime.
    func testCapacitiesAreFoundInBatteryData() throws {
        let s = SmartBatteryReader.snapshot(from: macOS27Props())
        XCTAssertEqual(try XCTUnwrap(s.health), 5751.0 / 6249.0 * 100, accuracy: 0.001)
        // No CellVoltage to count, so the pack is taken as 3 cells: 11.4 V.
        XCTAssertEqual(try XCTUnwrap(s.remainingWh), 3.192 * 11.4, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(s.fullWh), 5.751 * 11.4, accuracy: 0.001)
        XCTAssertEqual(s.percent, 58)
        XCTAssertEqual(s.cycleCount, 87)
        XCTAssertNil(s.temperature, "not published here, so not invented")
    }

    /// Where both places carry a key, the top level is the one older systems
    /// have always been read from, so it must keep winning.
    /// Without a remaining energy the panel cannot say how long is left.
    func testRemainingEnergyIsFoundWithoutTheRawKey() throws {
        func remaining(_ keys: [String: Any]) -> Double? {
            SmartBatteryReader.snapshot(from: [
                "CurrentCapacity": 50, "MaxCapacity": 100,
                "BatteryData": keys.merging(["CellVoltage": [3900, 3900, 3900]]) { a, _ in a },
            ]).remainingWh
        }
        let full = 6000.0, volts = 11.4
        XCTAssertEqual(try XCTUnwrap(remaining(["RemainingCapacity": 2900, "NominalChargeCapacity": full])),
                       2.9 * volts, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(remaining(["NominalChargeCapacity": full])), 3.0 * volts, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(remaining(["AppleRawMaxCapacity": full])), 3.0 * volts, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(remaining(["AppleRawCurrentCapacity": 2800, "RemainingCapacity": 2900])),
                       2.8 * volts, accuracy: 0.001, "the raw key still comes first")
        XCTAssertNil(remaining([:]))
    }

    func testTopLevelCapacitiesWinOverBatteryData() throws {
        var p = macOS27Props()
        p["DesignCapacity"] = 6000
        p["NominalChargeCapacity"] = 5400
        p["AppleRawMaxCapacity"] = 5300
        p["AppleRawCurrentCapacity"] = 3000
        let s = SmartBatteryReader.snapshot(from: p)
        XCTAssertEqual(try XCTUnwrap(s.health), 90, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(s.remainingWh), 3.0 * 11.4, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(s.fullWh), 5.4 * 11.4, accuracy: 0.001)
    }

    /// What a MacBook Pro M1 Pro (MacBookPro18,1) on macOS 27.0 published on
    /// battery. Without the remaining charge, the runtime was "--".
    func testRemainingChargeIsFoundUnderItsOtherName() throws {
        var p: [String: Any] = [
            "CurrentCapacity": 97, "MaxCapacity": 100, "ExternalConnected": false, "CycleCount": 587,
            "BatteryData": ["RemainingCapacity": 6806, "FullChargeCapacity": 7399,
                            "NominalChargeCapacity": 7643, "DesignCapacity": 8694],
        ]
        let s = SmartBatteryReader.snapshot(from: p, smc: SMCPower(adapter: 0, battery: -15.73))
        XCTAssertEqual(try XCTUnwrap(s.remainingWh), 6.806 * 11.4, accuracy: 0.001)
        XCTAssertEqual(RuntimeEstimate.format(RuntimeEstimate.seconds(remainingWh: s.remainingWh, load: s.systemLoad)),
                       "4h 55m")

        p["AppleRawCurrentCapacity"] = 6500
        XCTAssertEqual(try XCTUnwrap(SmartBatteryReader.snapshot(from: p).remainingWh), 6.5 * 11.4, accuracy: 0.001,
                       "the raw figure still comes first")
    }

    func testPercentIsClamped() {
        let s = SmartBatteryReader.snapshot(from: props(current: 120))
        XCTAssertEqual(s.percent, 100)
    }
}

/// The SMC path is what the app actually runs on: `AppleSmartBattery`
/// republishes only about once a minute, which is far too slow for a live
/// diagram, so the wattages come from sensors that update every second.
final class SMCSourceTests: XCTestCase {

    /// SMC figures must win over the stale IORegistry ones.
    func testSMCOverridesStaleRegistryValues() {
        let s = SmartBatteryReader.snapshot(
            from: props(telemetry: ["SystemPowerIn": 1516, "BatteryPower": 0, "SystemLoad": 1516]),
            smc: SMCPower(adapter: 38.47, battery: 0)
        )
        XCTAssertEqual(s.adapterPower, 38.47, accuracy: 0.001)
        XCTAssertEqual(s.systemLoad, 38.47, accuracy: 0.001)
    }

    /// The load is derived, never read as a third sensor, so the ribbons
    /// always add up to the node they feed.
    func testDerivedLoadAlwaysBalances() {
        for battery in [-25.0, -0.4, 0.0, 12.5, 40.0] {
            let s = SmartBatteryReader.snapshot(
                from: props(),
                smc: SMCPower(adapter: 60, battery: battery)
            )
            XCTAssertEqual(s.adapterPower - s.batteryPower, s.systemLoad, accuracy: 1e-9)
        }
    }

    /// Discharging on AC is the reference screenshot's state: the machine
    /// outruns the adapter and the pack covers the shortfall.
    func testDischargingOnACViaSMC() {
        let s = SmartBatteryReader.snapshot(
            from: props(),
            smc: SMCPower(adapter: 87.77, battery: -16.92)
        )
        XCTAssertEqual(s.systemLoad, 104.69, accuracy: 0.001)
        XCTAssertEqual(s.batteryOutput, 16.92, accuracy: 0.001)
    }

    /// Unplugged, the adapter node disappears and the pack carries the load,
    /// whatever the adapter sensor happens to be reporting.
    func testUnpluggedViaSMC() {
        let s = SmartBatteryReader.snapshot(
            from: props(external: false),
            smc: SMCPower(adapter: 3.0, battery: -14.32),
            source: PowerSourceState(percent: 63, externalConnected: false, isCharging: false, timeRemaining: 240)
        )
        XCTAssertEqual(s.adapterPower, 0)
        XCTAssertEqual(s.systemLoad, 14.32, accuracy: 0.001)
        XCTAssertEqual(s.percent, 63)
        XCTAssertEqual(s.timeRemaining, 240)
    }

    /// IOPowerSources reacts to a cable the moment it moves; the IORegistry
    /// copy can be a minute behind, so the fast source must win.
    func testPowerSourceStateOverridesRegistry() {
        let s = SmartBatteryReader.snapshot(
            from: props(external: true, charging: false, current: 100),
            source: PowerSourceState(percent: 41, externalConnected: false, isCharging: false, timeRemaining: nil)
        )
        XCTAssertFalse(s.externalConnected)
        XCTAssertEqual(s.percent, 41)
    }
}
