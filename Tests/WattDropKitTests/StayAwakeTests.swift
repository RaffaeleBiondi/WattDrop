import XCTest
@testable import WattDropKit

final class StayAwakeTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let xcode = StayAwakeApp(id: "com.apple.dt.Xcode", name: "Xcode")
    private let unplugged = StayAwakeSituation(isPluggedIn: false, charge: 60)

    private func after(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    private func rules(_ edit: (inout StayAwakeRules) -> Void) -> StayAwakeRules {
        var rules = StayAwakeRules()
        edit(&rules)
        return rules
    }

    // MARK: - sessions

    func testNothingKeepsTheMacAwakeUntilAsked() {
        XCTAssertNil(StayAwake().hold)
    }

    func testASessionEndsWhenItsTimeIsUp() {
        var awake = StayAwake()
        awake.start(.minutes(30), at: start)
        XCTAssertNil(awake.update(awake.situation, at: after(29.9)))
        XCTAssertNotNil(awake.hold)
        XCTAssertEqual(awake.update(awake.situation, at: after(30)), .timeIsUp)
        XCTAssertNil(awake.hold)
        XCTAssertNil(awake.update(awake.situation, at: after(31)), "said once")
    }

    func testWithoutAnEndItLastsUntilStopped() {
        var awake = StayAwake()
        awake.start(.untilStopped, at: start)
        XCTAssertNil(awake.update(awake.situation, at: after(100_000)))
        XCTAssertNotNil(awake.hold)
        awake.stop()
        XCTAssertNil(awake.hold)
    }

    func testMovingTheEndKeepsWhatHasPassed() {
        var awake = StayAwake()
        awake.start(.minutes(60), at: start)
        awake.start(until: after(120), at: after(60 - 1))
        XCTAssertEqual(awake.session, StayAwakeSession(start: start, end: after(120)))
        awake.start(until: after(10), at: after(30))
        XCTAssertEqual(awake.session?.end, after(120), "not into the past")
        awake.start(.minutes(60), at: after(30))
        XCTAssertEqual(awake.session?.start, after(30), "a new length starts anew")
    }

    func testTheLevelRunsFromFullToEmpty() {
        let session = StayAwakeSession(start: start, end: after(60))
        XCTAssertEqual(session.level(at: start), 1)
        XCTAssertEqual(session.level(at: after(45)), 0.25, accuracy: 0.001)
        XCTAssertEqual(session.level(at: after(90)), 0)
        XCTAssertEqual(StayAwakeSession(start: start, end: nil).level(at: after(999)), 1)
    }

    // MARK: - battery

    func testALowBatteryEndsASession() {
        var awake = StayAwake(situation: unplugged)
        awake.start(.untilStopped, at: start)
        var low = unplugged
        low.charge = 21
        XCTAssertNil(awake.update(low, at: after(1)))
        low.charge = 20
        XCTAssertEqual(awake.update(low, at: after(2)), .batteryIsLow)
        XCTAssertNil(awake.hold)
        // Charging does not bring back what has ended.
        low.isPluggedIn = true
        XCTAssertNil(awake.update(low, at: after(3)))
        XCTAssertNil(awake.hold)
    }

    func testNothingStartsOnALowBattery() {
        var awake = StayAwake(situation: StayAwakeSituation(isPluggedIn: false, charge: 10))
        awake.start(.minutes(30), at: start)
        awake.start(until: after(30), at: start)
        XCTAssertNil(awake.session)
    }

    func testTheFloorCountsOnlyOnBatteryAndOnlyIfWanted() {
        XCTAssertFalse(StayAwake(situation: .init(isPluggedIn: true, charge: 3)).isBatteryLow)
        XCTAssertFalse(StayAwake(situation: .init(isPluggedIn: true, charge: nil)).isBatteryLow)
        XCTAssertFalse(StayAwake(rules: rules { $0.batteryFloor = nil },
                                 situation: .init(isPluggedIn: false, charge: 3)).isBatteryLow)
    }

    // MARK: - conditions

    func testEachConditionHoldsWhileItIsTrue() {
        let cases: [(StayAwakeRules, StayAwakeSituation, StayAwakeCondition)] = [
            (rules { $0.whilePluggedIn = true }, .init(isPluggedIn: true, charge: 60), .adapter),
            (rules { $0.withExternalDisplay = true },
             .init(isPluggedIn: false, charge: 60, hasExternalDisplay: true), .externalDisplay),
            (rules { $0.apps = [xcode] },
             .init(isPluggedIn: false, charge: 60, runningApps: [xcode.id]), .app(xcode)),
        ]
        for (rules, situation, condition) in cases {
            var awake = StayAwake(rules: rules, situation: unplugged)
            XCTAssertNil(awake.hold, "\(condition)")
            _ = awake.update(situation, at: start)
            XCTAssertEqual(awake.hold, .condition(condition))
            _ = awake.update(unplugged, at: start)
            XCTAssertNil(awake.hold, "\(condition)")
        }
    }

    func testWhatIsTrueButNotChosenDoesNotCount() {
        let all = StayAwakeSituation(isPluggedIn: true, charge: 60, hasExternalDisplay: true, runningApps: [xcode.id])
        XCTAssertNil(StayAwake(situation: all).hold)
    }

    func testAConditionTakesOverWhenASessionEnds() {
        var awake = StayAwake(rules: rules { $0.whilePluggedIn = true })
        awake.start(.minutes(5), at: start)
        guard case .session = awake.hold else { return XCTFail("the session comes first") }
        XCTAssertEqual(awake.update(awake.situation, at: after(5)), .timeIsUp)
        XCTAssertEqual(awake.hold, .condition(.adapter))
    }

    func testALowBatteryOverrulesConditionsUntilPluggedIn() {
        var awake = StayAwake(rules: rules { $0.apps = [xcode] },
                              situation: .init(isPluggedIn: false, charge: 12, runningApps: [xcode.id]))
        XCTAssertNil(awake.hold)
        _ = awake.update(.init(isPluggedIn: true, charge: 12, runningApps: [xcode.id]), at: start)
        XCTAssertEqual(awake.hold, .condition(.app(xcode)))
    }

    func testStopLastsUntilTheConditionComesTrueAgain() {
        var awake = StayAwake(rules: rules { $0.whilePluggedIn = true })
        awake.stop()
        XCTAssertNil(awake.hold)
        _ = awake.update(awake.situation, at: after(1))
        XCTAssertNil(awake.hold, "still the same cable")
        _ = awake.update(unplugged, at: after(2))
        _ = awake.update(StayAwakeSituation(), at: after(3))
        XCTAssertEqual(awake.hold, .condition(.adapter))
    }

    func testTurningAConditionOffAndOnUndoesAStop() {
        let on = rules { $0.whilePluggedIn = true }
        var awake = StayAwake(rules: on)
        awake.stop()
        _ = awake.set(StayAwakeRules(), at: start)
        _ = awake.set(on, at: start)
        XCTAssertEqual(awake.hold, .condition(.adapter))
    }

    func testRaisingTheFloorCanEndASession() {
        var awake = StayAwake(situation: .init(isPluggedIn: false, charge: 25))
        awake.start(.minutes(30), at: start)
        XCTAssertEqual(awake.set(rules { $0.batteryFloor = 30 }, at: start), .batteryIsLow)
    }

    func testTheRulesSurviveStorage() throws {
        let chosen = rules { $0.apps = [xcode]; $0.batteryFloor = nil; $0.keepsDisplayOn = false }
        XCTAssertEqual(try JSONDecoder().decode(StayAwakeRules.self, from: JSONEncoder().encode(chosen)), chosen)
        for length in [StayAwakeLength.minutes(95), .untilStopped] {
            XCTAssertEqual(try JSONDecoder().decode(StayAwakeLength.self, from: JSONEncoder().encode(length)), length)
        }
    }

    // MARK: - lengths and the dial

    func testLengthsAreWrittenShort() {
        XCTAssertEqual(StayAwakeLength.minutes(45).short, "45m")
        XCTAssertEqual(StayAwakeLength.minutes(120).short, "2h")
        XCTAssertEqual(StayAwakeLength.minutes(90).short, "1h 30m")
        XCTAssertEqual(StayAwakeLength.untilStopped.short, "\u{221E}")
    }

    func testAddingStaysInRange() {
        XCTAssertEqual(StayAwakeLength.minutes(30).adding(minutes: 5), .minutes(35))
        XCTAssertEqual(StayAwakeLength.minutes(3).adding(minutes: -5), .minutes(1))
        XCTAssertEqual(StayAwakeLength.minutes(1440).adding(minutes: 5), .untilStopped)
        XCTAssertEqual(StayAwakeLength.untilStopped.adding(minutes: 5), .untilStopped)
        XCTAssertEqual(StayAwakeLength.untilStopped.adding(minutes: -5), .minutes(1440))
    }

    func testTheDialGrowsAllTheWayRound() {
        var last = 0.0
        for step in 0...200 {
            let seconds = StayAwakeDial.length(at: Double(step) / 200).seconds ?? .infinity
            XCTAssertGreaterThanOrEqual(seconds, last)
            last = seconds
        }
        XCTAssertEqual(StayAwakeDial.length(at: 0), .minutes(5))
        XCTAssertEqual(StayAwakeDial.length(at: 0.25), .minutes(60))
        XCTAssertEqual(StayAwakeDial.length(at: 1), .untilStopped)
    }

    func testALengthChosenOnTheDialStaysWhereItIs() {
        for step in 0...200 {
            let length = StayAwakeDial.length(at: Double(step) / 200)
            XCTAssertEqual(StayAwakeDial.length(at: StayAwakeDial.turn(for: length)), length)
        }
    }

    func testTheDialStopsAtTheTop() {
        XCTAssertEqual(StayAwakeDial.dragged(from: 0.98, to: 0.03), 1)
        XCTAssertEqual(StayAwakeDial.dragged(from: 0.02, to: 0.97), 0)
        XCTAssertEqual(StayAwakeDial.dragged(from: 0.4, to: 0.5), 0.5)
    }

    // MARK: - macOS

    /// Asks the real thing, which needs no rights and no particular hardware.
    func testMacOSKnowsWhatIsHeld() {
        func held() -> AwakeHolder.Reason? {
            AwakeHolders.read(appNames: [getpid(): "us"]).first { $0.name == "us" }?.reason
        }
        let assertion = SleepAssertion()
        XCTAssertNil(held())
        XCTAssertTrue(assertion.hold(.systemAndDisplay))
        XCTAssertEqual(held(), .display)
        XCTAssertTrue(assertion.hold(.system))
        XCTAssertEqual(held(), .other)
        XCTAssertTrue(assertion.hold(nil))
        XCTAssertNil(held())
    }

    // MARK: the lid

    private func shut(_ edit: (inout StayAwakeSituation) -> Void = { _ in }) -> StayAwake {
        var rules = StayAwakeRules()
        rules.worksWithLidClosed = true
        rules.batteryFloor = nil
        var situation = StayAwakeSituation(isPluggedIn: false, charge: 50)
        situation.isLidClosed = true
        edit(&situation)
        var awake = StayAwake(rules: rules, situation: situation)
        awake.start(.untilStopped, at: Date())
        return awake
    }

    func testTheLidIsHeldOnlyDuringAHoldAndIfChosen() {
        var awake = shut()
        XCTAssertTrue(awake.keepsLidAwake)
        XCTAssertFalse(awake.owesSleep)
        awake.stop()
        XCTAssertFalse(awake.keepsLidAwake)
        XCTAssertTrue(awake.owesSleep)
        XCTAssertFalse(StayAwake().keepsLidAwake)
    }

    func testAHotOrNearlyEmptyMacIsNotKeptAwakeShut() {
        XCTAssertFalse(shut { $0.isTooHot = true }.keepsLidAwake)
        XCTAssertFalse(shut { $0.charge = 5 }.keepsLidAwake, "even with no floor chosen")
        XCTAssertTrue(shut { $0.charge = 5; $0.isPluggedIn = true }.keepsLidAwake)
        XCTAssertTrue(shut { $0.isTooHot = true }.owesSleep)
    }

    /// Changes what is going on, as macOS would announce it.
    private func change(_ awake: inout StayAwake, _ edit: (inout StayAwakeSituation) -> Void) {
        var situation = awake.situation
        edit(&situation)
        _ = awake.update(situation, at: Date())
    }

    func testAShutMacThatGotTooHotStaysLetGoUntilTheLidOpens() {
        var awake = shut()
        change(&awake) { $0.isTooHot = true }
        XCTAssertTrue(awake.owesSleep)
        change(&awake) { $0.isTooHot = false }
        XCTAssertFalse(awake.keepsLidAwake, "it would only get hot again")
        XCTAssertTrue(awake.owesSleep)
        change(&awake) { $0.isPluggedIn = true }
        XCTAssertFalse(awake.keepsLidAwake, "the cable does not cool it")
        change(&awake) { $0.isLidClosed = false }
        XCTAssertTrue(awake.keepsLidAwake)
        change(&awake) { $0.isLidClosed = true }
        XCTAssertTrue(awake.keepsLidAwake)
        XCTAssertFalse(awake.owesSleep)
    }

    func testHeatCountsOnlyIfItLastsUntilTheLidCloses() {
        var awake = shut { $0.isLidClosed = false }
        change(&awake) { $0.isTooHot = true }
        XCTAssertFalse(awake.keepsLidAwake)
        change(&awake) { $0.isTooHot = false }
        change(&awake) { $0.isLidClosed = true }
        XCTAssertTrue(awake.keepsLidAwake, "it cooled in the open")

        change(&awake) { $0.isLidClosed = false; $0.isTooHot = true }
        change(&awake) { $0.isLidClosed = true }
        change(&awake) { $0.isTooHot = false }
        XCTAssertFalse(awake.keepsLidAwake)
        XCTAssertTrue(awake.owesSleep)
    }

    func testNeitherRulesNorSessionsBringBackAHotShutMac() {
        var awake = shut { $0.isTooHot = true }
        change(&awake) { $0.isTooHot = false }
        let chosen = awake.rules
        _ = awake.set(StayAwakeRules(), at: Date())
        _ = awake.set(chosen, at: Date())
        awake.start(.minutes(30), at: Date())
        awake.start(until: Date(timeIntervalSinceNow: 600), at: Date())
        XCTAssertFalse(awake.keepsLidAwake)
        awake.stop()
        awake.start(.untilStopped, at: Date())
        XCTAssertFalse(awake.keepsLidAwake)
        // And none of it outlasts the lid.
        change(&awake) { $0.isLidClosed = false }
        change(&awake) { $0.isLidClosed = true }
        XCTAssertTrue(awake.keepsLidAwake)
    }

    func testWithAnotherDisplayOnlyTheUserBringsBackAHotShutMac() {
        var awake = shut { $0.hasExternalDisplay = true; $0.isTooHot = true }
        awake.start(.untilStopped, at: Date())
        XCTAssertFalse(awake.keepsLidAwake, "still hot")
        change(&awake) { $0.isTooHot = false }
        XCTAssertFalse(awake.keepsLidAwake)
        XCTAssertFalse(awake.owesSleep)
        var unplugged = awake
        change(&unplugged) { $0.hasExternalDisplay = false }
        XCTAssertTrue(unplugged.owesSleep, "off the desk and into a bag")
        awake.start(.untilStopped, at: Date())
        XCTAssertTrue(awake.keepsLidAwake)
    }

    func testAWaveringGaugeDoesNotBringBackAShutMacButTheCableDoes() {
        var awake = shut()
        change(&awake) { $0.charge = 5 }
        change(&awake) { $0.charge = 6 }
        XCTAssertFalse(awake.keepsLidAwake)
        XCTAssertTrue(awake.owesSleep)
        change(&awake) { $0.isPluggedIn = true }
        XCTAssertTrue(awake.keepsLidAwake)
        change(&awake) { $0.isPluggedIn = false }
        XCTAssertTrue(awake.keepsLidAwake, "above the floor, and nothing is left of the last time")
        change(&awake) { $0.charge = 5 }
        change(&awake) { $0.isLidClosed = false; $0.charge = 6 }
        change(&awake) { $0.isLidClosed = true }
        XCTAssertTrue(awake.keepsLidAwake)
    }

    /// A session ends for good at the chosen charge, a condition does not.
    func testAWaveringGaugeAtTheChosenFloorDoesNotBringBackAShutMac() {
        var situation = StayAwakeSituation(isPluggedIn: false, charge: 21, runningApps: [xcode.id])
        situation.isLidClosed = true
        var awake = StayAwake(rules: rules { $0.worksWithLidClosed = true; $0.apps = [xcode] }, situation: situation)
        XCTAssertTrue(awake.keepsLidAwake)
        change(&awake) { $0.charge = 20 }
        change(&awake) { $0.charge = 21 }
        XCTAssertFalse(awake.keepsLidAwake)
        var lower = awake.rules
        lower.batteryFloor = 10
        _ = awake.set(lower, at: Date())
        XCTAssertTrue(awake.keepsLidAwake, "the new floor is far away")
    }

    func testWithAnotherDisplayAClosedLidOwesNoSleep() {
        var awake = shut { $0.hasExternalDisplay = true }
        XCTAssertTrue(awake.keepsDisplayAwake)
        awake.stop()
        XCTAssertFalse(awake.owesSleep)
    }

    func testRulesFromBeforeTheLidAreStillRead() throws {
        let old = Data(#"{"keepsDisplayOn":false,"batteryFloor":30,"whilePluggedIn":true,"withExternalDisplay":false,"apps":[]}"#.utf8)
        let rules = try JSONDecoder().decode(StayAwakeRules.self, from: old)
        XCTAssertFalse(rules.keepsDisplayOn || rules.worksWithLidClosed)
        XCTAssertTrue(rules.whilePluggedIn)
        XCTAssertEqual(rules.batteryFloor, 30)
        var none = rules
        none.batteryFloor = nil
        none.worksWithLidClosed = true
        XCTAssertEqual(try JSONDecoder().decode(StayAwakeRules.self, from: JSONEncoder().encode(none)), none)
    }
}
