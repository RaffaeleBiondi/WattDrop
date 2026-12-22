import Foundation

/// One interface of a USB device, by its standard class codes.
struct USBInterface: Equatable {
    var `class`: Int
    var subclass: Int
    var `protocol`: Int
}

/// What the registry says about one USB device. Serial numbers are left where
/// they are: nothing here needs them.
struct USBDevice: Equatable {
    /// Registry entry, valid within one look.
    var id: UInt64
    /// The hub it hangs from, or nil when it sits on the port itself.
    var parent: UInt64?
    var name: String?
    var vendorName: String?
    var vendorID: Int
    var productID: Int
    var deviceClass: Int
    /// In the order the device lists them.
    var interfaces: [USBInterface]
}

/// What the far end says about itself while negotiating power. It gets through
/// even while macOS keeps the data lines closed, but it is only a pair of
/// numbers: there is no name in it.
struct PowerPartner: Hashable {
    var vendorID: Int
    var productID: Int
    var isHub = false
}

/// Everything found on one physical port.
struct PortAttachments: Equatable {
    var partner: PowerPartner?
    /// macOS is holding the data lines closed until the accessory is allowed.
    var isBlocked = false
    var usb: [USBDevice] = []
    /// One entry per screen the port's own DisplayPort link carries, with the
    /// name it gives, if it gives one.
    var displays: [String?] = []
}

/// What to call the thing on a port.
struct DeviceIdentity: Equatable {
    var name: String
    var kind: DeviceKind
    /// What is plugged into a hub.
    var children: [String] = []

    /// Nothing better than a maker or a remembered name, so keep looking.
    var isProvisional = false

    /// Until something has said more about itself.
    static let unknown = DeviceIdentity(name: "USB-C device", kind: .other)
    fileprivate static let genericDisplay = "Display"

    /// False while a further look could still improve the answer: a hub
    /// enumerates before its children, a device before its interfaces, and a
    /// screen can light up before its name has been read.
    var isConclusive: Bool {
        guard !isProvisional else { return false }
        switch kind {
        case .hub, .other: return false
        case .display: return name != Self.genericDisplay
        default: return true
        }
    }
}

/// Turns registry facts into a name and a kind. Pure, so every rule can be
/// tested against descriptors captured from real devices.
enum DeviceIdentifier {
    private enum USBClass {
        static let hid = 3, massStorage = 8, hub = 9
    }
    private static let apple = 0x05AC

    /// Nil when nothing on the port has identified itself.
    static func identify(_ found: PortAttachments) -> DeviceIdentity? {
        let hubs = found.usb.filter { $0.deviceClass == USBClass.hub }
        let others = found.usb.filter { $0.deviceClass != USBClass.hub }
        let screens = found.displays.map { clean($0) ?? DeviceIdentity.genericDisplay }

        // A hub or dock comes before a screen: a screen behind one has its own
        // mains lead, so the hub is what the port is feeding.
        if hubs.contains(where: { $0.parent == nil }) {
            let children = others.map { classify($0).name } + screens
            return DeviceIdentity(name: hubName(hubs), kind: .hub, children: children)
        }
        if !screens.isEmpty {
            // Two screens on one link leave no one name for the port.
            return DeviceIdentity(
                name: screens.count == 1 ? screens[0] : DeviceIdentity.genericDisplay, kind: .display)
        }
        return (others.first { $0.parent == nil } ?? others.first).map(classify)
    }

    /// The best that can be said from the power negotiation alone.
    static func provisional(_ partner: PowerPartner, memory: DeviceMemory) -> DeviceIdentity? {
        if var known = memory.identity(of: partner) {
            known.isProvisional = true
            return known
        }
        let maker = makers[partner.vendorID]
        if partner.isHub {
            return DeviceIdentity(
                name: maker.map { "\($0) hub" } ?? "USB-C hub", kind: .hub, isProvisional: true)
        }
        return maker.map { DeviceIdentity(name: "\($0) device", kind: .other, isProvisional: true) }
    }

    /// Brands, by the number the USB-IF gave them. Chip makers are left out:
    /// theirs is the name of a part, not of the thing on the desk.
    private static let makers = [
        0x03F0: "HP", 0x043E: "LG", 0x045E: "Microsoft", 0x046D: "Logitech", 0x04E8: "Samsung",
        0x050D: "Belkin", 0x054C: "Sony", 0x057E: "Nintendo", 0x059F: "LaCie", 0x05A7: "Bose",
        0x05AC: "Apple", 0x0634: "Micron", 0x0781: "SanDisk", 0x0951: "Kingston", 0x0B05: "ASUS",
        0x0BC2: "Seagate", 0x1058: "Western Digital", 0x12D1: "Huawei", 0x17EF: "Lenovo",
        0x18D1: "Google", 0x2717: "Xiaomi", 0x413C: "Dell",
    ]

    private static func classify(_ device: USBDevice) -> DeviceIdentity {
        let kind = kind(of: device)
        let fallback: String
        switch kind {
        case .phone: fallback = "iPhone"
        case .tablet: fallback = "iPad"
        default: fallback = clean(device.vendorName) ?? "USB device"
        }
        return DeviceIdentity(name: clean(device.name) ?? fallback, kind: kind)
    }

    private static func kind(of device: USBDevice) -> DeviceKind {
        let name = device.name?.lowercased() ?? ""

        // Only Apple's own: a drive sold "for iPhone" is not one.
        if device.vendorID == apple {
            if name.contains("iphone") { return .phone }
            if name.contains("ipad") { return .tablet }
            if name.contains("airpods max") { return .headphones }
            if name.contains("airpods") { return .earbuds }
            if name.contains("watch") { return .watch }
            if name.isEmpty {
                if device.productID == 0x12A8 { return .phone }
                if device.productID == 0x12AB { return .tablet }
            }
        }
        if device.deviceClass == USBClass.massStorage
            || device.interfaces.contains(where: { $0.class == USBClass.massStorage }) { return .storage }

        if name.contains("buds") { return .earbuds }
        if ["beats", "headphone", "headset"].contains(where: name.contains) { return .headphones }
        // The name goes before the interfaces: a gaming mouse also declares a
        // keyboard for its extra buttons, and may well list it first.
        if name.contains("keyboard") { return .keyboard }
        if name.contains("mouse") || name.contains("trackpad") { return .mouse }
        for interface in device.interfaces where interface.class == USBClass.hid && interface.subclass == 1 {
            if interface.protocol == 1 { return .keyboard }
            if interface.protocol == 2 { return .mouse }
        }
        return .other
    }

    /// Most hubs carry only the chip maker's "USB3.1 Hub", often a different
    /// one per speed, which says less than the plain words do.
    private static func hubName(_ hubs: [USBDevice]) -> String {
        // The outermost hub is the box on the desk; inner ones are its chips.
        let names = (hubs.filter { $0.parent == nil } + hubs.filter { $0.parent != nil })
            .compactMap { clean($0.name) }
        return names.first { $0.wholeMatch(of: #/(?i)(generic\s+)?(usb\s?[\d.]*(\s?-?c)?\s*)?hub/#) == nil }
            ?? "USB-C hub"
    }

    /// Descriptors arrive padded with spaces and stray terminators.
    private static func clean(_ name: String?) -> String? {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}
