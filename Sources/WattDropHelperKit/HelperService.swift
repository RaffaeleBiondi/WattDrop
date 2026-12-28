import Foundation
import WattDropKit

public protocol ChargeControlling: AnyObject {
    func apply(_ s: ChargeSettings) throws -> ChargeStatus
    func chargeToFullOnce(_ on: Bool) throws -> ChargeStatus
    func status() -> ChargeStatus
    func willSleep()
    func didWake()
    /// Leaves a limit in force that can stay if the helper never comes back.
    func willEnd()
    /// Puts back the limit there was before the helper.
    func restoreOriginal() -> Bool
}

public protocol PowerReporting: AnyObject {
    func report() throws -> PowerReport
    /// Can be called at any time, also when nothing is running.
    func stop()
}

/// The helper's side of the connection.
///
/// The fan, the charge, the lid and the measuring each have a serial queue. Only the fan
/// is in a hurry: macOS can take seconds to answer about its limit, and
/// `powermetrics` to end, and the fan must not be left alone for that long. When
/// nobody is asking for anything and the fan is Apple's, nothing here runs at all.
public final class HelperService: NSObject, NSXPCListenerDelegate {
    /// How long the measuring goes on after the last report anybody read.
    static let powerIdle: TimeInterval = 15
    /// A call to the SMC that never comes back would leave the fan held with
    /// nobody watching it. After this long without a pass the helper gives
    /// up on itself: launchd starts another, which gives the fan back first.
    static let longestSilence: TimeInterval = 20
    /// How long going to sleep waits for the queue.
    private static let sleepPatience: TimeInterval = 3
    /// Requests of one kind that may wait at the same time. The app never has
    /// more than a few.
    static let mostWaiting = 32

    private let queue: DispatchQueue
    /// Asking who may give orders goes to the directory service, which can be
    /// slow, and the fan must not wait for that. Serial, so that requests keep
    /// their order.
    private let doorQueue = DispatchQueue(label: HelperContract.label + ".door", qos: .userInitiated)
    private let chargeQueue = DispatchQueue(label: HelperContract.label + ".charge", qos: .userInitiated)
    private let lidQueue = DispatchQueue(label: HelperContract.label + ".lid", qos: .userInitiated)
    private let powerQueue = DispatchQueue(label: HelperContract.label + ".measuring", qos: .userInitiated)
    /// Nil until the SMC has said which fans there are. One of them may still be
    /// held from before, so this is asked again until it is known.
    private var fan: FanController?
    private let findFan: () -> FanController?
    private var search: DispatchSourceTimer?
    private let charge: ChargeControlling
    private let power: PowerReporting
    private let lid: LidController
    private let lidLease: TimeInterval
    private let admits: (uid_t) -> Bool
    private let lastResort: () -> Void
    private let hung: () -> Void
    private let tickEvery: TimeInterval
    private let longestSilence: TimeInterval

    private var ticking: DispatchSourceTimer?
    private var watchdog: Watchdog?
    private var powerStop: DispatchWorkItem?
    /// Lets the Mac sleep again unless the app asks anew before.
    private var lidEnd: DispatchWorkItem?
    private var isLidClosedToRequests = false
    private var sleep: SleepWatcher?
    private var needsSleepNotice = false
    private let lock = NSLock()
    private var waiting: [ObjectIdentifier: Int] = [:]

    /// `queue` is the fan's and has to be serial. `charge` and `power` have to be
    /// safe to call from any thread.
    ///
    /// `lastResort` gives the fan back by another way, without this queue, when
    /// the helper is about to end and the usual way has failed.
    ///
    /// `findFan` returns nil while the SMC does not answer, which is not the same
    /// as a Mac without a fan.
    public convenience init(queue: DispatchQueue, findFan: @escaping () -> FanController?, charge: ChargeControlling,
                            power: PowerReporting, lid: LidController, lastResort: @escaping () -> Void) {
        self.init(queue: queue, findFan: findFan, charge: charge, power: power, lid: lid, lastResort: lastResort,
                  admits: ClientCheck.admits, hung: { _exit(EX_TEMPFAIL) })
    }

    init(queue: DispatchQueue, findFan: @escaping () -> FanController?, charge: ChargeControlling, power: PowerReporting,
         lid: LidController, lidLease: TimeInterval = HelperContract.lidLease,
         lastResort: @escaping () -> Void = {}, admits: @escaping (uid_t) -> Bool, hung: @escaping () -> Void,
         tickEvery: TimeInterval = FanController.interval,
         longestSilence: TimeInterval = HelperService.longestSilence) {
        self.queue = queue
        self.findFan = findFan
        self.charge = charge
        self.power = power
        self.lid = lid
        self.lidLease = lidLease
        self.admits = admits
        self.lastResort = lastResort
        self.hung = hung
        self.tickEvery = tickEvery
        self.longestSilence = longestSilence
    }

    /// Gives the fan back, whatever an earlier helper left behind, and only then
    /// starts to listen.
    public func run(on listener: NSXPCListener) {
        queue.sync { look() }
        lidQueue.async { [self] in _ = releaseLid() }
        listener.delegate = self
        listener.resume()
    }

    private func look() {
        guard fan == nil else { return }
        watched {
            fan = findFan()
            fan?.start()
        }
        guard fan == nil else {
            search?.cancel()
            search = nil
            return
        }
        guard search == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + tickEvery, repeating: tickEvery, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.look() }
        search = timer
        timer.resume()
    }

    /// Without word of the Mac going to sleep the fan could stay held through
    /// it, so the fan is not taken then.
    public func watchSleep() {
        queue.sync {
            needsSleepNotice = true
            listenForSleep()
        }
    }

    private func listenForSleep() {
        guard needsSleepNotice, sleep == nil else { return }
        sleep = SleepWatcher(
            queue: DispatchQueue(label: HelperContract.label + ".sleep"),
            onSleep: { [weak self] in self?.willSleep() },
            onWake: { [weak self] in self?.didWake() })
    }

    /// For a signal to end. The charge limit stays: it is meant to outlive this
    /// process, and `willEnd` sees to it that it is the one that was chosen. False if
    /// the fan could not be confirmed back in time, or sleep turned on again.
    public func shutDown(within patience: TimeInterval = 3) -> Bool {
        let done = DispatchSemaphore(value: 0), stopped = DispatchSemaphore(value: 0)
        let settled = DispatchSemaphore(value: 0)
        chargeQueue.async { [self] in
            charge.willEnd()
            settled.signal()
        }
        powerQueue.async { [self] in
            power.stop()
            stopped.signal()
        }
        let lidDone = DispatchSemaphore(value: 0)
        var lidReleased = false
        lidQueue.async { [self] in
            isLidClosedToRequests = true
            lidReleased = releaseLid()
            lidDone.signal()
        }
        var returned = false
        queue.async { [self] in
            let deadline = Date().addingTimeInterval(patience * 0.8)
            // As before sleep: a renewal still on its way must not take the fan
            // again in the last instant.
            fan?.willSleep()
            returned = fan?.release() ?? false
            while fan != nil, !returned, Date() < deadline {
                usleep(100_000)
                returned = fan?.release() ?? false
            }
            done.signal()
        }
        let isReturned = done.wait(timeout: .now() + patience) == .success && returned
        if !isReturned { tryLastResort() }
        // launchd ends whatever is left of `powermetrics` along with the helper.
        _ = stopped.wait(timeout: .now() + 0.5)
        _ = settled.wait(timeout: .now() + patience)
        return lidDone.wait(timeout: .now() + patience) == .success && lidReleased && isReturned
    }

    /// Whatever kept the usual way from working may keep this one too, so it is
    /// not waited for long.
    private func tryLastResort() {
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async { [lastResort] in
            lastResort()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 0.7)
    }

    // MARK: - sleep

    func willSleep() {
        let done = DispatchGroup()
        queue.async(group: done) { [self] in watched { fan?.willSleep() } }
        powerQueue.async { [self] in stopPower() }
        chargeQueue.async(group: done) { [self] in charge.willSleep() }
        // The Mac waits for the answer, and goes to sleep without one in the end.
        _ = done.wait(timeout: .now() + Self.sleepPatience)
    }

    func didWake() {
        queue.async { [self] in fan?.didWake() }
        chargeQueue.async { [self] in charge.didWake() }
    }

    // MARK: - the timer

    /// Runs something that talks to the SMC. Any such call may never come back,
    /// also the very one that takes the fan or first gives it back.
    private func watched<T>(_ work: () throws -> T) rethrows -> T {
        watch()
        watchdog?.pat()
        defer { keepTicking() }
        return try work()
    }

    private func watch() {
        guard watchdog == nil else { return }
        watchdog = Watchdog(limit: longestSilence) { [weak self, hung] in
            self?.tryLastResort()
            hung()
        }
    }

    /// Runs the timer while the fan needs it, and only then.
    private func keepTicking() {
        guard let fan, fan.needsTicking else {
            ticking?.cancel()
            ticking = nil
            watchdog = nil
            return
        }
        watch()
        guard ticking == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + tickEvery, repeating: tickEvery, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            watched { self.fan?.tick() }
        }
        ticking = timer
        timer.resume()
    }

    private func stopPower() {
        powerStop?.cancel()
        powerStop = nil
        power.stop()
    }

    // MARK: - the lid

    private func releaseLid() -> Bool {
        lidEnd?.cancel()
        lidEnd = nil
        let isReleased = lid.release()
        // A Mac that cannot sleep is not to be left like that.
        if !isReleased { releaseLidLater() }
        return isReleased
    }

    private func releaseLidLater() {
        lidEnd?.cancel()
        let end = DispatchWorkItem { [weak self] in _ = self?.releaseLid() }
        lidEnd = end
        lidQueue.asyncAfter(deadline: .now() + lidLease, execute: end)
    }

    // MARK: - answering

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard admits(connection.effectiveUserIdentifier) else { return false }
        connection.exportedInterface = NSXPCInterface(with: WattDropHelperXPC.self)
        connection.exportedObject = Session(service: self, user: connection.effectiveUserIdentifier)
        connection.resume()
        return true
    }

    /// Runs `work` on its queue and turns whatever comes of it into a reply.
    fileprivate func answer<Answer: Encodable>(
        _ user: uid_t, on part: Part, given data: Data? = nil, _ reply: @escaping (Data?, String?) -> Void,
        _ work: @escaping (HelperService) throws -> Answer
    ) {
        // Both before anything is kept: a queue of large requests would fill the
        // memory of a program that runs as root.
        if let data, data.count > HelperContract.maximumMessage {
            return reply(nil, Refusal.tooLarge.errorDescription)
        }
        let queue = queue(for: part)
        guard enter(queue) else { return reply(nil, Refusal.tooMany.errorDescription) }
        doorQueue.async { [self] in
            // Asked again each time: with fast user switching, somebody else
            // may be at the screen since the connection was made.
            guard admits(user) else {
                leave(queue)
                return reply(nil, Refusal.notAtTheScreen.errorDescription)
            }
            queue.async { [self] in
                defer { leave(queue) }
                do {
                    reply(try JSONEncoder().encode(work(self)), nil)
                } catch {
                    reply(nil, error.localizedDescription)
                }
            }
        }
    }

    fileprivate enum Part { case fan, charge, power, lid }

    private func queue(for part: Part) -> DispatchQueue {
        switch part {
        case .fan: return queue
        case .charge: return chargeQueue
        case .power: return powerQueue
        case .lid: return lidQueue
        }
    }

    private func enter(_ queue: DispatchQueue) -> Bool {
        lock.withLock {
            let count = waiting[ObjectIdentifier(queue), default: 0]
            guard count < Self.mostWaiting else { return false }
            waiting[ObjectIdentifier(queue)] = count + 1
            return true
        }
    }

    private func leave(_ queue: DispatchQueue) {
        lock.withLock { waiting[ObjectIdentifier(queue), default: 1] -= 1 }
    }

    fileprivate func setFan(_ command: FanCommand) throws -> FanStatus {
        guard let fan else { throw FanError.unreadable }
        listenForSleep()
        guard command == .automatic || !needsSleepNotice || sleep != nil else { throw FanError.noSleepNotice }
        return try watched { try fan.apply(command) }
    }

    fileprivate func fanStatus() throws -> FanStatus {
        guard let fan else { throw FanError.unreadable }
        return try watched { try fan.status() }
    }
    fileprivate func setCharge(_ settings: ChargeSettings) throws -> ChargeStatus { try charge.apply(settings) }
    fileprivate func chargeToFullOnce(_ on: Bool) throws -> ChargeStatus { try charge.chargeToFullOnce(on) }
    fileprivate func chargeStatus() -> ChargeStatus { charge.status() }

    fileprivate func setLid(_ staysAwake: Bool) throws -> LidStatus {
        guard staysAwake else {
            guard releaseLid() else { throw LidError.refused }
            return LidStatus(isHeld: false)
        }
        guard !isLidClosedToRequests else { throw LidError.ending }
        // Before the attempt, so that one that fails halfway is undone as well.
        releaseLidLater()
        return try lid.hold()
    }

    fileprivate func powerReport() throws -> PowerReport {
        powerStop?.cancel()
        let stop = DispatchWorkItem { [weak self] in self?.stopPower() }
        powerStop = stop
        powerQueue.asyncAfter(deadline: .now() + Self.powerIdle, execute: stop)
        return try power.report()
    }

    fileprivate func prepareForRemoval(_ user: uid_t, _ reply: @escaping (Bool) -> Void) {
        guard enter(queue) else { return reply(false) }
        doorQueue.async { [self] in
            guard admits(user) else {
                leave(queue)
                return reply(false)
            }
            queue.async { [self] in
                defer { leave(queue) }
                let fanReturned = watched { fan?.release() ?? false }
                powerQueue.async { [self] in stopPower() }
                // Not short-circuited: one failing is no reason to skip the other.
                chargeQueue.async { [self] in
                    let limitRestored = charge.restoreOriginal()
                    lidQueue.async { [self] in
                        let lidReleased = releaseLid()
                        reply(fanReturned && limitRestored && lidReleased)
                    }
                }
            }
        }
    }
}

enum Refusal: LocalizedError {
    case tooLarge, tooMany, notUnderstood, notAtTheScreen

    var errorDescription: String? {
        switch self {
        case .tooLarge: return "The request is too large."
        case .tooMany: return "The helper is still busy with earlier requests."
        case .notUnderstood: return "The request makes no sense."
        case .notAtTheScreen: return "Only an administrator at the screen can control this Mac's hardware."
        }
    }
}

/// One connection. Checks what arrives before anything else sees it.
private final class Session: NSObject, WattDropHelperXPC {
    private let service: HelperService
    private let user: uid_t

    init(service: HelperService, user: uid_t) {
        self.service = service
        self.user = user
    }

    func version(reply: @escaping (Int) -> Void) { reply(HelperContract.version) }

    func setFan(_ command: Data, reply: @escaping (Data?, String?) -> Void) {
        service.answer(user, on: .fan, given: command, reply) { try $0.setFan(Self.decode(command)) }
    }

    func fanStatus(reply: @escaping (Data?, String?) -> Void) {
        service.answer(user, on: .fan, reply) { try $0.fanStatus() }
    }

    func setCharge(_ settings: Data, reply: @escaping (Data?, String?) -> Void) {
        service.answer(user, on: .charge, given: settings, reply) { try $0.setCharge(Self.decode(settings)) }
    }

    func chargeToFullOnce(_ on: Bool, reply: @escaping (Data?, String?) -> Void) {
        service.answer(user, on: .charge, reply) { try $0.chargeToFullOnce(on) }
    }

    func chargeStatus(reply: @escaping (Data?, String?) -> Void) {
        service.answer(user, on: .charge, reply) { $0.chargeStatus() }
    }

    func powerReport(reply: @escaping (Data?, String?) -> Void) {
        service.answer(user, on: .power, reply) { try $0.powerReport() }
    }

    func setLid(_ staysAwake: Bool, reply: @escaping (Data?, String?) -> Void) {
        service.answer(user, on: .lid, reply) { try $0.setLid(staysAwake) }
    }

    func prepareForRemoval(reply: @escaping (Bool) -> Void) {
        service.prepareForRemoval(user, reply)
    }

    private static func decode<Request: Decodable>(_ data: Data) throws -> Request {
        do { return try JSONDecoder().decode(Request.self, from: data) } catch { throw Refusal.notUnderstood }
    }
}

/// Notices from outside the queue that the queue has stopped moving.
private final class Watchdog {
    private let lock = NSLock()
    private let timer: DispatchSourceTimer
    /// Only runs while the Mac is awake, so a night's sleep is not a silence.
    private var last = ProcessInfo.processInfo.systemUptime

    init(limit: TimeInterval, hung: @escaping () -> Void) {
        timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now() + limit / 4, repeating: limit / 4, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let self, silence > limit else { return }
            hung()
        }
        timer.resume()
    }

    deinit { timer.cancel() }

    private var silence: TimeInterval {
        lock.withLock { ProcessInfo.processInfo.systemUptime - last }
    }

    func pat() {
        lock.withLock { last = ProcessInfo.processInfo.systemUptime }
    }
}
