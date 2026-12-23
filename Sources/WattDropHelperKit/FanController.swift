import Foundation
import WattDropKit

public enum FanError: LocalizedError, Equatable {
    case noFan, unreadable, noSleepNotice

    public var errorDescription: String? {
        switch self {
        case .noFan: return HelperContract.noFan
        case .unreadable: return "The fan's speed could not be read."
        case .noSleepNotice: return "macOS does not say when the Mac goes to sleep, so the fan is left to it."
        }
    }
}

/// Decides what the fan does, and when it stops being ours to decide.
///
/// Whatever is unclear ends with the fan back under Apple's control, because
/// Apple's control is always safe and a speed left behind by us is not. It
/// touches no hardware itself, and is not thread-safe: `HelperService` runs it
/// on one queue.
public final class FanController {
    /// How often `tick` is wanted while `needsTicking`.
    public static let interval: TimeInterval = 2

    /// Passes in a row before giving up on sensors, writes or a fan that does
    /// not hold the target it was given.
    static let patience = 3
    /// How far the temperature has to fall before the curve follows it down.
    static let hysteresis: Double = 3
    /// From full speed to the slowest takes this long. Speeding up is immediate.
    static let slowdown: TimeInterval = 20
    static let tooHot: Double = 95
    static let tooHotFor: TimeInterval = 5
    /// Difference between the target written and the one read that means
    /// somebody else wrote it.
    static let foreignTarget: Double = 100
    /// How long the same command is turned down after writes kept failing. The
    /// app goes on renewing it, and each attempt would disturb the fan.
    static let pauseAfterFailure: TimeInterval = 30
    /// A sleep that was called off without notice is over by then. The clock
    /// stands still while the Mac sleeps, but not during the short wakes in
    /// between, so it only counts once the Mac is awake for good.
    static let longestFallingAsleep: TimeInterval = 60

    /// How long a mode may take to read back as it was written. An M5 says so at
    /// once; an M1 Pro went on giving the old one for up to 225 ms.
    static let settling: TimeInterval = 0.4
    private static let glance: TimeInterval = 0.02

    private enum Holder {
        case apple, us
        /// Given back, but the SMC has not confirmed it.
        case returning
    }

    private let fans: [Fan]
    private let sensors: FanSensing
    private let writer: FanWriting
    private let isAwake: () -> Bool
    private let now: () -> TimeInterval
    private let wait: (TimeInterval) -> Void

    private var command = FanCommand.automatic
    private var holder = Holder.apple
    /// Until then nobody knows whose the fan is.
    private var hasStarted = false
    private var note: FanStatus.Note?
    private var leaseEnds: TimeInterval = 0
    private var refused: (command: FanCommand, until: TimeInterval)?
    private var fallingAsleep: TimeInterval?
    private var hasWoken = false

    /// Fans told to be manual that have not read so yet. What they read may be
    /// old, so seeing Apple's mode there does not mean that they are Apple's.
    private var unconfirmed: Set<Int> = []
    /// The last target written to each fan, in the order of `fans`.
    private var written: [Double] = []
    private var lastPass: TimeInterval = 0
    /// The temperature the curve is read at: the hottest sensor on the way up,
    /// a little above it on the way down.
    private var felt: Double?
    private var hotSince: TimeInterval?
    private var flatOut = false
    private var blindPasses = 0
    private var failedPasses = 0
    private var foreignPasses = 0

    /// `isAwake` is false during the wakes that macOS makes for itself, with the
    /// display off. `now` has to be a clock that never goes back.
    public init(fans: [Fan], sensors: FanSensing, writer: FanWriting,
                isAwake: @escaping () -> Bool = { true },
                now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                wait: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.fans = fans
        self.sensors = sensors
        self.writer = writer
        self.isAwake = isAwake
        self.now = now
        self.wait = wait
    }

    public var needsTicking: Bool { command != .automatic || holder == .returning }

    // MARK: - what can be asked

    /// A helper that crashed or was killed left the fan as it was, so the first
    /// thing a new one does is give it back. It looks only once anything the last
    /// one wrote has had time to show.
    public func start() {
        hasStarted = true
        if !fans.isEmpty { wait(Self.settling) }
        giveBack()
    }

    /// Takes a new command, or renews the one in force.
    public func apply(_ wanted: FanCommand) throws -> FanStatus {
        guard !fans.isEmpty else { throw FanError.noFan }
        guard wanted != .automatic else {
            // Asked for by name, so it holds even if someone else has the fan.
            end(nil)
            refused = nil
            giveBack()
            return try status()
        }
        if let since = fallingAsleep {
            guard isAwake() else {
                fallingAsleep = now()
                return try status()
            }
            guard hasWoken || now() - since > Self.longestFallingAsleep else { return try status() }
            fallingAsleep = nil
        }
        if let refused {
            guard refused.command != wanted || now() >= refused.until else { return try status() }
            self.refused = nil
        }
        if holder == .returning, !giveBack() { return try status() }

        leaseEnds = now() + HelperContract.lease
        if wanted != command {
            command = wanted
            note = nil
            pass()
        }
        return try status()
    }

    public func tick() {
        if command != .automatic, now() >= leaseEnds { end(nil) }
        if holder == .returning, !giveBack() { return }
        if command != .automatic { pass() }
    }

    /// Ends whatever is in force. True once the fan is confirmed to be Apple's.
    @discardableResult
    public func release() -> Bool {
        end(nil)
        if holder == .returning || !hasStarted { giveBack() }
        return holder == .apple
    }

    /// Nothing watches the temperature while the Mac sleeps. The app's renewals
    /// can still arrive before it does, and must not take the fan again.
    public func willSleep() {
        release()
        fallingAsleep = now()
        hasWoken = false
    }

    public func didWake() {
        hasWoken = true
    }

    /// With more than one fan, the fastest speaks for all.
    public func status() throws -> FanStatus {
        guard let low = fans.map(\.limits.minimum).min(), let high = fans.map(\.limits.maximum).max()
        else { throw FanError.noFan }
        guard let rpm = fans.compactMap({ sensors.rpm(fan: $0.index) }).max() else { throw FanError.unreadable }
        return FanStatus(
            command: command,
            limits: FanLimits(minimum: low, maximum: high),
            rpm: rpm,
            target: fans.compactMap { sensors.target(fan: $0.index) }.max(),
            hottest: sensors.hottest(),
            note: holder == .returning ? .writeFailed : note)
    }

    // MARK: - one pass

    private func pass() {
        let time = now()
        let elapsed = min(max(0, time - lastPass), Self.interval * 2)
        lastPass = time

        let modes = fans.compactMap { sensors.mode(fan: $0.index) }
        guard let hottest = sensors.hottest(), modes.count == fans.count else {
            blindPasses += 1
            // A fan that is not held yet is not taken blindly.
            if holder == .apple || blindPasses >= Self.patience { end(.sensorsUnreadable) }
            return
        }
        blindPasses = 0

        guard modes.allSatisfy({ holder == .us ? $0 == FanMode.manual : FanMode.isApples($0) }) else {
            // Of several fans, the ones still in our mode are ours to return.
            return lose(returning: holder == .us && modes.contains(FanMode.manual))
        }
        feel(hottest, at: time)

        guard let wanted = wantedSpeed() else {
            if holder == .us { giveBack() }
            note = .belowCurve
            return
        }

        var protecting = false
        let goals = fans.map { fan -> Double in
            let asked = fan.limits.clamp(wanted)
            let floor = flatOut ? fan.limits.maximum : FanSafety.floor(at: hottest, limits: fan.limits)
            guard let floor, floor > asked else { return asked }
            protecting = true
            return floor
        }
        let held = holder == .us ? drive(to: goals, elapsed: elapsed) : take(goals)
        if held { note = protecting ? .protecting : nil }
    }

    private func wantedSpeed() -> Double? {
        switch command {
        case .automatic: return nil
        case .fixed(let rpm): return rpm
        case .curve(let curve): return felt.flatMap(curve.rpm)
        }
    }

    private func feel(_ hottest: Double, at time: TimeInterval) {
        felt = max(hottest, min(felt ?? hottest, hottest + Self.hysteresis))

        if hottest >= Self.tooHot {
            let since = hotSince ?? time
            hotSince = since
            if time - since >= Self.tooHotFor { flatOut = true }
        } else {
            hotSince = nil
            if hottest < Self.tooHot - Self.hysteresis { flatOut = false }
        }
    }

    /// Takes the fans from Apple without letting them slow down: each starts at
    /// what it is doing or what Apple is asking of it, whichever is faster, and
    /// comes down from there.
    private func take(_ goals: [Double]) -> Bool {
        var starts: [Double] = []
        for (fan, goal) in zip(fans, goals) {
            guard let rpm = sensors.rpm(fan: fan.index), let target = sensors.target(fan: fan.index) else {
                end(.sensorsUnreadable)
                return false
            }
            starts.append(max(goal, fan.limits.clamp(max(rpm, target))))
        }
        holder = .us
        written = starts
        for (fan, start) in zip(fans, starts) {
            // The mode comes first: in it, the fan keeps Apple's last target
            // until the next line replaces it.
            unconfirmed.insert(fan.index)
            guard writer.setManual(true, fan: fan.index),
                  writer.setTarget(start, fan: fan.index),
                  settles({ sensors.mode(fan: fan.index) == FanMode.manual })
            else {
                fail()
                return false
            }
            unconfirmed.remove(fan.index)
        }
        return true
    }

    private func drive(to goals: [Double], elapsed: TimeInterval) -> Bool {
        let foreign = zip(fans, written).contains { fan, written in
            sensors.target(fan: fan.index).map { abs($0 - written) > Self.foreignTarget } ?? false
        }
        if foreign {
            // Writing over it would be a fight, so this only waits and sees.
            foreignPasses += 1
            if foreignPasses >= Self.patience { lose(returning: true) }
            return false
        }
        foreignPasses = 0

        var failed = false
        for (i, fan) in fans.enumerated() {
            let step = (fan.limits.maximum - fan.limits.minimum) / Self.slowdown * elapsed
            let next = max(goals[i], written[i] - step)
            guard next != written[i] else { continue }
            if writer.setTarget(next, fan: fan.index) { written[i] = next } else { failed = true }
        }
        failedPasses = failed ? failedPasses + 1 : 0
        if failedPasses >= Self.patience { fail() }
        return !failed
    }

    // MARK: - letting go

    private func end(_ reason: FanStatus.Note?) {
        command = .automatic
        note = reason
        felt = nil
        hotSince = nil
        flatOut = false
        blindPasses = 0
        failedPasses = 0
        foreignPasses = 0
        if holder == .us { giveBack() }
    }

    private func fail() {
        refused = (command, now() + Self.pauseAfterFailure)
        end(.writeFailed)
    }

    /// Somebody else has the fan. The app's next renewals, which cannot know
    /// yet, are answered with the reason instead of taking it back.
    private func lose(returning: Bool) {
        refused = (command, now() + HelperContract.lease)
        if !returning { holder = .apple }
        end(.takenByAnotherProgram)
    }

    /// Hands every fan to Apple and reads it back. What does not work here is
    /// tried again at each tick. A fan that stays held in the meantime runs at
    /// full speed, because nothing adjusts it any more.
    @discardableResult
    private func giveBack() -> Bool {
        holder = .returning
        written = []
        if !unconfirmed.isEmpty {
            // Whatever they read, and with time for both writes to show.
            for fan in unconfirmed { _ = writer.setManual(false, fan: fan) }
            wait(Self.settling)
            unconfirmed = []
        }
        for _ in 0..<Self.patience {
            for fan in fans where !FanMode.isApples(sensors.mode(fan: fan.index)) {
                _ = writer.setManual(false, fan: fan.index)
            }
            if settles({ fans.allSatisfy { FanMode.isApples(sensors.mode(fan: $0.index)) } }) {
                holder = .apple
                return true
            }
            for fan in fans where !FanMode.isApples(sensors.mode(fan: fan.index))
                && sensors.target(fan: fan.index) != fan.limits.maximum {
                _ = writer.setTarget(fan.limits.maximum, fan: fan.index)
            }
        }
        return false
    }

    /// Looks until it is so, or until it should have been.
    private func settles(_ isSo: () -> Bool) -> Bool {
        var waited: TimeInterval = 0
        while !isSo() {
            guard waited < Self.settling else { return false }
            wait(Self.glance)
            waited += Self.glance
        }
        return true
    }
}
