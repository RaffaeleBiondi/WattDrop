import Foundation

/// One instant of the machine's power state.
///
/// The three power figures obey conservation of energy:
///
///     adapterPower - batteryPower == systemLoad
///
/// `batteryPower` is signed the way the hardware reports it: **positive means
/// power flowing *into* the battery** (charging), negative means the battery is
/// supplying the machine (discharging). So a laptop drawing more than its
/// adapter can supply has a negative `batteryPower` and a `systemLoad` larger
/// than `adapterPower` — the case the Sankey draws as two ribbons converging.
public struct PowerSnapshot: Equatable, Sendable {
    /// Charge level, 0...100.
    public var percent: Double
    /// A power adapter is physically attached.
    public var externalConnected: Bool
    /// The battery is actively taking charge.
    public var isCharging: Bool
    /// The battery is at its charging target.
    public var fullyCharged: Bool
    /// Charging is being withheld while on AC (macOS charge limit, thermal hold,
    /// optimized charging...). Drives the "paused" glyph.
    public var chargingPaused: Bool

    /// Watts arriving from the wall, after adapter conversion losses.
    public var adapterPower: Double
    /// Watts into (+) or out of (-) the battery.
    public var batteryPower: Double
    /// Watts leaving the adapter and the battery for anything but the battery:
    /// the Mac itself plus whatever it powers through its ports. This is what
    /// drains the pack, so runtime and the menu bar use it.
    public var systemLoad: Double
    /// Accessories drawing power from the Mac's ports, a part of `systemLoad`.
    public var devices: [DevicePower]

    /// Rated output of the attached adapter, e.g. 96.
    public var adapterWatts: Int?
    /// Marketing name of the attached adapter.
    public var adapterName: String?

    /// Battery health as a percentage of design capacity.
    public var health: Double?
    public var cycleCount: Int?
    /// Cycles the pack is designed to last.
    public var designCycleCount: Int?
    /// Cell temperature in degrees Celsius.
    public var temperature: Double?
    /// Minutes until empty (discharging) or full (charging); nil when unknown.
    public var timeRemaining: Int?

    /// Energy left in the pack, in watt-hours.
    public var remainingWh: Double?
    /// Energy the pack holds when full, in watt-hours.
    public var fullWh: Double?

    public init(
        percent: Double = 0,
        externalConnected: Bool = false,
        isCharging: Bool = false,
        fullyCharged: Bool = false,
        chargingPaused: Bool = false,
        adapterPower: Double = 0,
        batteryPower: Double = 0,
        systemLoad: Double = 0,
        devices: [DevicePower] = [],
        adapterWatts: Int? = nil,
        adapterName: String? = nil,
        health: Double? = nil,
        cycleCount: Int? = nil,
        designCycleCount: Int? = nil,
        temperature: Double? = nil,
        timeRemaining: Int? = nil,
        remainingWh: Double? = nil,
        fullWh: Double? = nil
    ) {
        self.percent = percent
        self.externalConnected = externalConnected
        self.isCharging = isCharging
        self.fullyCharged = fullyCharged
        self.chargingPaused = chargingPaused
        self.adapterPower = adapterPower
        self.batteryPower = batteryPower
        self.systemLoad = systemLoad
        self.devices = devices
        self.adapterWatts = adapterWatts
        self.adapterName = adapterName
        self.health = health
        self.cycleCount = cycleCount
        self.designCycleCount = designCycleCount
        self.temperature = temperature
        self.timeRemaining = timeRemaining
        self.remainingWh = remainingWh
        self.fullWh = fullWh
    }

    /// Watts leaving the battery (0 while charging).
    public var batteryOutput: Double { max(0, -batteryPower) }
    /// Watts entering the battery (0 while discharging).
    public var batteryInput: Double { max(0, batteryPower) }

    /// Watts leaving through the ports. Never more than the whole load, even
    /// when the two sensors were read a moment apart.
    public var deviceLoad: Double {
        min(max(0, systemLoad), devices.reduce(0) { $0 + $1.watts })
    }
    /// Watts the Mac itself uses, with its accessories taken out.
    public var macLoad: Double { max(0, systemLoad - deviceLoad) }

    /// What the adapter is good for. The name carries the size people know it
    /// by; `adapterWatts` is only the contract in force.
    public var adapterRating: AdapterRating? {
        if let name = adapterName,
           let match = name.firstMatch(of: #/(\d{1,3})\s?W\b/#), let watts = Int(match.1), watts > 0 {
            return .rated(watts)
        }
        return adapterWatts.flatMap { $0 > 0 ? .negotiated($0) : nil }
    }

    /// The state of the reference screenshot: a 104 W load that a 96 W-class
    /// adapter cannot cover alone, so the battery makes up the difference.
    public static let sample = PowerSnapshot(
        percent: 79,
        externalConnected: true,
        isCharging: false,
        fullyCharged: false,
        chargingPaused: true,
        adapterPower: 87.77,
        batteryPower: -16.92,
        systemLoad: 104.69,
        adapterWatts: 96,
        adapterName: "96W USB-C Power Adapter",
        health: 96,
        cycleCount: 23,
        temperature: 29.8,
        timeRemaining: nil,
        remainingWh: 55.4,
        fullWh: 70.1
    )

    /// On AC with the pack filling: the wall feeds the machine and the battery.
    public static let charging = PowerSnapshot(
        percent: 42, externalConnected: true, isCharging: true,
        adapterPower: 61.40, batteryPower: 26.15, systemLoad: 35.25,
        adapterWatts: 96, adapterName: "96W USB-C Power Adapter",
        remainingWh: 29.4, fullWh: 70.1
    )

    /// Unplugged: one source, one sink, one full-height ribbon.
    public static let onBattery = PowerSnapshot(
        percent: 63, externalConnected: false,
        adapterPower: 0, batteryPower: -14.32, systemLoad: 14.32,
        remainingWh: 44.2, fullWh: 70.1
    )

    /// On AC, pack full: a single adapter-to-machine ribbon.
    public static let full = PowerSnapshot(
        percent: 100, externalConnected: true, fullyCharged: true,
        adapterPower: 19.04, batteryPower: 0, systemLoad: 19.04,
        adapterWatts: 96, adapterName: "96W USB-C Power Adapter",
        remainingWh: 70.1, fullWh: 70.1
    )

    // MARK: with accessories attached

    private static let phone = DevicePower(
        id: "Port-USB-C@1", name: "iPhone", kind: .phone, port: "USB-C port 1", watts: 12.34)
    private static let ssd = DevicePower(
        id: "Port-USB-C@2", name: "Samsung T7", kind: .storage, port: "USB-C port 2", watts: 3.18)
    private static let hub = DevicePower(
        id: "Port-USB-C@4", name: "USB-C Hub", kind: .hub, port: "USB-C port 4", watts: 1.06,
        children: ["Keyboard", "Mouse"])

    /// Charging the pack and a phone at once.
    public static let chargingWithPhone = PowerSnapshot(
        percent: 68, externalConnected: true, isCharging: true,
        adapterPower: 67.37, batteryPower: 13.10, systemLoad: 54.27, devices: [phone],
        adapterWatts: 68, adapterName: "70W USB-C Power Adapter ",
        remainingWh: 45.2, fullWh: 66.1
    )
    /// Every port in use while charging: the busiest the diagram gets.
    public static let chargingWithThree = PowerSnapshot(
        percent: 68, externalConnected: true, isCharging: true,
        adapterPower: 67.37, batteryPower: 9.12, systemLoad: 58.25, devices: [phone, ssd, hub],
        adapterWatts: 68, adapterName: "70W USB-C Power Adapter ",
        remainingWh: 45.2, fullWh: 66.1
    )
    /// Unplugged and still feeding accessories.
    public static let onBatteryWithTwo = PowerSnapshot(
        percent: 41, externalConnected: false,
        adapterPower: 0, batteryPower: -27.84, systemLoad: 27.84, devices: [phone, ssd],
        remainingWh: 27.1, fullWh: 66.1
    )
    /// Both sources at work, with a phone attached.
    public static let assistWithPhone = PowerSnapshot(
        percent: 79, externalConnected: true, chargingPaused: true,
        adapterPower: 67.37, batteryPower: -21.55, systemLoad: 88.92, devices: [phone],
        adapterWatts: 68, adapterName: "70W USB-C Power Adapter ",
        remainingWh: 52.2, fullWh: 66.1
    )
}
