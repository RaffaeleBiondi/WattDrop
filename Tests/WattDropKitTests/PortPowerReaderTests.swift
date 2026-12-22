import XCTest
@testable import WattDropKit

private final class FakeSMC: SMCReading {
    var values: [String: Double] = [:]
    var raw: [String: [UInt8]] = [:]
    var answers = true
    private(set) var reads = 0

    func double(_ key: String) -> Double? { reads += 1; return answers ? values[key] : nil }
    func bytes(_ key: String) -> [UInt8]? { reads += 1; return answers ? raw[key] : nil }
    func has(_ key: String) -> Bool? { reads += 1; return answers ? values[key] != nil : nil }
    func resetCount() { reads = 0 }

    func set(_ n: Int, volts: Double, amps: Double, role: Double? = 1) {
        values["D\(n)JV"] = volts
        values["D\(n)JI"] = amps
        values["D\(n)PR"] = role
    }
}

private final class FakeRegistry: PortRegistry {
    var list: [PhysicalPort] = []
    var states: [String: PortState] = [:]
    var chargers: Set<String> = []
    var attached: [String: PortAttachments] = [:]
    private(set) var searches = 0, stateReads = 0, looks: [String] = []

    func ports() -> [PhysicalPort] { searches += 1; return list }
    func state(of port: String) -> PortState? { stateReads += 1; return states[port] }
    func bringsPowerIn(_ port: String) -> Bool { chargers.contains(port) }
    func attachments(of port: String) -> PortAttachments {
        looks.append(port)
        return attached[port] ?? PortAttachments()
    }
}

private func usb(_ name: String, vendor: Int = 1, deviceClass: Int = 0,
                 interfaces: [USBInterface] = []) -> PortAttachments {
    PortAttachments(usb: [USBDevice(
        id: 1, parent: nil, name: name, vendorName: nil, vendorID: vendor, productID: 1,
        deviceClass: deviceClass, interfaces: interfaces)])
}

private let c1 = "Port-USB-C@1", c2 = "Port-USB-C@2", c4 = "Port-USB-C@4"

final class PortPowerReaderTests: XCTestCase {
    private var smc: FakeSMC!
    private var registry: FakeRegistry!
    private var reader: PortPowerReader!

    /// A 14" MacBook Pro: three USB-C ports numbered 1, 2 and 4, and MagSafe.
    /// The SMC calls them D1 to D4. Identifiers are made up.
    override func setUp() {
        smc = FakeSMC()
        registry = FakeRegistry()
        for (n, id, label) in [(1, c1, "USB-C port 1"), (2, c2, "USB-C port 2"),
                               (3, c4, "USB-C port 4"), (4, "Port-MagSafe 3@1", "MagSafe 3 port")] {
            smc.set(n, volts: 0, amps: 0, role: 0)
            smc.raw["D\(n)UI"] = [0xAB, UInt8(n)] + [UInt8](repeating: 0x1F, count: 14)
            registry.list.append(PhysicalPort(
                id: id, label: label, uuid: "AB0\(n)1F1F-1F1F-1F1F-1F1F-1F1F1F1F1F1F"))
            registry.states[id] = PortState(connected: false, connections: 0)
        }
        reader = PortPowerReader(registry: registry)
    }

    private func read(at now: TimeInterval, onMains: Bool = true, battery: [String: Any] = [:]) -> [DevicePower] {
        reader.read(smc: smc, battery: battery, externalConnected: onMains, at: now)
    }

    /// Plugs in an iPhone drawing what was measured on a real one.
    private func plugPhone(channel: Int, port: String, connections: Int = 1) {
        smc.set(channel, volts: 5.2, amps: 2.25)
        registry.states[port] = PortState(connected: true, connections: connections, transports: ["CC", "USB2"])
        registry.attached[port] = usb("iPhone", vendor: 0x05AC)
    }

    func testADeviceIsMeasuredNamedAndPlaced() {
        plugPhone(channel: 1, port: c1)
        let out = read(at: 0)
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].id, c1)
        XCTAssertEqual(out[0].name, "iPhone")
        XCTAssertEqual(out[0].kind, .phone)
        XCTAssertEqual(out[0].port, "USB-C port 1")
        XCTAssertEqual(out[0].watts, 11.7, accuracy: 1e-9)
        XCTAssertEqual(out[0].source, .live)
    }

    /// The SMC's third channel is the port marked 4.
    func testTheChannelNumberIsNotThePortNumber() {
        plugPhone(channel: 3, port: c4)
        XCTAssertEqual(read(at: 0).map(\.port), ["USB-C port 4"])
    }

    func testDevicesComeInPortOrder() {
        // Shuffle which channel serves which port.
        (registry.list[0].uuid, registry.list[2].uuid) = (registry.list[2].uuid, registry.list[0].uuid)
        plugPhone(channel: 1, port: c4)
        plugPhone(channel: 3, port: c1)
        XCTAssertEqual(read(at: 0).map(\.id), [c1, c4])
    }

    /// Without a match the wattage is still real, but a port number would be a
    /// guess.
    func testAChannelWithoutAPortIsStillMeasured() {
        smc.raw = [:]
        smc.set(2, volts: 5, amps: 1)
        let out = read(at: 0)
        XCTAssertEqual(out.map(\.port), ["USB-C port"])
        XCTAssertEqual(out.map(\.name), ["USB-C device"])
        XCTAssertEqual(out.map(\.watts), [5])
    }

    // MARK: cost

    func testDiscoveryHappensOnce() {
        for second in 0..<5 { _ = read(at: TimeInterval(second)) }
        XCTAssertEqual(registry.searches, 1)
    }

    func testAnEmptyPortCostsOneSensorAndNothingElse() {
        _ = read(at: 0)
        smc.resetCount()
        _ = read(at: 1)
        XCTAssertEqual(smc.reads, 3, "three USB-C ports; MagSafe feeds nothing")
        XCTAssertEqual(registry.stateReads, 0)
        XCTAssertEqual(registry.looks, [])
    }

    /// Looking a device up is the expensive part.
    func testAKnownDeviceIsLookedUpOnce() {
        plugPhone(channel: 1, port: c1)
        for second in 0..<60 { _ = read(at: TimeInterval(second)) }
        XCTAssertEqual(registry.looks, [c1])
    }

    func testASilentDeviceIsGivenUpOnUntilSomethingChanges() {
        plugPhone(channel: 1, port: c1)
        registry.attached = [:]
        for second in 0..<60 { XCTAssertEqual(read(at: TimeInterval(second)).map(\.name), ["USB-C device"]) }
        XCTAssertEqual(registry.looks.count, 5)

        // A phone lets USB through only once it is unlocked.
        registry.attached[c1] = usb("iPhone", vendor: 0x05AC)
        registry.states[c1]?.transports.append("USB3")
        XCTAssertEqual(read(at: 60).map(\.name), ["iPhone"])
        XCTAssertEqual(registry.looks.count, 6)
    }

    /// With the panel closed the next reading is 15 s away.
    func testALateEnumerationIsCaughtAtASlowCadence() {
        plugPhone(channel: 1, port: c1)
        registry.attached = [:]
        XCTAssertEqual(read(at: 0).map(\.name), ["USB-C device"])
        registry.attached[c1] = usb("iPhone", vendor: 0x05AC)
        XCTAssertEqual(read(at: 15).map(\.name), ["iPhone"])
    }

    // MARK: data lines closed

    private let applePartner = PowerPartner(vendorID: 0x05AC, productID: 0x7509)

    /// Captured from an iPhone macOS had not been told to allow.
    func testABlockedDeviceShowsItsMaker() {
        plugPhone(channel: 1, port: c1)
        registry.attached[c1] = PortAttachments(partner: applePartner, isBlocked: true)
        let out = read(at: 0)
        XCTAssertEqual(out.map(\.name), ["Apple device"])
        XCTAssertEqual(out.map(\.isBlocked), [true])
    }

    func testAllowingItBringsTheRealNameAndIsRemembered() {
        plugPhone(channel: 1, port: c1)
        registry.attached[c1] = PortAttachments(partner: applePartner, isBlocked: true)
        for second in 0..<30 { _ = read(at: TimeInterval(second)) }

        registry.attached[c1] = usb("iPhone", vendor: 0x05AC)
        registry.attached[c1]?.partner = applePartner
        registry.states[c1]?.transports.append("USB3")
        XCTAssertEqual(read(at: 30).map(\.name), ["iPhone"])
        XCTAssertEqual(read(at: 30).map(\.isBlocked), [false])

        // The next connection is blocked again, and known all the same.
        registry.states[c1]?.connections = 2
        registry.attached[c1] = PortAttachments(partner: applePartner, isBlocked: true)
        let next = read(at: 40)
        XCTAssertEqual(next.map(\.name), ["iPhone"])
        XCTAssertEqual(next.map(\.kind), [.phone])
        XCTAssertEqual(next.map(\.isBlocked), [true])
    }

    func testANameOutlastsTheDataLinesClosing() {
        plugPhone(channel: 1, port: c1)
        registry.attached[c1] = usb("Portable SSD")
        XCTAssertEqual(read(at: 0).map(\.name), ["Portable SSD"])
        registry.states[c1]?.transports = ["CC"]
        registry.attached[c1] = PortAttachments(
            partner: PowerPartner(vendorID: 0x0781, productID: 5), isBlocked: true)
        let out = read(at: 5)
        XCTAssertEqual(out.map(\.name), ["Portable SSD"])
        XCTAssertEqual(out.map(\.isBlocked), [false])
    }

    func testAMacWithNoneOfThisCostsNothing() {
        smc.values = [:]
        registry.list = []
        XCTAssertEqual(read(at: 0), [])
        smc.resetCount()
        for second in 1..<10 { XCTAssertEqual(read(at: TimeInterval(second)), []) }
        XCTAssertEqual(smc.reads, 0)
        XCTAssertEqual(registry.searches, 1)
    }

    // MARK: changes

    /// One device out and another in between two slow readings: the draw never
    /// stopped, but the name must not carry over.
    func testASwapIsNoticed() {
        plugPhone(channel: 1, port: c1)
        _ = read(at: 0)
        registry.states[c1]?.connections = 2
        registry.attached = [:]
        XCTAssertEqual(read(at: 15).map(\.name), ["USB-C device"])
        registry.attached[c1] = usb("Portable SSD")
        XCTAssertEqual(read(at: 30).map(\.name), ["Portable SSD"])
    }

    func testUnpluggingShowsAtOnce() {
        plugPhone(channel: 1, port: c1)
        _ = read(at: 0)
        registry.states[c1]?.connected = false
        XCTAssertEqual(read(at: 0.5), [])
    }

    func testAnIdleDeviceLingersWithItsNameAndItsTrueDraw() {
        plugPhone(channel: 1, port: c1)
        _ = read(at: 0)
        smc.set(1, volts: 5.2, amps: 0)
        let idle = read(at: 1)
        XCTAssertEqual(idle.map(\.name), ["iPhone"])
        XCTAssertEqual(idle.map(\.watts), [0])
        XCTAssertEqual(read(at: 6), [])
    }

    /// One dropped sample must not dent the figure.
    func testAFailedReadingKeepsTheLastOne() {
        plugPhone(channel: 1, port: c1)
        _ = read(at: 0)
        smc.answers = false
        XCTAssertEqual(read(at: 1).first?.watts ?? 0, 11.7, accuracy: 1e-9)
    }

    func testImplausibleReadingsAreNotShown() {
        for (volts, amps) in [(20.0, 8.0), (.nan, 1), (5, .infinity), (5, -2)] {
            smc.set(1, volts: volts, amps: amps)
            registry.states[c1] = PortState()
            XCTAssertEqual(read(at: 0), [], "\(volts) V, \(amps) A")
        }
    }

    // MARK: power coming in

    /// A charger on a USB-C port is the Mac's supply, not something it feeds.
    func testAChargerIsNotADevice() {
        smc.set(1, volts: 20, amps: 3, role: 1)
        registry.states[c1] = PortState(connected: true, connections: 1)
        registry.chargers = [c1]
        for second in 0..<30 { XCTAssertEqual(read(at: TimeInterval(second)), []) }
        XCTAssertEqual(registry.looks.count, 5, "an excluded port must not be looked up for ever")
    }

    func testASinkingPortIsNotADeviceOnMains() {
        plugPhone(channel: 1, port: c1)
        smc.values["D1PR"] = 0
        XCTAssertEqual(read(at: 0, onMains: true), [])
        XCTAssertEqual(read(at: 1, onMains: false).map(\.name), ["iPhone"], "nothing comes in on battery")
    }

    // MARK: registry fallback

    /// Captured with an iPhone on USB-C port 1.
    private let powerOut: [String: Any] = ["PowerOutDetails": [[
        "PortIndex": 1, "Watts": 9348, "FilteredPower": 8991, "Current": 1796, "AdapterVoltage": 5203,
        "PDPowermW": 15000, "ConfiguredVoltage": 5000, "ConfiguredCurrent": 3000,
    ] as [String: Any]]]

    func testWithoutSensorsTheRegistryFigureStandsIn() {
        plugPhone(channel: 1, port: c1)
        smc.values = [:]
        let out = read(at: 0, battery: powerOut)
        XCTAssertEqual(out.map(\.watts), [9.348])
        XCTAssertEqual(out.map(\.source), [.registry])
        XCTAssertEqual(out.map(\.name), ["iPhone"])
        XCTAssertEqual(out.map(\.port), ["USB-C port 1"])
    }

    func testTheRegistryIsNotUsedBesideTheSensors() {
        XCTAssertEqual(read(at: 0, battery: powerOut), [])
    }

    /// An SMC that did not answer has not said that it lacks the sensors.
    func testAFailedDiscoveryIsTriedAgain() {
        plugPhone(channel: 1, port: c1)
        smc.answers = false
        XCTAssertEqual(read(at: 0, battery: powerOut), [])
        smc.answers = true
        XCTAssertEqual(read(at: 1, battery: powerOut).map(\.source), [.live])
    }

    func testResetDiscoversAgain() {
        plugPhone(channel: 1, port: c1)
        _ = read(at: 0)
        reader.reset()
        XCTAssertEqual(read(at: 1).map(\.name), ["iPhone"])
        XCTAssertEqual(registry.searches, 2)
        XCTAssertEqual(registry.looks.count, 2)
    }
}
