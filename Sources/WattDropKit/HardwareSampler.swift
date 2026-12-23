import Darwin
import Foundation

/// Runs the hardware breakdown while someone is looking at it.
///
/// Nothing is opened until `start`, and `stop` lets go of all of it: the energy
/// counter subscription, the SMC connection and every reading so far. Between
/// the two, call `sample` on the timer that already drives the app list, passing
/// on what `AppEnergySampler` measured, so that both sections cost one pass over
/// the process table.
///
/// Not thread-safe; use it from one thread at a time.
public final class HardwareSampler {

    /// What gets read, as closures so that tests can supply their own. The
    /// closures own the connections, so dropping them closes everything.
    struct Source {
        /// Nil where the system has no energy counters.
        let counters: (() -> [CounterValue])?
        let fans: () -> [FanReading]
        let sensors: () -> [HardwareComponent: Double]
    }

    private let open: () -> Source
    private var source: Source?
    private var meter = EnergyMeter()
    private var readings: EnergyReadings?

    public convenience init() {
        self.init(open: Self.openHardware)
    }

    init(open: @escaping () -> Source) {
        self.open = open
    }

    public var isRunning: Bool { source != nil }

    /// Opens the sensors. Call when the section opens, and again after waking,
    /// preceded by `stop`: the SMC connection may not survive sleep.
    public func start() {
        guard source == nil else { return }
        source = open()
    }

    /// Closes the sensors and forgets every reading. Call when the section or
    /// the panel closes.
    public func stop() {
        source = nil
        meter = EnergyMeter()
        readings = nil
    }

    /// Reads the sensors and divides the load between components. Nil unless
    /// started.
    ///
    /// Watts need two readings at least a second apart, so the first call can
    /// only offer the CPU, and only if `processes` is given. A call that comes
    /// too soon keeps the watts from the last interval.
    ///
    /// - Parameters:
    ///   - macLoad: `PowerSnapshot.macLoad`.
    ///   - processes: `AppEnergySampler.cpuPower`, sampled just before.
    ///   - report: the helper's latest, nil without one.
    public func sample(
        macLoad: Double, processes: ProcessCPUPower?, report: PowerReport? = nil,
        at time: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> HardwareBreakdown? {
        guard let source else { return nil }
        if let counters = source.counters,
           let fresh = meter.add(counters(), at: time, processCPUWatts: processes?.watts) {
            readings = fresh
        }
        return HardwareBreakdown(
            macLoad: macLoad,
            energy: readings,
            processes: processes,
            sensors: source.sensors(),
            fans: source.fans(),
            // The counters only have to settle what the helper does not say.
            isSettling: report?.cpu == nil && source.counters != nil
                && (readings?.cpuCounter ?? .undetermined) == .undetermined,
            report: report
        )
    }

    // MARK: - the real thing

    private static func openHardware() -> Source {
        let counters = EnergyCounters()
        let smc = SMCReader()
        let verified = PowerSensor.usable(on: Sysctl.string("hw.model") ?? "")
        let fanCount = min(8, max(0, Int(smc?.double("FNum") ?? 0)))
        return Source(
            counters: counters.map { counters in { counters.read() } },
            fans: {
                (0..<fanCount).compactMap { index in
                    guard let rpm = smc?.double("F\(index)Ac"), (0..<20_000).contains(rpm) else { return nil }
                    return FanReading(rpm: rpm)
                }
            },
            sensors: {
                var out: [HardwareComponent: Double] = [:]
                for sensor in verified {
                    guard let watts = smc?.double(sensor.key), (0..<500).contains(watts) else { continue }
                    out[sensor.component] = watts
                }
                return out
            }
        )
    }
}

enum Sysctl {
    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }
}
