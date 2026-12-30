import WattDropKit
import XCTest
@testable import WattDropHelperKit

/// The app's side and the helper's side over a real XPC connection, inside one
/// process and with nothing real behind them.
final class HelperServiceTests: XCTestCase {
    private final class FakeCharge: ChargeControlling {
        var applied: [ChargeSettings] = []
        var delay: TimeInterval = 0
        var restores = true
        var slept = 0, woke = 0, ended = 0

        func apply(_ s: ChargeSettings) throws -> ChargeStatus {
            Thread.sleep(forTimeInterval: delay)
            applied.append(s)
            return status()
        }
        func chargeToFullOnce(_ on: Bool) throws -> ChargeStatus { throw FanError.unreadable }
        func status() -> ChargeStatus { ChargeStatus(settings: applied.last, activity: .atLimit) }
        func willSleep() { slept += 1 }
        func didWake() { woke += 1 }
        func willEnd() { ended += 1 }
        func restoreOriginal() -> Bool { restores }
    }

    private final class FakePower: PowerReporting {
        var stopped = 0
        var delay: TimeInterval = 0
        func report() throws -> PowerReport {
            Thread.sleep(forTimeInterval: delay)
            return PowerReport(cpu: 12.5)
        }
        func stop() {
            Thread.sleep(forTimeInterval: delay)
            stopped += 1
        }
    }

    private let mac = FakeFans(rpm: 2500)
    private let charge = FakeCharge()
    private let power = FakePower()
    private let sleep = FakeSleepSwitch()
    private let mark = FakeLidMark()
    private let queue = DispatchQueue(label: "test")
    private var listener: NSXPCListener!
    private var service: HelperService!
    private var link: HelperLink!
    private let lock = NSLock()
    private var admitted = true
    private var lastResorts = 0

    private func start(hung: @escaping () -> Void = {}, tickEvery: TimeInterval = 2, longestSilence: TimeInterval = 20,
                       lidLease: TimeInterval = 60, writer: FanWriting? = nil, findable: @escaping () -> Bool = { true }) {
        let fan = FanController(fans: [Fan(index: 0, limits: FanLimits(minimum: 2317, maximum: 6550)!)],
                                sensors: mac, writer: writer ?? mac, wait: mac.wait)
        service = HelperService(queue: queue, findFan: { findable() ? fan : nil }, charge: charge, power: power,
                                lid: LidController(sleep: sleep, mark: mark), lidLease: lidLease,
                                lastResort: { [unowned self] in lock.withLock { lastResorts += 1 } },
                                admits: { [unowned self] _ in lock.withLock { admitted } },
                                hung: hung, tickEvery: tickEvery, longestSilence: longestSilence)
        listener = NSXPCListener.anonymous()
        service.run(on: listener)
        let endpoint = listener.endpoint
        link = HelperLink { NSXPCConnection(listenerEndpoint: endpoint) }
    }

    override func tearDown() {
        link?.reset()
        listener?.invalidate()
    }

    private func setFan(_ command: FanCommand) async throws -> FanStatus {
        let data = try JSONEncoder().encode(command)
        return try await link.ask(within: 5) { $0.setFan(data, reply: $1) }
    }

    private func assertFails<T>(_ expected: HelperLink.Failure, _ work: () async throws -> T,
                                line: UInt = #line) async {
        do {
            _ = try await work()
            XCTFail("should have failed", line: line)
        } catch {
            XCTAssertEqual(error as? HelperLink.Failure, expected, line: line)
        }
    }

    // MARK: what goes through

    func testARoundTripOfEverything() async throws {
        start()
        let version: Int = try await link.send(within: 5) { helper, finish in helper.version { finish(.success($0)) } }
        XCTAssertEqual(version, HelperContract.version)
        let fan = try await setFan(.fixed(rpm: 4000))
        XCTAssertEqual(fan.target, 4000)
        let settings = ChargeSettings(limit: 75, resumeBelow: 70)!
        let data = try JSONEncoder().encode(settings)
        let status: ChargeStatus = try await link.ask(within: 5) { $0.setCharge(data, reply: $1) }
        XCTAssertEqual(status.settings, settings)
        let report: PowerReport = try await link.ask(within: 5) { $0.powerReport(reply: $1) }
        XCTAssertEqual(report.cpu, 12.5)
        await assertFails(.refused(FanError.unreadable.errorDescription!)) {
            try await self.link.ask(ChargeStatus.self, within: 5) { $0.chargeToFullOnce(true, reply: $1) }
        }
    }

    func testAFanLeftBehindIsGivenBackBeforeAnyoneCanAsk() {
        mac.modes = [1]
        start()
        XCTAssertEqual(mac.modes, [0])
    }

    // MARK: what does not

    func testNonsenseAndOversizedRequestsAreRefused() async {
        start()
        let falling = #"{"curve":{"_0":{"points":[{"celsius":60,"rpm":4000},{"celsius":80,"rpm":3000}]}}}"#
        for bad in ["", "null", "{", #"{"key":"F0md"}"#, falling] {
            await assertFails(.refused(Refusal.notUnderstood.errorDescription!)) {
                try await self.link.ask(FanStatus.self, within: 5) { $0.setFan(Data(bad.utf8), reply: $1) }
            }
        }
        await assertFails(.refused(Refusal.tooLarge.errorDescription!)) {
            let huge = Data(repeating: 0x20, count: HelperContract.maximumMessage + 1)
            return try await self.link.ask(ChargeStatus.self, within: 5) { $0.setCharge(huge, reply: $1) }
        }
        queue.sync {}
        XCTAssertTrue(mac.writes.isEmpty && charge.applied.isEmpty)
    }

    func testAStrangerGetsNoConnection() async {
        admitted = false
        start()
        await assertFails(.unreachable) { try await self.setFan(.fixed(rpm: 4000)) }
        XCTAssertTrue(mac.writes.isEmpty)
    }

    /// Fast user switching: connected first, and no longer at the screen.
    func testLeavingTheScreenEndsTheRightToAsk() async throws {
        start()
        _ = try await setFan(.fixed(rpm: 4000))
        lock.withLock { admitted = false }
        await assertFails(.refused(Refusal.notAtTheScreen.errorDescription!)) { try await self.setFan(.fixed(rpm: 5000)) }
        let removed: Bool = try await link.send(within: 5) { helper, finish in
            helper.prepareForRemoval { finish(.success($0)) }
        }
        XCTAssertFalse(removed)
    }

    func testWhoIsAdmitted() {
        XCTAssertTrue(ClientCheck.admits(501, console: 501, isAdmin: { $0 == 501 }))
        XCTAssertFalse(ClientCheck.admits(501, console: 501, isAdmin: { _ in false }), "not an administrator")
        XCTAssertFalse(ClientCheck.admits(502, console: 501, isAdmin: { _ in true }), "not at the screen")
        XCTAssertFalse(ClientCheck.admits(501, console: nil, isAdmin: { _ in true }), "nobody at the screen")
    }

    func testRootIsAnAdministratorAndNobodyIsNot() {
        XCTAssertTrue(AdminGroup.contains(0))
        XCTAssertFalse(AdminGroup.contains(uid_t(bitPattern: -2)))
    }

    // MARK: every call ends

    func testABusyHelperTimesOutAndTheLateReplyIsHarmless() async throws {
        start()
        charge.delay = 0.6
        let data = try JSONEncoder().encode(ChargeSettings(limit: 75)!)
        await assertFails(.timedOut) {
            try await self.link.ask(ChargeStatus.self, within: 0.2) { $0.setCharge(data, reply: $1) }
        }
        _ = try await setFan(.fixed(rpm: 4000))
    }

    func testNobodyThere() async {
        let nowhere = HelperLink { NSXPCConnection(machServiceName: "io.github.raffaelebiondi.wattdrop.absent") }
        await assertFails(.unreachable) {
            try await nowhere.ask(FanStatus.self, within: 5) { $0.fanStatus(reply: $1) }
        }
    }

    func testAConnectionThatBreaksIsReplaced() async throws {
        start()
        _ = try await setFan(.fixed(rpm: 4000))
        link.reset()
        let status = try await setFan(.fixed(rpm: 4000))
        XCTAssertEqual(status.command, .fixed(rpm: 4000))
    }

    // MARK: the timer, sleep and the end

    func testTheTimerWatchesTheFanOnlyWhileItIsHeld() async throws {
        start(tickEvery: 0.05)
        _ = try await setFan(.fixed(rpm: 3000))
        queue.sync { mac.temperature = 95 }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(queue.sync { mac.targets }, [6550], "noticed without being asked")
        _ = try await setFan(.automatic)
        queue.sync { mac.modes = [1] }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(queue.sync { mac.modes }, [1], "nothing runs any more")
    }

    func testAHelperThatHangsWhileHoldingTheFanGivesUp() async throws {
        let gaveUp = expectation(description: "gave up")
        gaveUp.assertForOverFulfill = false
        start(hung: { gaveUp.fulfill() }, tickEvery: 0.05, longestSilence: 0.4)
        _ = try await setFan(.fixed(rpm: 3000))
        queue.async { Thread.sleep(forTimeInterval: 1.2) }
        await fulfillment(of: [gaveUp], timeout: 3)
    }

    /// Accepts the mode, and then never comes back.
    private final class HangingWriter: FanWriting {
        let mac: FakeFans, gate = DispatchSemaphore(value: 0)
        init(_ mac: FakeFans) { self.mac = mac }
        func setManual(_ manual: Bool, fan: Int) -> Bool { mac.setManual(manual, fan: fan) }
        func setTarget(_ rpm: Double, fan: Int) -> Bool { gate.wait(); return false }
    }

    func testAHangWhileTakingTheFanIsNoticed() async throws {
        let gaveUp = expectation(description: "gave up")
        gaveUp.assertForOverFulfill = false
        let writer = HangingWriter(mac)
        start(hung: { gaveUp.fulfill() }, tickEvery: 0.05, longestSilence: 0.4, writer: writer)
        let asked = Task { try? await setFan(.fixed(rpm: 3000)) }
        await fulfillment(of: [gaveUp], timeout: 3)
        XCTAssertEqual(mac.modes, [1], "it was held")
        XCTAssertGreaterThan(lock.withLock { lastResorts }, 0)
        for _ in 0..<10 { writer.gate.signal() }
        _ = await asked.value
    }

    /// The SMC may be what ended the last helper, and still be silent.
    func testAFanThatIsFoundLateIsStillGivenBack() async throws {
        mac.modes = [1]
        var answers = false
        start(tickEvery: 0.05, findable: { [unowned self] in lock.withLock { answers } })
        XCTAssertEqual(mac.modes, [1])
        await assertFails(.refused(FanError.unreadable.localizedDescription)) { try await setFan(.fixed(rpm: 3000)) }
        XCTAssertFalse(service.shutDown(within: 0.3), "nobody knows whose the fan is")
        lock.withLock { answers = true }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(queue.sync { mac.modes }, [0])
        _ = try await setFan(.automatic)
    }

    func testABusyButLivingHelperDoesNotGiveUp() async throws {
        let gaveUp = expectation(description: "gave up")
        gaveUp.isInverted = true
        start(hung: { gaveUp.fulfill() }, tickEvery: 0.05, longestSilence: 0.8)
        _ = try await setFan(.fixed(rpm: 3000))
        await fulfillment(of: [gaveUp], timeout: 1.5)
    }

    func testSleepGivesTheFanBackBeforeReturning() async throws {
        start()
        _ = try await setFan(.fixed(rpm: 4000))
        service.willSleep()
        XCTAssertEqual(mac.modes, [0])
        XCTAssertEqual(charge.slept, 1)
        service.didWake()
        _ = try await setFan(.fixed(rpm: 4000))
        XCTAssertEqual(mac.modes, [1])
        XCTAssertEqual(charge.woke, 1)
    }

    func testEndingGivesTheFanBackAndNothingTakesItAgain() async throws {
        start()
        _ = try await setFan(.fixed(rpm: 4000))
        XCTAssertTrue(service.shutDown())
        XCTAssertEqual(charge.ended, 1)
        XCTAssertEqual(mac.modes, [0])
        XCTAssertGreaterThan(power.stopped, 0)
        _ = try await setFan(.fixed(rpm: 4000))
        XCTAssertEqual(mac.modes, [0])
    }

    func testEndingDoesNotWaitForEver() async throws {
        start()
        _ = try await setFan(.fixed(rpm: 4000))
        mac.ignoresModes = true
        XCTAssertFalse(service.shutDown(within: 0.5))
        XCTAssertEqual(lock.withLock { lastResorts }, 1)
    }

    /// `powermetrics` can take its time to end, and the fan does not wait for it.
    func testSlowMeasuringHoldsUpNeitherSleepNorTheEnd() async throws {
        start()
        _ = try await setFan(.fixed(rpm: 4000))
        power.delay = 1.5
        let begun = Date()
        service.willSleep()
        XCTAssertEqual(queue.sync { mac.modes }, [0])
        service.didWake()
        _ = try await setFan(.fixed(rpm: 4000))
        XCTAssertTrue(service.shutDown(within: 1))
        XCTAssertEqual(queue.sync { mac.modes }, [0])
        XCTAssertLessThan(Date().timeIntervalSince(begun), 1.4)
        XCTAssertEqual(lock.withLock { lastResorts }, 0)
        try await Task.sleep(for: .seconds(3))      // it still uses this test's fakes
    }

    // MARK: the lid

    private func setLid(_ staysAwake: Bool) async throws -> LidStatus {
        try await link.ask(within: 5) { $0.setLid(staysAwake, reply: $1) }
    }

    func testTheLidIsHeldAndLetGo() async throws {
        start()
        let held = try await setLid(true)
        XCTAssertTrue(held.isHeld && sleep.isOff && mark.isSet)
        let after = try await setLid(false)
        XCTAssertFalse(after.isHeld || sleep.isOff || mark.isSet)
    }

    /// The app crashed, or hangs: the Mac must be able to sleep again.
    func testTheLidIsLetGoWhenNobodyRenews() async throws {
        start(lidLease: 0.5)
        for _ in 0..<4 {
            _ = try await setLid(true)
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertTrue(sleep.isOff, "renewed in time")
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertFalse(sleep.isOff || mark.isSet)
    }

    func testSleepLeftOffByAnEarlierHelperIsTurnedOn() async throws {
        sleep.isOff = true
        try mark.set()
        start()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(sleep.isOff || mark.isSet)
    }

    func testAReleaseThatFailsIsTriedAgain() async throws {
        start(lidLease: 0.2)
        _ = try await setLid(true)
        sleep.obeys = false
        await assertFails(.refused(LidError.refused.errorDescription!)) { try await self.setLid(false) }
        XCTAssertTrue(sleep.isOff && mark.isSet)
        sleep.obeys = true
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertFalse(sleep.isOff || mark.isSet)
    }

    func testEndingAndRemovalLetTheLidGo() async throws {
        start()
        _ = try await setLid(true)
        let isRestored: Bool = try await link.send(within: 5) { helper, finish in
            helper.prepareForRemoval { finish(.success($0)) }
        }
        XCTAssertTrue(isRestored)
        XCTAssertFalse(sleep.isOff)
        _ = try await setLid(true)
        XCTAssertTrue(service.shutDown())
        XCTAssertFalse(sleep.isOff)
        await assertFails(.refused(LidError.ending.errorDescription!)) { try await self.setLid(true) }
        XCTAssertFalse(sleep.isOff, "a late renewal takes nothing")
    }

    func testAnEndThatLeavesSleepOffAsksForAnotherHelper() async throws {
        start()
        _ = try await setLid(true)
        sleep.obeys = false
        XCTAssertFalse(service.shutDown(within: 0.5))
        XCTAssertTrue(mark.isSet, "for the next one")
    }

    func testAFloodOfRequestsIsTurnedAway() async throws {
        start()
        queue.suspend()
        let answers = DispatchQueue(label: "answers")
        var refused = 0
        let turnedAway = expectation(description: "refused")
        turnedAway.expectedFulfillmentCount = 8
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: WattDropHelperXPC.self)
        connection.resume()
        let helper = try XCTUnwrap(connection.remoteObjectProxy as? WattDropHelperXPC)
        for _ in 0..<HelperService.mostWaiting + 8 {
            helper.fanStatus { _, problem in
                answers.sync {
                    guard problem == Refusal.tooMany.errorDescription else { return }
                    refused += 1
                    turnedAway.fulfill()
                }
            }
        }
        await fulfillment(of: [turnedAway], timeout: 5)
        queue.resume()
        XCTAssertEqual(answers.sync { refused }, 8)
        _ = try await setFan(.fixed(rpm: 4000))
        connection.invalidate()
    }

    func testRemovalPutsBothBackAndSaysWhetherItDid() async throws {
        start()
        _ = try await setFan(.fixed(rpm: 4000))
        func prepare() async throws -> Bool {
            try await link.send(within: 5) { helper, finish in helper.prepareForRemoval { finish(.success($0)) } }
        }
        let first = try await prepare()
        XCTAssertTrue(first)
        XCTAssertEqual(mac.modes, [0])
        charge.restores = false
        let second = try await prepare()
        XCTAssertFalse(second)
    }
}
