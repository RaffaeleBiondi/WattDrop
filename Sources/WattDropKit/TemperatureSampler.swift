import Foundation

/// Reads every temperature the SMC has, while someone is looking at them.
///
/// Which keys are temperatures is found out once, at the first reading, and
/// remembered for good. Only the connection is given up by `stop`.
///
/// Safe to use from any thread. On an M5 a reading takes 1.5 ms of processor
/// time but 15 to 30 ms on the clock, waiting for the SMC, and the first one
/// some 10 more. That is a dropped frame, so the app should ask for `readings()`
/// and leave `sample()` to tools and tests.
public final class TemperatureSampler: @unchecked Sendable {

    /// What gets read, as closures so that tests can supply their own. The
    /// closures own the connection, so dropping them closes it.
    struct Source {
        /// Nil when the SMC did not list its keys.
        let keys: () -> [String]?
        let celsius: (String) -> Double?
        let reconnect: () -> Bool
    }

    /// Outside this a sensor is switched off, or the key is no temperature.
    static let plausible: ClosedRange<Double> = 10...130

    /// A key that has read exactly zero this many times running is asked again
    /// only at every `retry`th sample. Not dropped, because the GPU's sensors
    /// read zero while it is powered down.
    static let zerosBeforeRest = 3
    static let retry = 10

    private let catalog: TemperatureCatalog
    private let open: () -> Source?
    private let queue = DispatchQueue(label: "wattdrop.temperatures", qos: .utility)

    // Only touched on the queue.
    private var source: Source?
    private var keys: [String]?
    private var zeros: [String: Int] = [:]
    private var round = 0

    public convenience init(catalog: TemperatureCatalog = .current) {
        self.init(catalog: catalog, open: Self.openSMC)
    }

    init(catalog: TemperatureCatalog, open: @escaping () -> Source?) {
        self.catalog = catalog
        self.open = open
    }

    public var isRunning: Bool { queue.sync { source != nil } }

    /// Opens the SMC. Call when a section or page with temperatures opens.
    public func start() {
        queue.async { [self] in
            if source == nil { source = open() }
        }
    }

    /// Closes the SMC. A `readings()` already under way still completes.
    public func stop() {
        queue.async { [self] in
            source = nil
            zeros = [:]
            round = 0
        }
    }

    /// Call after waking: the connection may not survive sleep, and every
    /// reading would then fail in silence. Does nothing unless started.
    public func reconnect() {
        queue.async { [self] in
            guard let source else { return }
            zeros = [:]
            if !source.reconnect() { self.source = open() }
        }
    }

    /// Every sensor with a believable reading, always in the same order. Empty
    /// unless started.
    public func sample() -> [TemperatureReading] { queue.sync { read() } }

    /// The same, without holding up the caller.
    public func readings() async -> [TemperatureReading] {
        await withCheckedContinuation { done in
            queue.async { [self] in done.resume(returning: read()) }
        }
    }

    private func read() -> [TemperatureReading] {
        guard let source else { return [] }
        if keys == nil { keys = source.keys().map { catalog.sorted($0.filter(catalog.isTemperature)) } }
        guard let keys else { return [] }
        round += 1
        return keys.compactMap { key in
            if zeros[key, default: 0] >= Self.zerosBeforeRest, round % Self.retry != 0 { return nil }
            guard let celsius = source.celsius(key) else { return nil }
            zeros[key] = celsius == 0 ? zeros[key, default: 0] + 1 : nil
            guard Self.plausible.contains(celsius) else { return nil }
            return TemperatureReading(key: key, name: catalog.name(of: key),
                                      group: catalog.group(of: key), celsius: celsius)
        }
    }

    // MARK: - the real thing

    /// The types a temperature comes in. Other T keys hold indexes and flags.
    static let types: Set<String> = ["flt ", "sp78", "ioft"]

    static func celsius(bytes: [UInt8], type: String) -> Double? {
        let value: Double?
        if type == "ioft" {
            // Little-endian fixed point with 16 fractional bits.
            guard bytes.count == 8 else { return nil }
            let raw = bytes.reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            value = Double(Int64(bitPattern: raw)) / 65536
        } else {
            value = types.contains(type) ? SMCReader.decode(bytes: bytes, type: type) : nil
        }
        return value.flatMap { $0.isFinite ? $0 : nil }
    }

    private static func openSMC() -> Source? {
        guard let smc = SMCReader() else { return nil }
        return Source(
            keys: {
                guard let count = smc.keyCount, count > 0 else { return nil }
                let found = (0..<count).compactMap { smc.key(at: $0) }
                    .filter { $0.hasPrefix("T") && types.contains(smc.type(of: $0) ?? "") }
                return found.isEmpty ? nil : found
            },
            celsius: { key in
                smc.describe(key).flatMap { celsius(bytes: $0.bytes, type: $0.type) }
            },
            reconnect: { smc.reconnect() }
        )
    }
}
