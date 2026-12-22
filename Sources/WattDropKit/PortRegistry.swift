import Foundation
import IOKit

/// A connector on the outside of the Mac.
struct PhysicalPort: Equatable {
    /// The registry's name for it, e.g. "Port-USB-C@1".
    var id: String
    /// For people, e.g. "USB-C port 1".
    var label: String
    /// Identifies the port's controller. The SMC knows ports by this and by a
    /// number of its own that is not the port number.
    var uuid: String?
}

/// The few port properties that move when something is plugged in, cheap enough
/// to read along with the sensors.
struct PortState: Equatable {
    var connected = true
    /// Goes up with every connection, which gives away a swap that happened
    /// between two readings.
    var connections: Int?
    /// "USB2", "DisplayPort" and so on. A locked phone adds its own only once
    /// somebody has unlocked it, long after the power started.
    var transports: [String] = []
}

/// What the port reader asks of the IORegistry, so it can be tested without one.
protocol PortRegistry: AnyObject {
    /// Every power-capable port, USB-C by number and then MagSafe.
    func ports() -> [PhysicalPort]
    /// Nil when the port has no such properties.
    func state(of port: String) -> PortState?
    /// Whether a charger is negotiated on the port.
    func bringsPowerIn(_ port: String) -> Bool
    /// What is plugged in. Walks the USB tree, so not for every reading.
    func attachments(of port: String) -> PortAttachments
}

/// The real registry. Reads properties and nothing else.
final class IOKitPortRegistry: PortRegistry {
    /// Kept open so that a port's state costs a property read, not a search.
    private var entries: [String: io_registry_entry_t] = [:]

    deinit { release() }

    private func release() {
        for entry in entries.values { IOObjectRelease(entry) }
        entries.removeAll()
    }

    func ports() -> [PhysicalPort] {
        release()
        var found: [(port: PhysicalPort, isUSB: Bool, number: Int)] = []
        // The superclass: the concrete one differs between chip generations.
        for entry in Self.services(matching: "IOPort") {
            guard let id = Self.name(of: entry),
                  let type = Self.property("PortTypeDescription", of: entry) as? String,
                  // SD and HDMI are ports too, but not ones that power anything
                  // the SMC measures.
                  type.hasPrefix("USB-C") || type.hasPrefix("MagSafe"),
                  entries[id] == nil
            else { IOObjectRelease(entry); continue }
            entries[id] = entry

            let isUSB = type.hasPrefix("USB-C")
            let number = Self.property("PortNumber", of: entry) as? Int ?? 0
            var uuid: String?
            if let parent = Self.parent(of: entry) {
                uuid = Self.property("UUID", of: parent) as? String
                IOObjectRelease(parent)
            }
            let label = isUSB && number > 0 ? "\(type) port \(number)" : "\(type) port"
            found.append((PhysicalPort(id: id, label: label, uuid: uuid), isUSB, number))
        }
        return found
            .sorted { ($0.isUSB ? 0 : 1, $0.number) < ($1.isUSB ? 0 : 1, $1.number) }
            .map(\.port)
    }

    func state(of port: String) -> PortState? {
        guard let entry = entries[port],
              let connected = Self.property("ConnectionActive", of: entry) as? Bool
        else { return nil }
        return PortState(
            connected: connected,
            connections: Self.property("ConnectionCount", of: entry) as? Int,
            transports: Self.property("TransportsActive", of: entry) as? [String] ?? [])
    }

    func bringsPowerIn(_ port: String) -> Bool {
        guard let entry = entries[port] else { return false }
        var found = false
        Self.forEachDescendant(of: entry) { child in
            // Published under the port for as long as a charger is on it.
            if IOObjectConformsTo(child, "IOPortFeaturePowerSource") != 0 { found = true }
        }
        return found
    }

    func attachments(of port: String) -> PortAttachments {
        var out = PortAttachments()
        if let entry = entries[port] {
            Self.forEachDescendant(of: entry) { child in
                if out.partner == nil { out.partner = Self.partner(child) }
                if Self.property("AuthorizationStatusDescription", of: child) as? String == "Unauthorized" {
                    out.isBlocked = true
                }
                guard IOObjectConformsTo(child, "IOPortTransportStateDisplayPort") != 0,
                      Self.property("Active", of: child) as? Bool == true else { return }
                let details = Self.property("Metadata", of: child) as? [String: Any]
                out.displays.append(
                    Self.property("ProductName", of: child) as? String
                        ?? details?["ProductName"] as? String)
            }
        }
        for device in Self.services(matching: "IOUSBHostDevice") {
            defer { IOObjectRelease(device) }
            let (path, hub) = Self.whereabouts(of: device)
            // A registry path ending in the name of the physical port.
            guard let path, path.split(separator: "/").last.map(String.init) == port else { continue }
            out.usb.append(USBDevice(
                id: Self.id(of: device), parent: hub,
                name: Self.property("USB Product Name", of: device) as? String,
                vendorName: Self.property("USB Vendor Name", of: device) as? String,
                vendorID: Self.property("idVendor", of: device) as? Int ?? 0,
                productID: Self.property("idProduct", of: device) as? Int ?? 0,
                deviceClass: Self.property("bDeviceClass", of: device) as? Int ?? 0,
                interfaces: Self.interfaces(of: device)))
        }
        return out
    }

    // MARK: - plumbing

    /// The device's end of the power negotiation. The cable can answer too, as
    /// SOP' and SOP'', and is not what is asked about.
    private static func partner(_ entry: io_registry_entry_t) -> PowerPartner? {
        guard property("ComponentName", of: entry) as? String == "SOP",
              let details = property("Metadata", of: entry) as? [String: Any],
              let vendor = details["Vendor ID"] as? Int, vendor != 0 else { return nil }
        // Bits 27 to 29 of the first word are the product type; 1 is a hub. The
        // word is stored lowest byte first.
        let header = (details["VDOs"] as? [Data])?.first
        let type = header.flatMap { $0.count == 4 ? Int($0[$0.startIndex + 3]) >> 3 & 7 : nil }
        return PowerPartner(
            vendorID: vendor, productID: details["Product ID"] as? Int ?? 0, isHub: type == 1)
    }

    /// Climbs from a USB device to the controller port it hangs from, noting
    /// the first hub on the way.
    private static func whereabouts(of device: io_registry_entry_t) -> (port: String?, hub: UInt64?) {
        var hub: UInt64?
        var current = device
        IOObjectRetain(current)
        while let up = parent(of: current) {
            IOObjectRelease(current)
            current = up
            if let port = property("UsbIOPort", of: up) as? String {
                IOObjectRelease(up)
                return (port, hub)
            }
            if hub == nil, IOObjectConformsTo(up, "IOUSBHostDevice") != 0 { hub = id(of: up) }
        }
        IOObjectRelease(current)
        return (nil, hub)
    }

    private static func interfaces(of device: io_registry_entry_t) -> [USBInterface] {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &iterator) == KERN_SUCCESS
        else { return [] }
        var found: [(number: Int, interface: USBInterface)] = []
        drain(iterator) { child in
            defer { IOObjectRelease(child) }
            guard IOObjectConformsTo(child, "IOUSBHostInterface") != 0 else { return }
            func code(_ key: String) -> Int { property(key, of: child) as? Int ?? 0 }
            found.append((code("bInterfaceNumber"), USBInterface(
                class: code("bInterfaceClass"), subclass: code("bInterfaceSubClass"),
                protocol: code("bInterfaceProtocol"))))
        }
        return found.sorted { $0.number < $1.number }.map(\.interface)
    }

    /// The caller releases what it is given.
    private static func services(matching name: String) -> [io_registry_entry_t] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &iterator)
                == KERN_SUCCESS else { return [] }
        var out: [io_registry_entry_t] = []
        drain(iterator) { out.append($0) }
        return out
    }

    private static func forEachDescendant(
        of entry: io_registry_entry_t, _ body: (io_registry_entry_t) -> Void
    ) {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(
            entry, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS
        else { return }
        drain(iterator) { child in
            body(child)
            IOObjectRelease(child)
        }
    }

    private static func drain(_ iterator: io_iterator_t, _ body: (io_registry_entry_t) -> Void) {
        while case let entry = IOIteratorNext(iterator), entry != IO_OBJECT_NULL { body(entry) }
        IOObjectRelease(iterator)
    }

    private static func property(_ key: String, of entry: io_registry_entry_t) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
    }

    private static func parent(of entry: io_registry_entry_t) -> io_registry_entry_t? {
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS
        else { return nil }
        return parent
    }

    private static func id(of entry: io_registry_entry_t) -> UInt64 {
        var id: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(entry, &id)
        return id
    }

    /// Name and location as they appear in a registry path: "Port-USB-C@1".
    private static func name(of entry: io_registry_entry_t) -> String? {
        var name = [CChar](repeating: 0, count: MemoryLayout<io_name_t>.size)
        var location = name
        guard IORegistryEntryGetNameInPlane(entry, kIOServicePlane, &name) == KERN_SUCCESS else { return nil }
        guard IORegistryEntryGetLocationInPlane(entry, kIOServicePlane, &location) == KERN_SUCCESS
        else { return String(cString: name) }
        return "\(String(cString: name))@\(String(cString: location))"
    }
}
