import Foundation

/// What a connected accessory is, as far as the system lets on. Drives the
/// icon and nothing else.
public enum DeviceKind: String, Sendable, Equatable, CaseIterable, Codable {
    case phone, tablet, earbuds, headphones, storage, display, hub, keyboard, mouse, watch, other
}

/// Power leaving the Mac through one physical port.
///
/// The hardware measures the port, not what is behind it: a hub with three
/// things plugged in is one reading and so one entry.
public struct DevicePower: Equatable, Sendable, Identifiable {
    /// Where the wattage came from. Both cases are measurements. Negotiated
    /// limits are never carried as watts, because they are not consumption.
    public enum Source: Equatable, Sendable {
        /// Port voltage times port current, about once a second.
        case live
        /// The registry's own reading, which can be a minute old.
        case registry
    }

    /// Stable for as long as the port exists, e.g. "Port-USB-C@1".
    public let id: String
    public var name: String
    public var kind: DeviceKind
    /// Port label for people, e.g. "USB-C port 1".
    public var port: String
    /// Watts out of the Mac and into the device; never negative.
    public var watts: Double
    public var source: Source
    /// What is behind a hub, for the tooltip. Empty for a single device.
    public var children: [String]
    /// macOS is keeping its data lines closed, so the name is a best guess.
    public var isBlocked: Bool

    public init(
        id: String, name: String, kind: DeviceKind, port: String, watts: Double,
        source: Source = .live, children: [String] = [],
        isBlocked: Bool = false
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.port = port
        self.watts = max(0, watts)
        self.source = source
        self.children = children
        self.isBlocked = isBlocked
    }
}

/// How much the attached adapter can deliver, as opposed to what it is
/// delivering now.
public enum AdapterRating: Equatable, Sendable {
    /// The size printed on it, taken from its name: "70W USB-C Power Adapter".
    case rated(Int)
    /// The limit agreed for this connection, which can be a little lower: the
    /// same adapter negotiates 20 V at 3.39 A, or 68 W.
    case negotiated(Int)
}
