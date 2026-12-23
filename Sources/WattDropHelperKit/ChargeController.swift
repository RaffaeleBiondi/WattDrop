import Foundation
import WattDropKit

/// Turns what was asked into the one number macOS keeps, and says how it goes.
///
/// macOS enforces the limit by itself, asleep or awake, whether or not the app
/// or this helper runs. All that is left to do here is to move the number when
/// the range, the heat or a full charge asks for another one.
///
/// Call `tick` about every 30 seconds and whenever the power sources change,
/// which includes every percent: with a range, how soon a falling charge is
/// followed decides whether macOS has time to begin a top-up.
///
/// Safe to call from any thread.
public final class ChargeController: @unchecked Sendable {
    /// How long macOS gets to report a new limit before that is a problem.
    static let patience: TimeInterval = 60
    /// Celsius below the heat limit at which charging resumes, and the shortest pause.
    static let coolingMargin = 2.0
    static let shortestPause: TimeInterval = 300
    /// Percent above the limit that cannot be drift any more.
    static let clearRise = 2
    /// Shortest time between two searches of the log.
    static let lookInterval: TimeInterval = 900
    /// A longer gap between ticks than this means that nobody was watching.
    static let absence: TimeInterval = 600
    /// A sleep that was called off without notice is over by then.
    static let longestFallingAsleep: TimeInterval = 60

    private struct Request {
        let percent: Int
        var at: Date
        var isConfirmed: Bool
    }
    private struct Pause {
        let percent: Int
        let since: Date
    }

    private let limiter: ChargeLimitSetting
    private let battery: ChargeReadingSource
    private let store: ChargeStoring
    private let watch: CalibrationWatching
    private let isAwake: () -> Bool
    private let restorePatience: TimeInterval
    private let now: () -> Date
    private let lock = NSRecursiveLock()

    /// Nil while there is nothing of ours in force.
    private var record: ChargeRecord?
    private var request: Request?
    /// What macOS said last. Nil when it does not say.
    private var registered: Int?
    /// Why it does not.
    private var silence: String?
    /// A limit that could not be set.
    private var trouble: String?

    /// With a range: the charge being held. Only ever follows it down.
    private var held: Int?
    private var pause: Pause?

    private var asleepSince: Date?
    private var lastTick: Date?
    /// The lowest charge since the last request or since the cable went in: a
    /// charge above the limit that has not risen is only on its way down.
    private var lowest: Int?
    private var isCalibrating = false
    private var isLooking = false
    private var hasLooked = false
    private var lastLook: Date?

    /// `restorePatience` is how long undoing everything waits for macOS to agree.
    public init(limiter: ChargeLimitSetting = SystemChargeLimit(),
                battery: ChargeReadingSource = SystemChargeReading(),
                store: ChargeStoring = ChargeStore(),
                watch: CalibrationWatching = CalibrationLog(),
                isAwake: @escaping () -> Bool = MacPower.isFullyAwake,
                restorePatience: TimeInterval = 8,
                now: @escaping () -> Date = Date.init) {
        self.limiter = limiter
        self.battery = battery
        self.store = store
        self.watch = watch
        self.isAwake = isAwake
        self.restorePatience = restorePatience
        self.now = now
        record = store.load()
    }

    // MARK: requests

    public func apply(_ settings: ChargeSettings) throws -> ChargeStatus {
        try change { record, reading in
            let old = record.settings
            if old?.limit != settings.limit || old?.resumeBelow != settings.resumeBelow {
                record.isFilling = false
                held = nil
            }
            record.settings = settings
            // Only a pause that the new settings would begin at once goes on.
            let isHot = settings.heatLimit.map { (reading.temperature ?? 0) > $0 } ?? false
            if !isHot { pause = nil }
        }
    }

    public func chargeToFullOnce(_ on: Bool) throws -> ChargeStatus {
        // Another program's limit is not ours to change by calling something off.
        if !on, lock.withLock({ record?.hasYielded ?? true }) { return status() }
        return try change { record, reading in
            guard !on || reading.externalPower else { throw ChargeError.noCable }
            record.fullOnce = on
            held = nil
        }
    }

    /// Asks macOS for nothing but its present limit.
    public func status() -> ChargeStatus {
        lock.withLock {
            let reading = battery.read()
            observe()
            return describe(reading)
        }
    }

    /// The limit from before the helper, unless another program has set one of
    /// its own since. False when that failed and is worth trying again.
    ///
    /// Waits until macOS reports it: the record is the only trace of that limit,
    /// and whoever asks next would take the present one for it.
    public func restoreOriginal() -> Bool {
        lock.withLock {
            if let record, !record.hasYielded {
                do { try limiter.write(record.original) } catch { return false }
                let deadline = ProcessInfo.processInfo.systemUptime + restorePatience
                while (try? limiter.read()) != record.original {
                    guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
                    Thread.sleep(forTimeInterval: 0.2)
                }
            }
            guard store.remove() else { return false }
            forget()
            return true
        }
    }

    // MARK: events

    public func tick() {
        lock.withLock {
            if let asleepSince, isAwake(), hasPassed(Self.longestFallingAsleep, since: asleepSince) {
                self.asleepSince = nil
            }
            guard record != nil, asleepSince == nil, let reading = battery.read() else { return }
            observe()
            do { try advance(reading) } catch { trouble = error.localizedDescription }
            lastTick = now()
        }
    }

    /// Nobody will be there to end a pause, and a sleeping Mac cools down, so
    /// macOS is left with the limit itself.
    public func willSleep() {
        lock.withLock {
            guard record != nil, asleepSince == nil else { return }
            if pause != nil, let reading = battery.read() {
                pause = nil
                observe()
                try? register(reading)
            }
            asleepSince = now()
        }
    }

    public func didWake() {
        lock.withLock {
            asleepSince = nil
            if request?.isConfirmed == false { request?.at = now() }
            // Charged while asleep: holding the old value would drain it again.
            if let held, let reading = battery.read(), reading.percent >= held + Self.clearRise { self.held = nil }
            tick()
        }
    }

    // MARK: rules

    /// Saves before the first change, so that there is always a way back, and
    /// undoes everything if macOS does not take the request.
    private func change(_ edit: (inout ChargeRecord, ChargeReading) throws -> Void) throws -> ChargeStatus {
        try lock.withLock {
            guard let reading = battery.read() else { throw ChargeError.noBattery }
            let present = try limiter.read()
            let before = (record, held, pause)
            asleepSince = nil
            do {
                // A limit that another program set since is the one to go back to.
                var next: ChargeRecord
                if let record, !record.hasYielded { next = record } else {
                    next = ChargeRecord(original: max(present, ChargeSettings.limits.lowerBound))
                    next.lastCalibration = record?.lastCalibration
                }
                try edit(&next, reading)
                try store.save(next)
                record = next
                // Asking for the same again is how a limit that macOS did not
                // take, or that another program replaced, is set once more.
                let isRepeat = trouble != nil || (request?.isConfirmed == true && request?.percent != present)
                if isRepeat { request = nil }
                trouble = nil
                observe()
                try advance(reading, insisting: isRepeat)
            } catch {
                (record, held, pause) = before
                if let old = before.0 { try? store.save(old) } else { _ = store.remove() }
                throw error
            }
            return describe(reading)
        }
    }

    /// Compares what macOS says with what it was asked.
    private func observe() {
        do {
            registered = try limiter.read()
            silence = nil
        } catch {
            registered = nil
            silence = error.localizedDescription
        }
        guard let registered, let request, let record else { return }
        if registered == request.percent {
            self.request?.isConfirmed = true
            trouble = nil
            if record.hasYielded { update { $0.hasYielded = false } }
        } else if request.isConfirmed {
            guard !record.hasYielded else { return }
            pause = nil
            isCalibrating = false
            update {
                $0.hasYielded = true
                $0.fullOnce = false
            }
            // A full charge was all that was ours.
            if record.settings == nil, store.remove() { forget() }
        } else if hasPassed(Self.patience, since: request.at) {
            trouble = "macOS did not take the limit of \(request.percent)%. It reports \(registered)%."
        }
    }

    private func advance(_ reading: ChargeReading, insisting: Bool = false) throws {
        guard registered != nil, let record, !record.hasYielded else { return }
        if record.fullOnce, reading.percent >= 100 || !reading.externalPower {
            held = nil
            update { $0.fullOnce = false }
        }
        watchForCalibration(reading)
        followRange(reading)
        watchHeat(reading)
        try register(reading, insisting: insisting)
        // The full charge was all there was to do, and it is over.
        if self.record?.settings == nil, self.record?.fullOnce == false, request?.isConfirmed == true, store.remove() {
            forget()
        }
    }

    private func followRange(_ reading: ChargeReading) {
        guard let settings = record?.settings, let low = settings.resumeBelow else {
            held = nil
            if record?.isFilling == true { update { $0.isFilling = false } }
            return
        }
        if reading.percent < low {
            held = nil
            if record?.isFilling == false { update { $0.isFilling = true } }
        } else if reading.percent >= settings.limit, held == nil {
            held = settings.limit
            if record?.isFilling == true { update { $0.isFilling = false } }
        } else if record?.isFilling == false {
            // Down with the charge, so that what a burst of work took is not
            // topped up. Never up again, or it would follow a reading that
            // wavers between two values.
            held = min(held ?? settings.limit, reading.percent)
        }
    }

    private func watchHeat(_ reading: ChargeReading) {
        guard let heat = record?.settings?.heatLimit, reading.externalPower, !isCalibrating else {
            pause = nil
            return
        }
        if let pause {
            let isCool = reading.temperature.map { $0 <= heat - Self.coolingMargin } ?? true
            if isCool, hasPassed(Self.shortestPause, since: pause.since) { self.pause = nil }
        } else if let celsius = reading.temperature, celsius > heat, reading.isCharging {
            pause = Pause(percent: max(ChargeSettings.limits.lowerBound, reading.percent), since: now())
        }
    }

    /// What macOS should be holding now.
    private var wanted: Int? {
        guard let record else { return nil }
        var percent = record.settings?.limit ?? record.original
        if record.fullOnce { percent = 100 } else if let held { percent = min(percent, held) }
        if let pause { percent = min(percent, pause.percent) }
        return percent
    }

    private func register(_ reading: ChargeReading, insisting: Bool = false) throws {
        guard let wanted, wanted != request?.percent else { return }
        // While an earlier request is on its way, the present value says nothing.
        let isSettled = request?.isConfirmed ?? !insisting
        if isSettled, registered == wanted {
            request = Request(percent: wanted, at: now(), isConfirmed: true)
        } else {
            // Without an answer it may still go through, so it counts as asked:
            // forgetting it would leave a limit in force that nobody knows of.
            do { try limiter.write(wanted) } catch ChargeError.noAnswer {}
            request = Request(percent: wanted, at: now(), isConfirmed: false)
            trouble = nil
        }
        lowest = reading.percent
    }

    private func watchForCalibration(_ reading: ChargeReading) {
        guard reading.externalPower, let registered else {
            isCalibrating = false
            hasLooked = false
            lowest = nil
            return
        }
        let floor = min(lowest ?? reading.percent, reading.percent)
        lowest = floor
        if reading.percent <= registered {
            isCalibrating = false
            hasLooked = false
        }
        guard !isCalibrating, !isLooking, !hasLooked, record?.fullOnce == false, request?.isConfirmed == true,
              reading.percent >= registered + Self.clearRise, reading.percent >= floor + Self.clearRise,
              lastLook.map({ hasPassed(Self.lookInterval, since: $0) }) ?? true
        else { return }
        isLooking = true
        hasLooked = true
        lastLook = now()
        let wasAway = lastTick.map { hasPassed(Self.absence, since: $0) } ?? true
        watch.look(afterAbsence: wasAway) { [weak self] isOne in self?.finishLook(isOne) }
    }

    private func finishLook(_ isOne: Bool) {
        lock.withLock {
            isLooking = false
            // The cable may have come out, or everything been undone, meanwhile.
            guard isOne, lowest != nil, let settings = record?.settings, record?.hasYielded == false else { return }
            isCalibrating = true
            // It comes back down to the limit, not to where it was being held.
            if settings.resumeBelow != nil { held = settings.limit }
            update {
                $0.isFilling = false
                $0.lastCalibration = now()
            }
        }
    }

    // MARK: status

    private func describe(_ reading: ChargeReading?) -> ChargeStatus {
        ChargeStatus(settings: record?.settings, activity: activity(reading), registeredLimit: registered,
                     lastCalibration: record?.lastCalibration, problem: problem(reading))
    }

    private func activity(_ reading: ChargeReading?) -> ChargeStatus.Activity {
        guard let reading, reading.externalPower else { return .onBattery }
        if isCalibrating { return .calibrating }
        guard let record else { return .unlimited }
        // Somebody else's limit, or one that macOS did not take: only what it
        // reports counts.
        if record.hasYielded || trouble != nil { return approach(registered ?? 100, reading) }
        if pause != nil, reading.percent >= ChargeSettings.limits.lowerBound { return .pausedForHeat }
        if record.fullOnce { return .chargingToFullOnce }
        let limit = record.settings?.limit ?? record.original
        if held != nil, reading.percent < limit { return .holdingInRange }
        return approach(limit, reading)
    }

    private func approach(_ limit: Int, _ reading: ChargeReading) -> ChargeStatus.Activity {
        if limit >= 100 { return .unlimited }
        if reading.percent > limit { return .drainingToLimit }
        // Without a range macOS lets it sink a little before topping it up.
        let isResting = !reading.isCharging && reading.percent >= limit - Self.clearRise
        return reading.percent == limit || isResting ? .atLimit : .chargingToLimit
    }

    private func problem(_ reading: ChargeReading?) -> String? {
        if let silence { return silence }
        guard let record, let reading else { return nil }
        if record.hasYielded {
            return "System Settings or another program set the limit to \(registered ?? 100)%. "
                + "WattDrop leaves it alone until you set one here."
        }
        if let trouble { return trouble }
        if reading.isCharging, !isCalibrating, !record.fullOnce, request?.isConfirmed == true,
           let registered, let lowest,
           reading.percent >= registered + Self.clearRise, reading.percent >= lowest + Self.clearRise {
            return "macOS is charging past the limit of \(registered)%."
        }
        if record.settings?.heatLimit != nil, reading.temperature == nil {
            return "The battery's temperature cannot be read, so charging does not pause when it is hot."
        }
        return nil
    }

    // MARK: helpers

    /// A failure to save costs only where a range or a full charge had got to.
    private func update(_ edit: (inout ChargeRecord) -> Void) {
        guard var next = record else { return }
        edit(&next)
        record = next
        try? store.save(next)
    }

    private func forget() {
        record = nil
        request = nil
        held = nil
        pause = nil
        trouble = nil
        lowest = nil
        isCalibrating = false
        hasLooked = false
    }

    /// Also true when the clock was set back, so that nothing waits for a time
    /// that is not coming.
    private func hasPassed(_ seconds: TimeInterval, since date: Date) -> Bool {
        let elapsed = now().timeIntervalSince(date)
        return elapsed < 0 || elapsed >= seconds
    }
}
