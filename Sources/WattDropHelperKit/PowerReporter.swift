import Darwin
import Foundation
import WattDropKit

/// Measures what only root can, for as long as somebody asks.
///
/// The first `report` starts one `powermetrics` and reads every process's
/// energy counter; the next ones say what has been used since. Left alone for a
/// few seconds it stops the one and forgets the other, so that a helper nobody
/// is asking costs nothing.
///
/// Safe to use from any thread.
public final class PowerReporter: @unchecked Sendable {
    public enum Failure: LocalizedError {
        case notRoot

        public var errorDescription: String? {
            "Only the helper, running as root, can measure the whole Mac."
        }
    }

    /// What it runs on, so that tests can do without root and without waiting.
    struct Setup {
        var path = "/usr/bin/powermetrics"
        // By default the output is held back until a block is full, and the end
        // of a sample would arrive with the next one. `-b 1` passes on every line.
        var arguments = ["-f", "plist", "-i", "3000", "-b", "1", "-s", "cpu_power,gpu_power,ane_power,thermal"]
        /// Without a request for this long, everything stops.
        var idle: TimeInterval = 10
        /// Watts older than this describe a moment that has passed.
        var staleAfter: TimeInterval = 10
        var isRoot: () -> Bool = { geteuid() == 0 }
        var readProcesses: () -> [ProcessSample] = AppEnergySampler.readAll
        var user: () -> uid_t? = PowerReporter.userAtTheScreen
        var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    }

    /// Times `powermetrics` may be started while it is being asked for: once,
    /// and three more if it dies.
    static let maximumStarts = 4
    /// Shortest stretch worth measuring, in seconds, as for the app list.
    static let minimumInterval: TimeInterval = 1

    private let setup: Setup
    private let queue = DispatchQueue(label: HelperContract.label + ".power")

    // Everything below belongs to the queue.
    private var child: ChildProcess?
    private var starts = 0
    private var parser = PowerMetricsParser()
    private var latest: (sample: PowerMetricsSample, at: TimeInterval)?
    private var baseline: (processes: [Int32: ProcessSample], at: TimeInterval)?
    private var systemProcesses: ProcessCPUPower?
    private var allProcesses: ProcessCPUPower?
    private var idleTimer: DispatchSourceTimer?

    public convenience init() { self.init(Setup()) }

    init(_ setup: Setup) { self.setup = setup }

    deinit { forget() }

    /// The latest figures. The first call only starts measuring, and what is not
    /// known yet is nil.
    public func report() throws -> PowerReport {
        guard setup.isRoot() else { throw Failure.notRoot }
        return queue.sync {
            stayAwake()
            startIfNeeded()
            measureProcesses()
            let fresh = latest.flatMap { setup.now() - $0.at <= setup.staleAfter ? $0.sample : nil }
            return PowerReport(
                cpu: fresh?.cpu, gpu: fresh?.gpu, neuralEngine: fresh?.neuralEngine,
                thermalPressure: fresh?.thermalPressure,
                systemProcesses: systemProcesses, allProcesses: allProcesses)
        }
    }

    /// Stops measuring and forgets everything. Returns once `powermetrics` is
    /// gone, so it can be the last thing a helper does.
    public func stop() {
        queue.sync { forget() }
    }

    /// For tests.
    var childPid: pid_t? { queue.sync { child?.pid } }

    // MARK: - on the queue

    private func forget() {
        idleTimer?.cancel()
        idleTimer = nil
        child?.stop()
        child = nil
        starts = 0
        parser = PowerMetricsParser()
        latest = nil
        baseline = nil
        systemProcesses = nil
        allProcesses = nil
    }

    private func stayAwake() {
        if idleTimer == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { [weak self] in self?.forget() }
            idleTimer = timer
            timer.schedule(deadline: .now() + setup.idle)
            timer.resume()
        } else {
            idleTimer?.schedule(deadline: .now() + setup.idle)
        }
    }

    /// One that died is started again by the next request, which spaces the
    /// attempts out by itself.
    private func startIfNeeded() {
        guard child == nil, starts < Self.maximumStarts else { return }
        starts += 1
        parser = PowerMetricsParser()
        child = try? ChildProcess(
            setup.path, setup.arguments, queue: queue,
            onOutput: { [weak self] in self?.take($0) },
            onEnd: { [weak self] in self?.child = nil })
    }

    private func take(_ output: Data) {
        if let sample = parser.add(output).last { latest = (sample, setup.now()) }
    }

    private func measureProcesses() {
        let now = setup.now()
        if let baseline, now >= baseline.at, now - baseline.at < Self.minimumInterval { return }
        let current = setup.readProcesses()
        if let baseline, now > baseline.at {
            let interval = now - baseline.at
            let user = setup.user()
            allProcesses = .between(previous: baseline.processes, current: current, interval: interval)
            systemProcesses = .between(
                previous: baseline.processes, current: current.filter { $0.isSystem(besides: user) },
                interval: interval)
        }
        baseline = (Dictionary(current.map { ($0.pid, $0) }, uniquingKeysWith: { $1 }), now)
    }

    /// Whoever is logged in at the screen owns the console. Nil at the login
    /// window, where it is root's.
    static func userAtTheScreen() -> uid_t? {
        var info = stat()
        guard stat("/dev/console", &info) == 0, info.st_uid != 0 else { return nil }
        return info.st_uid
    }
}
