import Darwin
import Foundation

/// One process's cumulative energy counter at a moment in time.
public struct ProcessSample: Equatable, Sendable {
    public let pid: Int32
    public let ppid: Int32
    public let name: String
    /// `ri_energy_nj`, the kernel's cumulative energy attribution in nanojoules.
    public let energyNanojoules: UInt64
    /// `ri_penergy_nj`, the part of that spent on performance cores.
    public let performanceNanojoules: UInt64
    /// `ri_proc_start_abstime`. Pids are reused, so it takes both to tell
    /// whether two samples are of the same process.
    public let startTime: UInt64
    /// Who started the process, and whose rights it has. They differ for a few:
    /// loginwindow is root's but acts as the user. Nil when they could not be
    /// read.
    public let realUser: uid_t?
    public let effectiveUser: uid_t?

    public init(
        pid: Int32, ppid: Int32, name: String, energyNanojoules: UInt64,
        performanceNanojoules: UInt64 = 0, startTime: UInt64 = 0,
        realUser: uid_t? = nil, effectiveUser: uid_t? = nil
    ) {
        self.pid = pid
        self.ppid = ppid
        self.name = name
        self.energyNanojoules = energyNanojoules
        self.performanceNanojoules = performanceNanojoules
        self.startTime = startTime
        self.realUser = realUser
        self.effectiveUser = effectiveUser
    }

    /// Whether the process is the system's, given who is at the screen: neither
    /// started by them nor running with their rights.
    ///
    /// The effective user is what lets the app read a process, so whatever this
    /// accepts is missing from the app's own list and never counted twice. Nil
    /// at the login window, where every process is the system's.
    public func isSystem(besides user: uid_t?) -> Bool {
        guard let user else { return true }
        guard let realUser, let effectiveUser else { return false }
        return realUser != user && effectiveUser != user
    }
}

/// An app's share of power, in watts.
public struct AppPower: Equatable, Sendable, Identifiable {
    public let pid: Int32
    public let name: String
    public let watts: Double
    public var id: Int32 { pid }

    public init(pid: Int32, name: String, watts: Double) {
        self.pid = pid
        self.name = name
        self.watts = watts
    }
}

/// CPU power of a set of processes, together.
///
/// In the app that is the user's own processes, not the whole CPU: WindowServer
/// and the other system daemons are refused to it. The helper reads them all.
public struct ProcessCPUPower: Codable, Equatable, Sendable {
    public let performanceWatts: Double
    public let efficiencyWatts: Double
    public var watts: Double { performanceWatts + efficiencyWatts }

    public init(performanceWatts: Double, efficiencyWatts: Double) {
        self.performanceWatts = performanceWatts
        self.efficiencyWatts = efficiencyWatts
    }

    /// Only processes present in both samples count. One that started in
    /// between brings a counter covering its whole life, and one that exited
    /// takes its last few joules with it: a small loss, never a spike.
    public static func between(
        previous: [Int32: ProcessSample], current: [ProcessSample], interval: Double
    ) -> ProcessCPUPower? {
        guard interval > 0 else { return nil }
        var performance = 0.0, efficiency = 0.0
        for sample in current {
            guard let before = previous[sample.pid], before.startTime == sample.startTime,
                  sample.energyNanojoules >= before.energyNanojoules else { continue }
            let total = Double(sample.energyNanojoules - before.energyNanojoules)
            let p = sample.performanceNanojoules >= before.performanceNanojoules
                ? min(total, Double(sample.performanceNanojoules - before.performanceNanojoules)) : 0
            performance += p
            efficiency += total - p
        }
        return ProcessCPUPower(performanceWatts: performance / 1e9 / interval,
                               efficiencyWatts: efficiency / 1e9 / interval)
    }
}

/// Turns two sets of process energy counters into per-app wattage.
///
/// Helper processes are folded into the app that spawned them by walking the
/// parent chain, so a browser's twenty renderers appear as one row rather than
/// burying everything else.
public enum AppPowerAggregator {

    /// - Parameters:
    ///   - previous: counters from the earlier sample, keyed by pid.
    ///   - current: counters from the later sample.
    ///   - interval: seconds between the two samples.
    ///   - appNames: display names for pids that are user-facing applications.
    ///     A process whose ancestor appears here is attributed to that ancestor.
    public static func aggregate(
        previous: [Int32: ProcessSample],
        current: [ProcessSample],
        interval: Double,
        appNames: [Int32: String] = [:]
    ) -> [AppPower] {
        guard interval > 0 else { return [] }

        let byPid = Dictionary(current.map { ($0.pid, $0) }, uniquingKeysWith: { $1 })
        var totals: [Int32: (name: String, joules: Double)] = [:]

        for sample in current {
            guard let before = previous[sample.pid] else { continue }
            // A counter that went backwards means the pid was recycled.
            guard sample.energyNanojoules >= before.energyNanojoules else { continue }
            let joules = Double(sample.energyNanojoules - before.energyNanojoules) / 1e9
            guard joules > 0 else { continue }

            let owner = root(of: sample, in: byPid, appNames: appNames)
            let name = appNames[owner.pid] ?? owner.name
            totals[owner.pid, default: (name, 0)].joules += joules
        }

        return totals
            .map { AppPower(pid: $0.key, name: $0.value.name, watts: $0.value.joules / interval) }
            .sorted { ($0.watts, $1.name) > ($1.watts, $0.name) }
    }

    /// Walks up the parent chain to the owning application, stopping at the
    /// first ancestor that is a known app. Falls back to the topmost ancestor
    /// still owned by the session.
    private static func root(
        of sample: ProcessSample,
        in byPid: [Int32: ProcessSample],
        appNames: [Int32: String]
    ) -> ProcessSample {
        if appNames[sample.pid] != nil { return sample }
        var node = sample
        var hops = 0
        while hops < 12, node.ppid > 1, let parent = byPid[node.ppid] {
            if appNames[parent.pid] != nil { return parent }
            node = parent
            hops += 1
        }
        return sample
    }
}

/// Reads every readable process's energy counter.
///
/// `proc_pid_rusage` succeeds for processes the current user owns, which covers
/// the apps a person actually runs; root-owned daemons are skipped rather than
/// guessed at. As root, in the helper, it succeeds for all of them.
public final class AppEnergySampler {
    /// Shortest stretch worth measuring, in seconds. Over a few milliseconds
    /// the result says which process happened to be running, not what each app
    /// draws.
    static let minimumInterval: TimeInterval = 1

    /// The total behind the last list `sample` returned, from the same scan.
    /// Nil until there is one, and again after a new baseline.
    public private(set) var cpuPower: ProcessCPUPower?

    private var previous: [Int32: ProcessSample] = [:]
    private var lastSampledAt: Date?
    private let readProcesses: () -> [ProcessSample]

    public convenience init() {
        self.init(readProcesses: Self.readAll)
    }

    /// Lets tests supply the counters.
    init(readProcesses: @escaping () -> [ProcessSample]) {
        self.readProcesses = readProcesses
    }

    /// Reads the counters and measures from here on, discarding whatever was
    /// used since the last baseline.
    public func rebaseline(now: Date = Date()) {
        cpuPower = nil
        store(readProcesses(), at: now)
    }

    /// Samples now and returns per-app watts measured since the previous call.
    ///
    /// The first call has nothing to compare against and returns an empty list.
    /// So does one that comes too soon after the last, which leaves the baseline
    /// alone: the next call then measures the whole stretch.
    public func sample(appNames: [Int32: String] = [:], now: Date = Date()) -> [AppPower] {
        // A negative interval means the clock was set back. The baseline's time
        // is meaningless then, and waiting to pass it again could take hours.
        guard let last = lastSampledAt, now >= last else {
            rebaseline(now: now)
            return []
        }
        let interval = now.timeIntervalSince(last)
        guard interval >= Self.minimumInterval else { return [] }

        let current = readProcesses()
        defer { store(current, at: now) }
        cpuPower = ProcessCPUPower.between(previous: previous, current: current, interval: interval)
        return AppPowerAggregator.aggregate(
            previous: previous,
            current: current,
            interval: interval,
            appNames: appNames
        )
    }

    private func store(_ samples: [ProcessSample], at now: Date) {
        previous = Dictionary(samples.map { ($0.pid, $0) }, uniquingKeysWith: { $1 })
        lastSampledAt = now
    }

    /// Total energy counter across all readable processes, for diagnostics.
    public static func readAll() -> [ProcessSample] {
        let count = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(count) / MemoryLayout<Int32>.size)
        let used = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, count)
        guard used > 0 else { return [] }

        var out: [ProcessSample] = []
        out.reserveCapacity(pids.count)
        for pid in pids.prefix(Int(used) / MemoryLayout<Int32>.size) where pid > 0 {
            guard let usage = usage(pid) else { continue }
            let info = shortInfo(pid)
            out.append(ProcessSample(
                pid: pid,
                ppid: info.map { Int32(bitPattern: $0.pbsi_ppid) } ?? 0,
                name: processName(pid),
                energyNanojoules: usage.ri_energy_nj,
                performanceNanojoules: usage.ri_penergy_nj,
                startTime: usage.ri_proc_start_abstime,
                realUser: info?.pbsi_ruid,
                effectiveUser: info?.pbsi_uid
            ))
        }
        return out
    }

    private static func usage(_ pid: Int32) -> rusage_info_v6? {
        var usage = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        return result == 0 ? usage : nil
    }

    private static func shortInfo(_ pid: Int32) -> proc_bsdshortinfo? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        let got = proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size)
        return got == size ? info : nil
    }

    static func processName(_ pid: Int32) -> String {
        var buf = [CChar](repeating: 0, count: 256)
        let n = proc_name(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : "pid \(pid)"
    }
}
