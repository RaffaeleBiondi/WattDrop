import Foundation

/// One of the SMC's port channels as it reads right now, for diagnostics.
public struct PortChannelReading: Sendable {
    /// The SMC's own number for the port, e.g. "D3", which is USB-C port 4 on a
    /// 14" MacBook Pro.
    public var channel: String
    public var port: String
    public var volts: Double?
    public var amps: Double?
    /// `D<n>PR`: 1 was seen on a port feeding a phone, 0 on the others.
    public var role: Int?
    /// The registry's figure for the same port, up to a minute old.
    public var registryWatts: Double?
}

/// Measures what each port is feeding and works out what is plugged into it.
///
/// The SMC has a voltage and a current sensor per port, `D<n>JV` and `D<n>JI`,
/// which move about once a second and count only power going out. Where they do
/// not exist the battery's registry entry has a figure of its own, renewed
/// about once a minute.
///
/// Reading is arranged so that an empty port costs a single sensor. Which ports
/// exist is settled once, and what is plugged into them is looked up only when
/// something about a port changes.
public final class PortPowerReader {
    /// More than any port can deliver; a larger figure is a bad reading.
    private static let plausible = 0.0...150.0
    /// `D1` to `D4`: no Mac laptop has more connectors that carry power.
    private static let numbers = 1...4

    /// Somewhere power can be measured, tied to a physical port if possible.
    private struct Channel {
        /// Position in the SMC's and the battery's own numbering, from 1.
        var number: Int
        var id: String
        var label: String
        /// MagSafe only ever brings power in, so it is not worth reading.
        var canFeed: Bool
    }

    private enum Supply {
        case undecided, smc([Channel]), registry([Channel])
    }

    /// What is remembered about a port with something on it.
    private struct Track {
        /// Everything that, by changing, calls for another look.
        struct Signs: Equatable {
            var state: PortState?
            var role: Int?
            var onMains: Bool
        }

        var presence = DevicePresence()
        var watts = 0.0
        var signs: Signs?
        var looks = LookSchedule()
        var chargerSeen = false
        var identity: DeviceIdentity?
        var isBlocked = false
    }

    private struct Sample {
        /// Nil when the sensor could not be read, which is not the same as 0.
        var watts: Double?
        var role: Int?
    }

    private let registry: PortRegistry
    private let memory: DeviceMemory
    private var supply = Supply.undecided
    private var tracks: [String: Track] = [:]

    public convenience init() {
        self.init(registry: IOKitPortRegistry(), memory: DeviceMemory(defaults: .standard))
    }

    init(registry: PortRegistry, memory: DeviceMemory = DeviceMemory()) {
        self.registry = registry
        self.memory = memory
    }

    /// Forgets the ports and everything on them, for after waking and whenever
    /// the SMC connection has been replaced.
    public func reset() {
        supply = .undecided
        tracks.removeAll()
    }

    /// The devices drawing power now, sorted by port.
    ///
    /// - Parameters:
    ///   - battery: properties of `AppleSmartBattery`, which the caller has
    ///     already read and which carry the fallback figures.
    ///   - now: monotonic seconds, from the same clock on every call.
    public func read(
        smc: SMCReading?, battery: [String: Any], externalConnected: Bool, at now: TimeInterval
    ) -> [DevicePower] {
        discover(smc)
        switch supply {
        case .undecided:
            return []
        case .smc(let channels):
            guard let smc else { return [] }
            return channels.compactMap {
                device(on: $0, Self.sample(smc, $0), .live, externalConnected, now)
            }
        case .registry(let channels):
            let figures = Self.registryWatts(battery)
            guard !figures.isEmpty || !tracks.isEmpty else { return [] }
            return channels.compactMap {
                let sample = Sample(watts: figures[$0.number] ?? 0, role: nil)
                return device(on: $0, sample, .registry, externalConnected, now)
            }
        }
    }

    /// Every channel with its raw readings, in use or not. Costs more than
    /// `read` and is not meant for the app itself.
    public func channelReadings(smc: SMCReading?, battery: [String: Any]) -> [PortChannelReading] {
        discover(smc)
        let figures = Self.registryWatts(battery)
        switch supply {
        case .undecided:
            return []
        case .smc(let channels):
            return channels.map { channel in
                let key = "D\(channel.number)"
                return PortChannelReading(
                    channel: key, port: channel.label,
                    volts: smc?.double(key + "JV"), amps: smc?.double(key + "JI"),
                    role: smc?.double(key + "PR").map { Int($0) },
                    registryWatts: figures[channel.number])
            }
        case .registry(let channels):
            return channels.map {
                PortChannelReading(channel: "-", port: $0.label, registryWatts: figures[$0.number])
            }
        }
    }

    // MARK: - discovery

    private func discover(_ smc: SMCReading?) {
        guard case .undecided = supply else { return }
        var numbers: [Int] = []
        if let smc {
            for n in Self.numbers {
                // No answer is not a no. Settling for the slow figures because
                // of one failed call would last until the next wake, so ask
                // again at the next reading instead.
                guard let volts = smc.has("D\(n)JV"), let amps = smc.has("D\(n)JI") else { return }
                if volts && amps { numbers.append(n) }
            }
        }

        let ports = registry.ports()
        guard !numbers.isEmpty else {
            // The battery numbers ports from 1 in the order the SMC does, which
            // where both exist is USB-C by number and then MagSafe.
            supply = .registry(ports.enumerated().map { Self.channel($0.offset + 1, $0.element) })
            return
        }
        supply = .smc(numbers.map { n in
            let uuid = smc?.bytes("D\(n)UI").map { $0.map { String(format: "%02x", $0) }.joined() }
            return Self.channel(n, ports.first { port in
                uuid != nil && port.uuid?.lowercased().filter { $0 != "-" } == uuid
            })
        }.sorted { a, b in
            func place(_ c: Channel) -> Int { ports.firstIndex { $0.id == c.id } ?? ports.count + c.number }
            return place(a) < place(b)
        })
    }

    /// A channel that matches no port is still measured. It goes without a port
    /// number, because the SMC's would be the wrong one.
    private static func channel(_ number: Int, _ port: PhysicalPort?) -> Channel {
        Channel(
            number: number, id: port?.id ?? "SMC-D\(number)", label: port?.label ?? "USB-C port",
            canFeed: port?.id.contains("MagSafe") != true)
    }

    // MARK: - reading

    private static func sample(_ smc: SMCReading, _ channel: Channel) -> Sample {
        guard channel.canFeed else { return Sample(watts: 0, role: nil) }
        let key = "D\(channel.number)"
        guard let amps = smc.double(key + "JI"), amps.isFinite else { return Sample() }
        // Nothing flows out of an empty port, so the rest is not worth asking.
        guard amps > 0 else { return Sample(watts: 0, role: nil) }
        guard let volts = smc.double(key + "JV"), volts.isFinite,
              plausible.contains(volts * amps) else { return Sample() }
        return Sample(watts: volts * amps, role: smc.double(key + "PR").map { Int($0) })
    }

    /// Watts by port number. `Watts` is in milliwatts despite its name. The
    /// configured and negotiated figures beside it are limits, not consumption.
    private static func registryWatts(_ battery: [String: Any]) -> [Int: Double] {
        guard let list = battery["PowerOutDetails"] as? [[String: Any]] else { return [:] }
        var out: [Int: Double] = [:]
        for entry in list {
            guard let number = (entry["PortIndex"] as? NSNumber)?.intValue,
                  let milliwatts = (entry["Watts"] as? NSNumber)?.doubleValue,
                  plausible.contains(milliwatts / 1000) else { continue }
            out[number] = milliwatts / 1000
        }
        return out
    }

    private func device(
        on channel: Channel, _ sample: Sample, _ source: DevicePower.Source,
        _ onMains: Bool, _ now: TimeInterval
    ) -> DevicePower? {
        var track = tracks[channel.id] ?? Track()
        // The usual case, an empty port, ends here without touching the registry.
        guard track.presence.isPresent || (sample.watts ?? 0) >= DevicePresence.appears else {
            tracks[channel.id] = nil
            return nil
        }

        let state = registry.state(of: channel.id)
        if let connections = state?.connections, let before = track.signs?.state?.connections,
           connections != before {
            // Swapped between two readings. What was known is about something else.
            track = Track()
        }
        // A role that could not be read this once is not a change.
        let signs = Track.Signs(
            state: state, role: sample.role ?? track.signs?.role, onMains: onMains)
        if signs != track.signs {
            track.signs = signs
            track.looks.restart(at: now)
        }
        if track.looks.isDue(at: now) {
            track.chargerSeen = registry.bringsPowerIn(channel.id)
            let found = registry.attachments(of: channel.id)
            if let identity = DeviceIdentifier.identify(found) {
                track.identity = identity
                if let partner = found.partner { memory.learn(identity, for: partner) }
            } else if track.identity?.isProvisional != false, let partner = found.partner {
                // A name it gave itself outlasts the data lines closing again.
                track.identity = DeviceIdentifier.provisional(partner, memory: memory)
            }
            track.isBlocked = found.isBlocked
            if track.identity?.isConclusive == true { track.looks.finish() }
        }

        // A charger on this port, by either account. The role only counts on
        // mains: on battery nothing can be coming in.
        let isIncoming = track.chargerSeen || (onMains && signs.role == 0)
        track.presence.update(
            watts: sample.watts, connected: state?.connected != false && !isIncoming, at: now)
        if let watts = sample.watts { track.watts = watts }
        tracks[channel.id] = track

        guard track.presence.isPresent else { return nil }
        let identity = track.identity ?? .unknown
        return DevicePower(
            id: channel.id, name: identity.name, kind: identity.kind, port: channel.label,
            watts: track.watts, source: source, children: identity.children,
            isBlocked: track.isBlocked && track.identity?.isProvisional != false)
    }
}
