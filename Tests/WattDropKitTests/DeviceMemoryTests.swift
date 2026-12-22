import XCTest
@testable import WattDropKit

final class DeviceMemoryTests: XCTestCase {
    private let partner = PowerPartner(vendorID: 0x05AC, productID: 0x7509)
    private let phone = DeviceIdentity(name: "iPhone", kind: .phone)

    func testRemembersAcrossLaunches() throws {
        let suite = "WattDropTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        DeviceMemory(defaults: defaults).learn(phone, for: partner)
        XCTAssertEqual(DeviceMemory(defaults: defaults).identity(of: partner), phone)
    }

    /// If phones and tablets turn out to share a number, neither name is right.
    func testANumberUsedByTwoThingsSaysNothing() {
        let memory = DeviceMemory()
        memory.learn(phone, for: partner)
        memory.learn(DeviceIdentity(name: "iPad", kind: .tablet), for: partner)
        XCTAssertNil(memory.identity(of: partner))
        memory.learn(phone, for: partner)
        XCTAssertNil(memory.identity(of: partner), "still ambiguous")
        XCTAssertEqual(DeviceIdentifier.provisional(partner, memory: memory)?.name, "Apple device")
    }

    func testDoesNotLearnWhatWouldNotHold() {
        let memory = DeviceMemory()
        let unnumbered = PowerPartner(vendorID: 0x0781, productID: 0)
        memory.learn(DeviceIdentity(name: "Drive", kind: .storage), for: unnumbered)
        XCTAssertNil(memory.identity(of: unnumbered))
        memory.learn(DeviceIdentity(name: "Dock", kind: .hub), for: partner)
        memory.learn(.unknown, for: partner)
        memory.learn(DeviceIdentity(name: "iPhone", kind: .phone, isProvisional: true), for: partner)
        XCTAssertNil(memory.identity(of: partner))
    }

    func testMakersAndHubs() {
        func name(_ vendor: Int, hub: Bool = false) -> String? {
            DeviceIdentifier.provisional(
                PowerPartner(vendorID: vendor, productID: 1, isHub: hub), memory: DeviceMemory())?.name
        }
        XCTAssertEqual(name(0x0781), "SanDisk device")
        XCTAssertEqual(name(0x413C, hub: true), "Dell hub")
        XCTAssertEqual(name(0xFFFF, hub: true), "USB-C hub")
        XCTAssertNil(name(0xFFFF))
    }
}
