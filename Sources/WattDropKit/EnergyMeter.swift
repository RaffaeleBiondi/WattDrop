import Foundation

/// One energy counter as the system hands it over: a running total in whatever
/// unit its label names.
public struct CounterValue: Equatable, Sendable {
    public let name: String
    public let unit: String
    public let value: Int64

    public init(name: String, unit: String, value: Int64) {
        self.name = name
        self.unit = unit
        self.value = value
    }
}

/// The counters worth reading, out of the 169 an M5 lists.
///
/// The rest are parts of these - single cores, SRAM, per-frequency detail - and
/// adding a part to its whole counts the same joules twice. The plain "GPU"
/// channel is an older duplicate of "GPU Energy".
public enum EnergyChannel: Hashable, Sendable {
    case cpu, performanceCores, efficiencyCores, gpu, neuralEngine, memory

    /// Names differ between chips: M1 says EACC_CPU and PACC0_CPU where later
    /// ones say ECPU and PCPU, and an Ultra prefixes each with its die.
    ///
    /// Matched by hand because Swift's regular expressions took most of the
    /// time it takes to open the counters.
    public init?(counterName: String) {
        var name = Substring(counterName)
        if name.hasPrefix("DIE_") {
            name = name.dropFirst(4).drop(while: Self.isDigit)
            guard name.first == "_" else { return nil }
            name = name.dropFirst()
        }
        switch name {
        case "CPU Energy": self = .cpu
        case "GPU Energy": self = .gpu
        case "PCPU": self = .performanceCores
        case "ECPU": self = .efficiencyCores
        default:
            // The rest carry a number, or a pair of them: PACC1_CPU, ANE0_1.
            if name.hasPrefix("PACC"), name.dropFirst(4).drop(while: Self.isDigit) == "_CPU" {
                self = .performanceCores
            } else if name.hasPrefix("EACC"), name.dropFirst(4).drop(while: Self.isDigit) == "_CPU" {
                self = .efficiencyCores
            } else if name.hasPrefix("ANE"), name.dropFirst(3).allSatisfy({ Self.isDigit($0) || $0 == "_" }) {
                self = .neuralEngine
            } else if name.hasPrefix("DRAM"), name.dropFirst(4).allSatisfy(Self.isDigit) {
                self = .memory
            } else {
                return nil
            }
        }
    }

    private static func isDigit(_ c: Character) -> Bool { ("0"..."9").contains(c) }
}

/// The arithmetic between two readings of one counter.
enum CounterMath {

    /// Nil for a label that is not recognised. Units vary between channels of
    /// one machine, and guessing wrong is a thousandfold error.
    static func joulesPerCount(unit: String) -> Double? {
        switch unit.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "J": return 1
        case "mJ": return 1e-3
        // Both characters Unicode has for micro.
        case "uJ", "\u{00B5}J", "\u{03BC}J": return 1e-6
        case "nJ": return 1e-9
        default: return nil
        }
    }

    /// Joules used between two readings, or nil when that cannot be told.
    ///
    /// A counter that went backwards was either reset or wrapped, and there is
    /// no telling which, so the stretch is unknown rather than guessed at. The
    /// next one starts from the new value and is good again.
    static func joules(from before: CounterValue, to after: CounterValue) -> Double? {
        guard before.unit == after.unit, after.value >= before.value,
              let scale = joulesPerCount(unit: after.unit) else { return nil }
        return Double(after.value.subtractingReportingOverflow(before.value).partialValue.magnitude) * scale
    }
}

/// Watts per component over one interval. Nil means there is no reading, which
/// is a different thing from a component that used nothing.
public struct EnergyReadings: Equatable, Sendable {

    /// Whether the CPU counter, and the group that shares its fate, can be used.
    public enum CounterState: Equatable, Sendable {
        /// No CPU counter among the channels.
        case missing
        /// Not enough seen yet to say.
        case undetermined
        case working
        /// Standing still while processes were using the CPU.
        case frozen
    }

    public var cpuCounter: CounterState
    /// The whole CPU, including what no process is billed for.
    public var cpu: Double?
    public var performanceCores: Double?
    public var efficiencyCores: Double?
    public var gpu: Double?
    public var neuralEngine: Double?
    public var memory: Double?

    public init(
        cpuCounter: CounterState, cpu: Double? = nil,
        performanceCores: Double? = nil, efficiencyCores: Double? = nil,
        gpu: Double? = nil, neuralEngine: Double? = nil, memory: Double? = nil
    ) {
        self.cpuCounter = cpuCounter
        self.cpu = cpu
        self.performanceCores = performanceCores
        self.efficiencyCores = efficiencyCores
        self.gpu = gpu
        self.neuralEngine = neuralEngine
        self.memory = memory
    }
}

/// Turns successive counter readings into watts, and decides which of them to
/// believe.
///
/// macOS 27 still lists every energy counter but only the GPU's advances
/// steadily. The others keep a large, plausible total that stands still for
/// minutes and then catches up in a step or two, at no fixed interval. In
/// between, the difference between two readings is a clean zero - and a zero
/// shown for a Neural Engine that is hard at work is a lie. What gives them away
/// is the CPU: if processes used CPU energy and the CPU counter did not move,
/// the group cannot be used, for as long as this meter lasts.
public struct EnergyMeter {
    /// Shortest stretch worth measuring, in seconds, as for the app list.
    public static let minimumInterval: TimeInterval = 1

    /// CPU energy, in joules, that processes must have used before a counter
    /// standing still means anything. Fifty steps of a millijoule counter.
    static let evidence = 0.05

    /// Intervals in a row the CPU counter has to advance in before it counts as
    /// working. The meter may well start just before a frozen counter catches
    /// up, and on an M5 that was seen to gain 7522 J between two readings five
    /// seconds apart, or 1500 W, and to move once more in the next five.
    static let advancesNeeded = 4

    /// The split is shown only if it accounts for the total to within this
    /// share. Some chips leave part of the CPU out of the cluster counters.
    static let splitTolerance = 0.1

    private var previous: [String: CounterValue] = [:]
    private var lastAddedAt: TimeInterval?
    private var advances = 0
    private var state = EnergyReadings.CounterState.undetermined
    private var gpuHasAdvanced = false

    public init() {}

    /// Adds a reading and returns the watts since the one before.
    ///
    /// Returns nil for the first reading, for one that comes too soon - which
    /// leaves the baseline alone, so the next covers the whole stretch - and
    /// after the clock went backwards.
    ///
    /// - Parameters:
    ///   - time: seconds on a clock that does not run during sleep.
    ///   - processCPUWatts: what the user's processes used over about the same
    ///     stretch, or nil if unknown. Only ever evidence, never a reading.
    public mutating func add(
        _ counters: [CounterValue], at time: TimeInterval, processCPUWatts: Double?
    ) -> EnergyReadings? {
        let current = Self.keyed(counters)
        guard let last = lastAddedAt, time >= last else {
            store(current, at: time)
            return nil
        }
        let interval = time - last
        guard interval >= Self.minimumInterval else { return nil }
        defer { store(current, at: time) }

        func watts(_ channel: EnergyChannel) -> Double? {
            joules(channel, in: current).map { $0 / interval }
        }

        let cpu = watts(.cpu)
        let isListed = current.values.contains { EnergyChannel(counterName: $0.name) == .cpu }
        judge(cpu: cpu, isListed: isListed, processJoules: (processCPUWatts ?? 0) * interval)

        var out = EnergyReadings(cpuCounter: state)
        if let gpu = watts(.gpu) {
            if gpu > 0 { gpuHasAdvanced = true }
            // Outside the group that freezes, so the CPU cannot vouch against
            // it. Having moved once, or a CPU counter that works, will do.
            if gpuHasAdvanced || state == .working { out.gpu = gpu }
        }
        guard state == .working, let cpu else { return out }
        out.cpu = cpu
        out.neuralEngine = watts(.neuralEngine)
        // Memory is refreshed for as long as it holds anything, so a zero here
        // is a counter that is not kept, not memory at rest.
        out.memory = watts(.memory).flatMap { $0 > 0 ? $0 : nil }
        if let p = watts(.performanceCores), let e = watts(.efficiencyCores),
           abs(p + e - cpu) <= cpu * Self.splitTolerance {
            out.performanceCores = p
            out.efficiencyCores = e
        }
        return out
    }

    private mutating func judge(cpu: Double?, isListed: Bool, processJoules: Double) {
        // Settled for good. Whether the counters are kept up to date is the
        // system's policy, not a passing state, and a catch-up must not bring
        // the rows back for a moment.
        guard state != .frozen else { return }
        guard isListed else {
            advances = 0
            state = .missing
            return
        }
        if let cpu, cpu > 0 {
            advances += 1
            state = advances >= Self.advancesNeeded ? .working : .undetermined
            return
        }
        advances = 0
        // Without evidence it was reset, or stands still with nobody known to
        // have used the CPU.
        state = cpu != nil && processJoules >= Self.evidence ? .frozen : .undetermined
    }

    /// Joules over every counter of a channel, or nil if any one is unknown:
    /// half of a two-die GPU is not the GPU.
    private func joules(_ channel: EnergyChannel, in current: [String: CounterValue]) -> Double? {
        func keys(_ values: [String: CounterValue]) -> Set<String> {
            Set(values.filter { EnergyChannel(counterName: $0.value.name) == channel }.keys)
        }
        let now = keys(current)
        guard !now.isEmpty, now == keys(previous) else { return nil }
        var total = 0.0
        for key in now {
            guard let before = previous[key], let after = current[key],
                  let joules = CounterMath.joules(from: before, to: after) else { return nil }
            total += joules
        }
        return total
    }

    /// Numbers repeated names, so that two dies listing the same one stay apart.
    private static func keyed(_ counters: [CounterValue]) -> [String: CounterValue] {
        var seen: [String: Int] = [:]
        var out: [String: CounterValue] = [:]
        for counter in counters {
            let n = seen[counter.name, default: 0]
            seen[counter.name] = n + 1
            out["\(counter.name)#\(n)"] = counter
        }
        return out
    }

    private mutating func store(_ counters: [String: CounterValue], at time: TimeInterval) {
        previous = counters
        lastAddedAt = time
    }
}
