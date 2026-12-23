import WattDropKit
import XCTest
@testable import WattDropHelperKit

/// A Mac with fans, as far as the controller can tell.
final class FakeFans: FanSensing, FanWriting {
    enum Write: Equatable {
        case mode(Int, Bool), target(Int, Double)
    }

    var clock: TimeInterval = 1000
    var temperature: Double? = 60
    var modes: [Int?]
    var rpms: [Double?]
    var targets: [Double?]
    var writes: [Write] = []
    /// What the SMC does with writes.
    var refusesModes = false
    var refusesTargets = false
    /// Accepts mode changes without making them.
    var ignoresModes = false
    /// What the mode reads once the fan is given back.
    var applesMode = 0
    /// How long a new mode takes to be read, and the ones on their way.
    var lag: TimeInterval = 0
    private var waited: TimeInterval = 0
    private var coming: [(at: TimeInterval, fan: Int, mode: Int)] = []

    func wait(_ time: TimeInterval) {
        waited += time
        for change in coming where change.at <= waited { modes[change.fan] = change.mode }
        coming.removeAll { $0.at <= waited }
    }

    init(fans: Int = 1, rpm: Double = 3000) {
        modes = Array(repeating: 0, count: fans)
        rpms = Array(repeating: rpm, count: fans)
        targets = Array(repeating: rpm, count: fans)
    }

    func hottest() -> Double? { temperature }
    func rpm(fan: Int) -> Double? { rpms[fan] }
    func target(fan: Int) -> Double? { targets[fan] }
    func mode(fan: Int) -> Int? { modes[fan] }

    func setManual(_ manual: Bool, fan: Int) -> Bool {
        writes.append(.mode(fan, manual))
        guard !refusesModes else { return false }
        guard !ignoresModes else { return true }
        coming.append((waited + lag, fan, manual ? 1 : applesMode))
        if lag == 0 { wait(0) }
        return true
    }

    func setTarget(_ rpm: Double, fan: Int) -> Bool {
        writes.append(.target(fan, rpm))
        guard !refusesTargets else { return false }
        targets[fan] = rpm
        rpms[fan] = rpm
        return true
    }

    /// Speeds written, in order.
    var speeds: [Double] {
        writes.compactMap { if case .target(_, let rpm) = $0 { return rpm } else { return nil } }
    }
}

final class FanControllerTests: XCTestCase {
    private let limits = FanLimits(minimum: 2317, maximum: 6550)!

    private func make(_ mac: FakeFans, limits: [FanLimits]? = nil) -> FanController {
        let all = limits ?? Array(repeating: self.limits, count: mac.modes.count)
        return FanController(fans: all.enumerated().map { Fan(index: $0.offset, limits: $0.element) },
                             sensors: mac, writer: mac, now: { mac.clock }, wait: mac.wait)
    }

    /// Ticks as the helper would, with the app renewing the command.
    private func run(_ fan: FanController, _ mac: FakeFans, renewing command: FanCommand? = nil,
                     seconds: Double, at temperature: ((Double) -> Double)? = nil) throws {
        for i in 1...Int(seconds / FanController.interval) {
            mac.clock += FanController.interval
            if let temperature { mac.temperature = temperature(Double(i) * FanController.interval) }
            if let command { _ = try fan.apply(command) }
            fan.tick()
        }
    }

    // MARK: fixed speed

    func testAFixedSpeedIsTakenAndHeld() throws {
        let mac = FakeFans(rpm: 2500), fan = make(mac)
        let status = try fan.apply(.fixed(rpm: 4000))
        XCTAssertEqual(mac.writes, [.mode(0, true), .target(0, 4000)])
        XCTAssertEqual(status.command, .fixed(rpm: 4000))
        XCTAssertEqual(status.target, 4000)
        XCTAssertNil(status.note)
        try run(fan, mac, renewing: .fixed(rpm: 4000), seconds: 60)
        XCTAssertEqual(mac.writes.count, 2, "nothing is written while nothing changes")
    }

    func testSpeedsAreKeptWithinTheFansLimits() throws {
        for (asked, given) in [(-5, 2317), (0, 2317), (1e300, 6550), (Double.nan, 6550)] as [(Double, Double)] {
            let mac = FakeFans(rpm: 2317), fan = make(mac)
            _ = try fan.apply(.fixed(rpm: asked))
            XCTAssertEqual(mac.speeds.last, given)
        }
    }

    // MARK: taking over

    /// The switch itself must not slow the fan of a hot Mac down.
    func testTakingOverStartsFromWhatTheFanIsDoing() throws {
        let mac = FakeFans(rpm: 5800), fan = make(mac)
        mac.temperature = 80
        _ = try fan.apply(.fixed(rpm: 3000))
        XCTAssertEqual(mac.speeds, [5800])
        try run(fan, mac, renewing: .fixed(rpm: 3000), seconds: 4)
        XCTAssertGreaterThan(mac.speeds.last!, 4500, "no sudden drop")
        try run(fan, mac, renewing: .fixed(rpm: 3000), seconds: 20)
        XCTAssertEqual(mac.speeds.last, 3000)
        XCTAssertEqual(mac.speeds, mac.speeds.sorted(by: >))
    }

    /// Apple may just have asked for more than the fan has reached.
    func testTakingOverRespectsWhereAppleWasGoing() throws {
        let mac = FakeFans(rpm: 3000), fan = make(mac)
        mac.targets = [5500]
        _ = try fan.apply(.fixed(rpm: 2500))
        XCTAssertEqual(mac.speeds, [5500])
    }

    /// The tachometer reads a few turns over the maximum at full speed.
    func testAReadingAboveTheMaximumIsNotWritten() throws {
        let mac = FakeFans(rpm: 6553), fan = make(mac)
        _ = try fan.apply(.fixed(rpm: 2500))
        XCTAssertEqual(mac.speeds, [6550])
    }

    func testAStoppedFanStartsAtItsMinimum() throws {
        let mac = FakeFans(rpm: 0), fan = make(mac)
        _ = try fan.apply(.fixed(rpm: 100))
        XCTAssertEqual(mac.speeds, [2317])
    }

    func testTheFanIsNotTakenWithoutKnowingWhatItDoes() throws {
        let mac = FakeFans(), fan = make(mac)
        mac.targets = [nil]
        XCTAssertEqual(try fan.apply(.fixed(rpm: 3000)).note, .sensorsUnreadable)
        XCTAssertEqual(mac.writes, [])
        XCTAssertFalse(fan.needsTicking)
    }

    // MARK: safety

    func testNeverBelowTheSafetyFloor() throws {
        let mac = FakeFans(rpm: 2317), fan = make(mac)
        let command = FanCommand.fixed(rpm: 2317)
        _ = try fan.apply(command)
        for celsius in stride(from: 70.0, through: 110, by: 0.5) {
            mac.temperature = celsius
            mac.clock += 2
            _ = try fan.apply(command)
            fan.tick()
            let floor = FanSafety.floor(at: celsius, limits: limits) ?? 0
            XCTAssertGreaterThanOrEqual(mac.targets[0]!, floor, "\(celsius)")
            XCTAssertEqual(try fan.status().note, floor > 2317 ? .protecting : nil, "\(celsius)")
        }
    }

    func testAQuietCurveIsLiftedToTheFloorToo() throws {
        let mac = FakeFans(rpm: 2317), fan = make(mac)
        let lazy = FanCurve([.init(celsius: 50, rpm: 2317), .init(celsius: 100, rpm: 2400)])!
        mac.temperature = 90
        let status = try fan.apply(.curve(lazy))
        XCTAssertEqual(status.target!, FanSafety.floor(at: 90, limits: limits)!, accuracy: 0.001)
        XCTAssertEqual(status.note, .protecting)
    }

    /// Full speed is left only once the chip is clearly cooler, not at 94.9.
    func testAfterFiveSecondsTooHotItStaysAtFullSpeed() throws {
        let mac = FakeFans(rpm: 3000), fan = make(mac)
        let command = FanCommand.fixed(rpm: 3000)
        mac.temperature = 95
        _ = try fan.apply(command)
        try run(fan, mac, renewing: command, seconds: 8)
        XCTAssertEqual(mac.targets, [6550])
        try run(fan, mac, renewing: command, seconds: 20) { _ in 93 }
        XCTAssertEqual(mac.targets, [6550])
        XCTAssertEqual(try fan.status().note, .protecting)
        try run(fan, mac, renewing: command, seconds: 30) { _ in 70 }
        XCTAssertEqual(mac.targets, [3000])
    }

    func testABriefPeakDoesNotLatch() throws {
        let mac = FakeFans(rpm: 3000), fan = make(mac)
        let command = FanCommand.fixed(rpm: 3000)
        mac.temperature = 95
        _ = try fan.apply(command)
        try run(fan, mac, renewing: command, seconds: 2)
        try run(fan, mac, renewing: command, seconds: 30) { _ in 93 }
        XCTAssertEqual(mac.targets[0]!, FanSafety.floor(at: 93, limits: limits)!, accuracy: 0.001)
    }

    // MARK: curve

    private let curve = FanCurve([.init(celsius: 60, rpm: 3000), .init(celsius: 80, rpm: 5000)])!

    func testTheCurveSpeedsUpAtOnce() throws {
        let mac = FakeFans(rpm: 3000), fan = make(mac)
        _ = try fan.apply(.curve(curve))
        mac.temperature = 80
        mac.clock += 2
        fan.tick()
        XCTAssertEqual(mac.targets, [5000])
    }

    func testTheCurveSlowsDownGraduallyAndWithADelay() throws {
        let mac = FakeFans(rpm: 5000), fan = make(mac)
        mac.temperature = 80
        _ = try fan.apply(.curve(curve))
        try run(fan, mac, renewing: .curve(curve), seconds: 20) { _ in 77.5 }
        XCTAssertEqual(mac.targets, [5000], "within the hysteresis nothing moves")
        try run(fan, mac, renewing: .curve(curve), seconds: 2) { _ in 62 }
        XCTAssertGreaterThan(mac.targets[0]!, 4000, "gradual")
        try run(fan, mac, renewing: .curve(curve), seconds: 30) { _ in 62 }
        XCTAssertEqual(mac.targets[0]!, 3500, accuracy: 0.001, "read three degrees above, on the way down")
    }

    /// A temperature that swings by a couple of degrees must not be heard.
    func testTheCurveDoesNotHunt() throws {
        let mac = FakeFans(rpm: 4000), fan = make(mac)
        mac.temperature = 71
        _ = try fan.apply(.curve(curve))
        try run(fan, mac, renewing: .curve(curve), seconds: 10) { _ in 71 }
        let before = mac.writes.count
        try run(fan, mac, renewing: .curve(curve), seconds: 120) { 70 + sin($0) }
        XCTAssertEqual(mac.writes.count, before)
    }

    func testBelowTheCurveTheFanIsApples() throws {
        let mac = FakeFans(rpm: 2500), fan = make(mac)
        mac.temperature = 50
        let status = try fan.apply(.curve(curve))
        XCTAssertEqual(mac.writes, [])
        XCTAssertEqual(status.note, .belowCurve)
        XCTAssertEqual(status.command, .curve(curve), "still in force, waiting")
        XCTAssertTrue(fan.needsTicking)

        try run(fan, mac, renewing: .curve(curve), seconds: 2) { _ in 61 }
        XCTAssertEqual(mac.modes, [1])
        XCTAssertNil(try fan.status().note)

        // Given back only once clearly below, or it would change hands all day.
        try run(fan, mac, renewing: .curve(curve), seconds: 10) { _ in 58 }
        XCTAssertEqual(mac.modes, [1])
        try run(fan, mac, renewing: .curve(curve), seconds: 2) { _ in 56 }
        XCTAssertEqual(mac.modes, [0])
        XCTAssertEqual(try fan.status().note, .belowCurve)
    }

    // MARK: giving it back

    func testAutomaticGivesItBack() throws {
        let mac = FakeFans(), fan = make(mac)
        _ = try fan.apply(.fixed(rpm: 4000))
        let status = try fan.apply(.automatic)
        XCTAssertEqual(mac.modes, [0])
        XCTAssertEqual(status.command, .automatic)
        XCTAssertFalse(fan.needsTicking)
    }

    func testAnUnrenewedCommandRunsOut() throws {
        let mac = FakeFans(), fan = make(mac)
        _ = try fan.apply(.fixed(rpm: 4000))
        try run(fan, mac, seconds: HelperContract.lease - 2)
        XCTAssertEqual(mac.modes, [1])
        try run(fan, mac, seconds: 2)
        XCTAssertEqual(mac.modes, [0])
        XCTAssertEqual(try fan.status().command, .automatic)
        XCTAssertFalse(fan.needsTicking)
    }

    func testStartingGivesBackWhatACrashLeft() {
        let mac = FakeFans(), fan = make(mac)
        mac.modes = [1]
        fan.start()
        XCTAssertEqual(mac.modes, [0])
        XCTAssertFalse(fan.needsTicking)
    }

    func testStartingWritesNothingIfTheFanIsApples() {
        let mac = FakeFans(), fan = make(mac)
        fan.start()
        XCTAssertEqual(mac.writes, [])
    }

    func testAGiveBackThatFailsIsTriedUntilItWorks() throws {
        let mac = FakeFans(), fan = make(mac)
        _ = try fan.apply(.fixed(rpm: 4000))
        mac.ignoresModes = true
        XCTAssertEqual(try fan.apply(.automatic).note, .writeFailed)
        XCTAssertTrue(fan.needsTicking)
        XCTAssertFalse(fan.release())
        XCTAssertEqual(try fan.apply(.fixed(rpm: 3000)).command, .automatic, "not before it is settled")
        mac.ignoresModes = false
        try run(fan, mac, seconds: 2)
        XCTAssertEqual(mac.modes, [0])
        XCTAssertFalse(fan.needsTicking)
        XCTAssertNil(try fan.status().note)
    }

    /// Nothing adjusts it any more, so it must not stay at a slow speed.
    func testAFanThatCannotBeGivenBackRunsAtFullSpeed() throws {
        let mac = FakeFans(rpm: 2317), fan = make(mac)
        _ = try fan.apply(.fixed(rpm: 2317))
        mac.ignoresModes = true
        _ = try fan.apply(.automatic)
        XCTAssertEqual(mac.modes, [1])
        XCTAssertEqual(mac.targets, [6550])
        let count = mac.speeds.count
        try run(fan, mac, seconds: 60)
        XCTAssertEqual(mac.speeds.count, count, "written once")
        mac.ignoresModes = false
        try run(fan, mac, seconds: 2)
        XCTAssertEqual(mac.modes, [0])
    }

    func testEndingBeforeStartingDoesNotTakeTheFanForApples() {
        let mac = FakeFans(), fan = make(mac)
        mac.modes = [1]
        XCTAssertTrue(fan.release())
        XCTAssertEqual(mac.modes, [0])
    }

    /// Unreadable is not the same as Apple's.
    func testAnUnreadableModeIsNotTakenForGivenBack() throws {
        let mac = FakeFans(), fan = make(mac)
        _ = try fan.apply(.fixed(rpm: 4000))
        mac.modes = [nil]
        mac.ignoresModes = true
        XCTAssertFalse(fan.release())
        XCTAssertTrue(fan.needsTicking)
    }

    func testBlindForThreePassesGivesItBack() throws {
        for blind in [{ (mac: FakeFans) in mac.temperature = nil }, { $0.modes = [nil] }] {
            let mac = FakeFans(), fan = make(mac)
            _ = try fan.apply(.fixed(rpm: 4000))
            blind(mac)
            try run(fan, mac, seconds: 4)
            XCTAssertEqual(mac.writes.count, 2, "two passes are forgiven")
            try run(fan, mac, seconds: 2)
            XCTAssertEqual(mac.writes.last, .mode(0, false))
            XCTAssertEqual(try fan.status().command, .automatic)
        }
    }

    func testItComesBackWhenTheSensorsDo() throws {
        let mac = FakeFans(), fan = make(mac)
        mac.temperature = nil
        XCTAssertEqual(try fan.apply(.fixed(rpm: 4000)).note, .sensorsUnreadable)
        XCTAssertEqual(mac.writes, [])
        mac.temperature = 60
        XCTAssertNil(try fan.apply(.fixed(rpm: 4000)).note)
        XCTAssertEqual(mac.modes, [1])
    }

    // MARK: failing writes

    func testAFailedTakeoverGivesItBackAndPauses() throws {
        let mac = FakeFans(), fan = make(mac)
        mac.refusesTargets = true
        let status = try fan.apply(.fixed(rpm: 4000))
        XCTAssertEqual(status.note, .writeFailed)
        XCTAssertEqual(status.command, .automatic)
        XCTAssertEqual(mac.modes, [0])
        let count = mac.writes.count
        try run(fan, mac, renewing: .fixed(rpm: 4000), seconds: 20)
        XCTAssertEqual(mac.writes.count, count, "renewals do not disturb the fan")
        mac.refusesTargets = false
        try run(fan, mac, renewing: .fixed(rpm: 4000), seconds: 12)
        XCTAssertEqual(mac.modes, [1])
    }

    func testAModeThatDoesNotTakeIsAFailure() throws {
        let mac = FakeFans(), fan = make(mac)
        mac.ignoresModes = true
        XCTAssertEqual(try fan.apply(.fixed(rpm: 4000)).note, .writeFailed)
        XCTAssertFalse(fan.needsTicking)
    }

    func testRepeatedFailuresWhileDrivingGiveItBack() throws {
        let mac = FakeFans(rpm: 2500), fan = make(mac)
        let command = FanCommand.fixed(rpm: 2500)
        _ = try fan.apply(command)
        mac.refusesTargets = true
        try run(fan, mac, renewing: command, seconds: 4) { _ in 90 }
        XCTAssertEqual(mac.modes, [1])
        try run(fan, mac, renewing: command, seconds: 2) { _ in 90 }
        XCTAssertEqual(mac.modes, [0])
        XCTAssertEqual(try fan.status().note, .writeFailed)
    }

    // MARK: other programs

    func testAModeChangedByAnotherProgramIsLeftAlone() throws {
        let mac = FakeFans(), fan = make(mac)
        let command = FanCommand.fixed(rpm: 4000)
        _ = try fan.apply(command)
        mac.modes = [0]
        try run(fan, mac, seconds: 2)
        XCTAssertEqual(try fan.status().note, .takenByAnotherProgram)
        XCTAssertEqual(try fan.status().command, .automatic)
        XCTAssertEqual(mac.writes.count, 2, "no fighting")

        // The app's renewal is answered with the reason.
        XCTAssertEqual(try fan.apply(command).note, .takenByAnotherProgram)
        XCTAssertEqual(mac.writes.count, 2)
        // Something new is a decision of the user's.
        XCTAssertNil(try fan.apply(.fixed(rpm: 4100)).note)
        XCTAssertEqual(mac.modes, [1])
    }

    func testAFanAlreadyInOtherHandsIsNotTaken() throws {
        let mac = FakeFans(), fan = make(mac)
        mac.modes = [1]
        XCTAssertEqual(try fan.apply(.fixed(rpm: 4000)).note, .takenByAnotherProgram)
        XCTAssertEqual(mac.writes, [])
        XCTAssertFalse(fan.needsTicking)
        // Automatic, asked for by name, is the way out of that.
        _ = try fan.apply(.automatic)
        XCTAssertEqual(mac.modes, [0])
        XCTAssertNil(try fan.apply(.fixed(rpm: 4000)).note)
    }

    func testATargetThatKeepsBeingRewrittenEndsWithApple() throws {
        let mac = FakeFans(), fan = make(mac)
        let command = FanCommand.fixed(rpm: 4000)
        _ = try fan.apply(command)
        mac.targets = [2317]
        try run(fan, mac, renewing: command, seconds: 4)
        XCTAssertEqual(mac.writes.count, 2, "not written over")
        try run(fan, mac, renewing: command, seconds: 2)
        XCTAssertEqual(mac.modes, [0])
        XCTAssertEqual(try fan.status().note, .takenByAnotherProgram)
    }

    // MARK: sleep

    func testSleepGivesItBackAndRenewalsCannotTakeIt() throws {
        let mac = FakeFans(), fan = make(mac)
        let command = FanCommand.fixed(rpm: 4000)
        _ = try fan.apply(command)
        fan.willSleep()
        XCTAssertEqual(mac.modes, [0])
        XCTAssertEqual(try fan.apply(command).command, .automatic)
        XCTAssertEqual(mac.modes, [0])
        fan.didWake()
        _ = try fan.apply(command)
        XCTAssertEqual(mac.modes, [1])
    }

    func testASleepThatNeverCameIsForgotten() throws {
        let mac = FakeFans(), fan = make(mac)
        fan.willSleep()
        mac.clock += 61
        XCTAssertEqual(try fan.apply(.fixed(rpm: 4000)).command, .fixed(rpm: 4000))
    }

    /// macOS wakes for a few seconds at a time during the night, without a word.
    func testShortWakesDoNotCountAsBeingAwake() throws {
        let mac = FakeFans()
        var isAwake = true
        let fan = FanController(fans: [Fan(index: 0, limits: FanLimits(minimum: 2317, maximum: 6550)!)],
                                sensors: mac, writer: mac, isAwake: { isAwake }, now: { mac.clock })
        fan.willSleep()
        isAwake = false
        for _ in 0..<30 {
            mac.clock += 10
            XCTAssertEqual(try fan.apply(.fixed(rpm: 4000)).command, .automatic)
        }
        fan.didWake()
        XCTAssertEqual(try fan.apply(.fixed(rpm: 4000)).command, .automatic, "told, but only for a moment")
        isAwake = true
        XCTAssertEqual(try fan.apply(.fixed(rpm: 4000)).command, .fixed(rpm: 4000))
    }

    // MARK: finding the fans

    private struct FakeKeys: FanKeyReading {
        var values: [String: Double] = ["FNum": 1, "F0md": 0, "F0Tg": 3000, "F0Mn": 2317, "F0Mx": 6550]
        /// Present, but this read fails.
        var failing: Set<String> = []
        /// Not even their presence is known.
        var unknown: Set<String> = []

        func double(_ key: String) -> Double? { failing.union(unknown).contains(key) ? nil : values[key] }
        func has(_ key: String) -> Bool? { unknown.contains(key) ? nil : values[key] != nil }
        func describe(_ key: String) -> (type: String, size: Int, bytes: [UInt8])? {
            guard double(key) != nil else { return nil }
            return key.lowercased().hasSuffix("md") ? ("ui8 ", 1, [0]) : ("flt ", 4, [0, 0, 0, 0])
        }
    }

    /// One left out by mistake might be one that a dead helper still holds.
    func testAFanThatCannotBeReadIsNotOverlooked() {
        XCTAssertEqual(SMCFanSensors.fans(FakeKeys())?.count, 1)
        for key in ["FNum", "F0md", "F0Tg", "F0Mn", "F0Mx"] {
            XCTAssertNil(SMCFanSensors.fans(FakeKeys(failing: [key])), key)
            XCTAssertNil(SMCFanSensors.fans(FakeKeys(unknown: [key])), key)
        }
        var other = FakeKeys()
        other.values["F0md"] = nil
        XCTAssertEqual(SMCFanSensors.fans(other), [], "a Mac with other keys")
        XCTAssertEqual(SMCFanSensors.fans(FakeKeys(values: [:])), [], "a Mac without a fan")
    }

    /// The values of an M1 Pro (MacBookPro18,1) with its fans at rest.
    func testFansWithACapitalizedModeKeyAreFound() {
        let mac = FakeKeys(values: ["FNum": 2, "F0Md": 3, "F0Tg": 0, "F0Mn": 1499, "F0Mx": 4296,
                                    "F1Md": 3, "F1Tg": 0, "F1Mn": 1499, "F1Mx": 4744])
        XCTAssertEqual(SMCFanSensors.fans(mac), [
            Fan(index: 0, limits: FanLimits(minimum: 1499, maximum: 4296)!, modeKey: .capitalized),
            Fan(index: 1, limits: FanLimits(minimum: 1499, maximum: 4744)!, modeKey: .capitalized),
        ])
        for key in ["F0Md", "F1Md"] {
            var silent = mac
            silent.unknown = [key]
            XCTAssertNil(SMCFanSensors.fans(silent), key)
        }
    }

    // MARK: Apple's other mode

    func testFansAtRestInModeThreeCanBeTakenAndGivenBack() throws {
        let mac = FakeFans(fans: 2, rpm: 0)
        mac.modes = [3, 3]
        mac.applesMode = 3
        let fan = make(mac)
        fan.start()
        XCTAssertTrue(mac.writes.isEmpty, "they are Apple's already")

        let status = try fan.apply(.fixed(rpm: 4000))
        XCTAssertEqual(status.command, .fixed(rpm: 4000))
        XCTAssertNil(status.note)
        XCTAssertEqual(mac.modes, [1, 1])
        XCTAssertEqual(mac.targets, [4000, 4000])

        XCTAssertNil(try fan.apply(.automatic).note)
        XCTAssertEqual(mac.modes, [3, 3])
        XCTAssertFalse(fan.needsTicking)
    }

    func testMacOSTakingTheFanBackInModeThreeIsNotFought() throws {
        let mac = FakeFans(), fan = make(mac)
        _ = try fan.apply(.fixed(rpm: 4000))
        mac.modes = [3]
        mac.writes = []
        fan.tick()
        XCTAssertEqual(try fan.status().note, .takenByAnotherProgram)
        XCTAssertTrue(mac.writes.isEmpty)
    }

    /// An M1 Pro goes on giving the old mode for up to 225 ms.
    func testAModeThatIsSlowToShowIsWaitedFor() throws {
        let mac = FakeFans(fans: 2)
        mac.lag = 0.225
        let fan = make(mac)
        XCTAssertNil(try fan.apply(.fixed(rpm: 4000)).note)
        XCTAssertEqual(mac.modes, [1, 1])
        XCTAssertEqual(mac.targets, [4000, 4000])

        XCTAssertNil(try fan.apply(.automatic).note)
        XCTAssertEqual(mac.modes, [0, 0])
        XCTAssertFalse(fan.needsTicking)
    }

    /// Reading Apple's mode just after asking for ours proves nothing.
    func testAFanThatMayStillTurnManualIsGivenBackAnyway() throws {
        for lag in [0.225, 0.6] {
            let mac = FakeFans()
            mac.lag = lag
            mac.refusesTargets = lag < FanController.settling
            let fan = make(mac)
            XCTAssertEqual(try fan.apply(.fixed(rpm: 4000)).note, .writeFailed)
            XCTAssertEqual(mac.writes.last, .mode(0, false))
            mac.wait(5)
            XCTAssertEqual(mac.modes, [0], "\(lag)")
        }
    }

    /// The one before may have ended just after asking for the fan, with nothing
    /// to see of it yet.
    func testAHelperStartedRightAfterACrashStillGivesTheFanBack() {
        let mac = FakeFans()
        mac.lag = 0.225
        _ = mac.setManual(true, fan: 0)
        make(mac).start()
        mac.wait(5)
        XCTAssertEqual(mac.modes, [0])
    }

    /// Nothing adjusts it any more, so it must not stay slow while this retries.
    func testAFanThatWillNotGoBackIsAtFullSpeedWithinOneRound() throws {
        let mac = FakeFans(fans: 2)
        var waited: TimeInterval = 0, slowFor: TimeInterval = 0
        let fan = FanController(fans: mac.modes.indices.map { Fan(index: $0, limits: limits) },
                                sensors: mac, writer: mac, now: { mac.clock }) {
            waited += $0
            if mac.targets != [6550, 6550] { slowFor = waited }
            mac.wait($0)
        }
        _ = try fan.apply(.fixed(rpm: 4000))
        mac.ignoresModes = true
        waited = 0
        XCTAssertFalse(fan.release())
        XCTAssertEqual(mac.targets, [6550, 6550])
        XCTAssertLessThan(slowFor, FanController.settling + 0.05)
    }

    func testAModeNobodyKnowsIsNotTaken() throws {
        let mac = FakeFans(), fan = make(mac)
        mac.modes = [2]
        XCTAssertEqual(try fan.apply(.fixed(rpm: 4000)).note, .takenByAnotherProgram)
        XCTAssertTrue(mac.writes.isEmpty)
    }

    // MARK: how many fans

    func testAMacWithoutAFanSaysSo() {
        let mac = FakeFans(fans: 0), fan = make(mac)
        fan.start()
        XCTAssertFalse(fan.needsTicking)
        XCTAssertThrowsError(try fan.apply(.fixed(rpm: 4000))) { XCTAssertEqual($0 as? FanError, .noFan) }
        XCTAssertThrowsError(try fan.status())
    }

    func testTwoFansEachWithinTheirOwnLimits() throws {
        let mac = FakeFans(fans: 2, rpm: 2500)
        let fan = make(mac, limits: [limits, FanLimits(minimum: 2500, maximum: 7000)!])
        let status = try fan.apply(.fixed(rpm: 9000))
        XCTAssertEqual(mac.targets, [6550, 7000])
        XCTAssertEqual(status.limits, FanLimits(minimum: 2317, maximum: 7000))
        XCTAssertEqual(status.rpm, 7000)
    }

    func testIfOneOfTwoIsTakenTheOtherIsReturned() throws {
        let mac = FakeFans(fans: 2), fan = make(mac)
        _ = try fan.apply(.fixed(rpm: 4000))
        mac.modes = [0, 1]
        try run(fan, mac, seconds: 2)
        XCTAssertEqual(mac.modes, [0, 0])
        XCTAssertEqual(try fan.status().note, .takenByAnotherProgram)
    }
}

final class ChipTemperatureTests: XCTestCase {
    private var chip = ChipTemperature()

    private func hottest(cpu: [Double?], gpu: [Double?] = []) -> Double? {
        chip.hottest(of: cpu.map { (.cpu, $0) } + gpu.map { (.gpu, $0) })
    }

    func testTheHottestThatMakesSense() {
        XCTAssertEqual(hottest(cpu: [0, 71, 250, -40, 82.5, .nan], gpu: [60]), 82.5)
        XCTAssertEqual(hottest(cpu: [50, 51], gpu: [88]), 88)
    }

    func testOneSensorIsNotEnough() {
        XCTAssertNil(hottest(cpu: [70]))
        XCTAssertNil(hottest(cpu: [70, 0, 131]))
        XCTAssertNil(hottest(cpu: []))
    }

    /// The fan must not follow a cool GPU while nobody knows about the cores.
    func testCoresWithoutATemperatureAreNotReplacedByTheGPU() {
        XCTAssertNil(hottest(cpu: [0, 0, 200], gpu: [48, 49]))
        XCTAssertNil(hottest(cpu: [nil, nil], gpu: [48, 49]))
    }

    func testAPartThatStopsAnsweringIsMissed() {
        XCTAssertEqual(hottest(cpu: [60, 61], gpu: [90, 91]), 91)
        XCTAssertNil(hottest(cpu: [60, 61], gpu: [nil, nil]))
        XCTAssertEqual(hottest(cpu: [60, 61], gpu: [0, 0]), 61, "asleep is not silent")
        XCTAssertEqual(hottest(cpu: [60, nil], gpu: [nil, 90]), 90, "some still answer")
    }

    /// Not every chip calls its fastest cores Tp.
    func testWhichKeysCount() {
        let m3 = TemperatureCatalog(chip: "Apple M3", coreLevels: ["Performance", "Efficiency"])
        XCTAssertEqual(ChipTemperature.part(of: "Tf04", in: m3), .cpu)
        XCTAssertEqual(ChipTemperature.part(of: "Tf14", in: m3), .gpu)
        let unknown = TemperatureCatalog(chip: "Apple M9 Max", coreLevels: [])
        XCTAssertEqual(ChipTemperature.part(of: "Tp77", in: unknown), .cpu)
        XCTAssertEqual(ChipTemperature.part(of: "Tg77", in: unknown), .gpu)
        for key in ["TB0T", "TVC0", "Tf04", "F0Tg"] { XCTAssertNil(ChipTemperature.part(of: key, in: unknown), key) }
    }
}
