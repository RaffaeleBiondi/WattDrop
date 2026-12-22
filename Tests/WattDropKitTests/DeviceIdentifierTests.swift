import XCTest
@testable import WattDropKit

private func usb(
    _ name: String?, id: UInt64 = 1, parent: UInt64? = nil, vendor: Int = 0x1234, product: Int = 1,
    maker: String? = nil, deviceClass: Int = 0, interfaces: [USBInterface] = []
) -> USBDevice {
    USBDevice(id: id, parent: parent, name: name, vendorName: maker, vendorID: vendor,
              productID: product, deviceClass: deviceClass, interfaces: interfaces)
}

private let massStorage = USBInterface(class: 8, subclass: 6, protocol: 80)
private let bootKeyboard = USBInterface(class: 3, subclass: 1, protocol: 1)
private let bootMouse = USBInterface(class: 3, subclass: 1, protocol: 2)

final class DeviceIdentifierTests: XCTestCase {

    private func identify(_ devices: USBDevice..., displays: [String?] = []) -> DeviceIdentity? {
        DeviceIdentifier.identify(PortAttachments(usb: devices, displays: displays))
    }

    /// Captured from an iPhone on USB-C port 1.
    func testAPhone() {
        let phone = usb("iPhone", vendor: 1452, product: 4776, maker: "Apple Inc.", interfaces: [
            USBInterface(class: 6, subclass: 1, protocol: 1),
            USBInterface(class: 255, subclass: 254, protocol: 2),
            USBInterface(class: 2, subclass: 13, protocol: 0),
            USBInterface(class: 10, subclass: 0, protocol: 1),
        ])
        XCTAssertEqual(identify(phone), DeviceIdentity(name: "iPhone", kind: .phone))
    }

    func testAppleAccessoriesByName() {
        for (name, kind) in [
            ("iPad", DeviceKind.tablet), ("AirPods Pro", .earbuds), ("AirPods Max", .headphones),
            ("Apple Watch Magnetic Charging Cable", .watch), ("Beats Studio Pro", .headphones),
            ("Magic Keyboard with Touch ID", .keyboard), ("Magic Trackpad", .mouse),
        ] {
            XCTAssertEqual(identify(usb(name, vendor: 0x05AC))?.kind, kind, name)
        }
    }

    /// The product number settles it when the name has not been read yet.
    func testAppleProductNumbersStandInForAMissingName() {
        XCTAssertEqual(identify(usb(nil, vendor: 0x05AC, product: 0x12A8)),
                       DeviceIdentity(name: "iPhone", kind: .phone))
        XCTAssertEqual(identify(usb(nil, vendor: 0x05AC, product: 0x12AB)),
                       DeviceIdentity(name: "iPad", kind: .tablet))
    }

    /// Plenty of things are made *for* a phone without being one.
    func testOnlyAppleMakesAnIPhone() {
        XCTAssertEqual(identify(usb("Backup Drive for iPhone", interfaces: [massStorage])),
                       DeviceIdentity(name: "Backup Drive for iPhone", kind: .storage))
    }

    func testStorageByInterface() {
        XCTAssertEqual(identify(usb("Portable SSD T7", vendor: 0x04E8, interfaces: [massStorage])),
                       DeviceIdentity(name: "Portable SSD T7", kind: .storage))
    }

    /// A receiver or a gaming mouse offers both; the first one is what it is.
    func testKeyboardAndMouseByTheirFirstInterface() {
        XCTAssertEqual(identify(usb("K2", interfaces: [bootKeyboard, bootMouse]))?.kind, .keyboard)
        XCTAssertEqual(identify(usb("MX", interfaces: [bootMouse, bootKeyboard]))?.kind, .mouse)
        XCTAssertEqual(identify(usb("Gaming Mouse", interfaces: [bootKeyboard, bootMouse]))?.kind, .mouse)
    }

    func testAnUnknownDeviceKeepsItsOwnName() {
        XCTAssertEqual(identify(usb("CP2102 UART Bridge", deviceClass: 0)),
                       DeviceIdentity(name: "CP2102 UART Bridge", kind: .other))
    }

    /// Real descriptors come padded with spaces and the odd terminator.
    func testNamesAreTrimmed() {
        XCTAssertEqual(identify(usb("  Flash Drive \u{0}\n", interfaces: [massStorage]))?.name, "Flash Drive")
        XCTAssertEqual(identify(usb("   ", maker: " Kingston "))?.name, "Kingston")
        XCTAssertEqual(identify(usb(nil))?.name, "USB device")
    }

    func testNothingAttachedIsNoIdentity() {
        XCTAssertNil(identify())
    }

    // MARK: hubs

    /// A USB 3 hub enumerates twice, once per speed, and what is plugged into
    /// it hangs from whichever half it uses.
    func testAHubListsWhatIsBehindIt() {
        let identity = identify(
            usb("USB2.1 Hub", id: 1, deviceClass: 9),
            usb("USB3.1 Hub", id: 2, deviceClass: 9),
            usb("USB2.1 Hub", id: 3, parent: 1, deviceClass: 9),
            usb("Keyboard ", id: 4, parent: 3, interfaces: [bootKeyboard]),
            usb("Portable SSD", id: 5, parent: 2, interfaces: [massStorage])
        )
        XCTAssertEqual(identity, DeviceIdentity(
            name: "USB-C hub", kind: .hub, children: ["Keyboard", "Portable SSD"]))
    }

    func testAHubWithANameOfItsOwnKeepsIt() {
        XCTAssertEqual(
            identify(usb("USB3.1 Hub", id: 1, deviceClass: 9),
                     usb("CalDigit Element Hub", id: 2, deviceClass: 9)),
            DeviceIdentity(name: "CalDigit Element Hub", kind: .hub))
    }

    // MARK: displays

    func testADisplayTakesItsNameFromTheLink() {
        XCTAssertEqual(identify(displays: ["MB16AC "]), DeviceIdentity(name: "MB16AC", kind: .display))
        XCTAssertEqual(identify(displays: [nil]), DeviceIdentity(name: "Display", kind: .display))
    }

    /// Two screens on one link: neither name is the name of the port's draw.
    func testSeveralDisplaysHaveNoSingleName() {
        XCTAssertEqual(identify(displays: ["A", "B"]), DeviceIdentity(name: "Display", kind: .display))
    }

    /// A portable monitor's touch panel is a USB device of its own.
    func testATouchScreenIsADisplay() {
        XCTAssertEqual(identify(usb("Touch Controller", interfaces: [bootMouse]), displays: ["MB16AMT"]),
                       DeviceIdentity(name: "MB16AMT", kind: .display))
    }

    /// Behind a hub the screen has its own mains lead, and the hub is what the
    /// port is feeding.
    func testAScreenBehindAHubIsOneOfItsChildren() {
        XCTAssertEqual(
            identify(usb("USB2.1 Hub", id: 1, deviceClass: 9),
                     usb("Mouse", id: 2, parent: 1, interfaces: [bootMouse]), displays: ["DELL U2520D"]),
            DeviceIdentity(name: "USB-C hub", kind: .hub, children: ["Mouse", "DELL U2520D"]))
    }

    // MARK: whether to look again

    func testOnlyAConclusiveAnswerEndsTheSearch() {
        XCTAssertTrue(DeviceIdentity(name: "iPhone", kind: .phone).isConclusive)
        XCTAssertFalse(DeviceIdentity(name: "USB-C hub", kind: .hub).isConclusive, "children follow")
        XCTAssertFalse(DeviceIdentity(name: "Thing", kind: .other).isConclusive, "interfaces follow")
        XCTAssertFalse(DeviceIdentity(name: "Display", kind: .display).isConclusive, "its name follows")
    }
}
