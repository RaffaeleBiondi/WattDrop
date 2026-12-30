import WattDropKit
import XCTest
@testable import WattDrop

/// The Mac and the time are made up: nothing here puts a Mac to sleep, or waits.
@MainActor
final class SleepDebtTests: XCTestCase {
    private var isSleepDisabled: Bool? = false
    private var owesSleep = false
    /// What the helper does when it is asked to let go. True if it says it did.
    private var letGo: () -> Bool = { false }
    private var releases = 0
    private var sleeps = 0
    private var time: TimeInterval = 0
    private var later: [(at: TimeInterval, what: () -> Void)] = []

    private lazy var debt = SleepDebt(
        isSleepDisabled: { [unowned self] in isSleepDisabled },
        owesSleep: { [unowned self] in owesSleep },
        release: { [unowned self] in releases += 1; return letGo() },
        sleepNow: { [unowned self] in sleeps += 1 },
        now: { [unowned self] in time },
        pause: { [unowned self] in pass($0) })

    private func pass(_ seconds: TimeInterval) {
        time += seconds
        let due = later.filter { $0.at <= time }
        later.removeAll { $0.at <= time }
        due.forEach { $0.what() }
    }

    private func at(_ time: TimeInterval, _ what: @escaping () -> Void) { later.append((time, what)) }

    /// The app asks, the helper turns sleep off, and the lid closes.
    private func keepAwakeShut() {
        debt.hold()
        isSleepDisabled = true
        debt.held()
    }

    private func stop() {
        owesSleep = true
        debt.settle()
    }

    private func succeed() -> Bool { isSleepDisabled = false; return true }

    func testAMacThatIsLetGoShutGoesToSleep() async {
        keepAwakeShut()
        letGo = succeed
        stop()
        await debt.task?.value
        XCTAssertEqual(sleeps, 1)
        XCTAssertEqual(releases, 1)
        XCTAssertEqual(time, 0, "at once")
    }

    func testWithTheLidOpenItIsOnlyLetGo() async {
        keepAwakeShut()
        letGo = succeed
        debt.settle()
        await debt.task?.value
        XCTAssertEqual(releases, 1)
        XCTAssertEqual(sleeps, 0)
    }

    func testAnErrorIsFollowedByAnotherTry() async {
        keepAwakeShut()
        at(6) { [unowned self] in letGo = succeed }
        stop()
        await debt.task?.value
        XCTAssertEqual(sleeps, 1)
        XCTAssertEqual(time, 6)
    }

    /// The helper tries again a lease after the last failure, so the app has to
    /// stop asking early enough to be there when it works.
    func testTheHelpersOwnTryIsWaitedFor() async {
        keepAwakeShut()
        var last: TimeInterval = 0
        letGo = { [unowned self] in last = time; return false }
        at(SleepDebt.retries + 1) { [unowned self] in
            at(last + HelperContract.lidLease + 5) { [unowned self] in isSleepDisabled = false }
        }
        stop()
        await debt.task?.value
        XCTAssertEqual(sleeps, 1)
    }

    func testAMacThatCanAlreadySleepNeedsNoAnswer() async {
        keepAwakeShut()
        isSleepDisabled = false     // the lease ran out
        stop()
        await debt.task?.value
        XCTAssertEqual(sleeps, 1)
        XCTAssertEqual(time, 0)
    }

    func testOpeningTheLidOrConnectingADisplayEndsIt() async {
        keepAwakeShut()
        at(6) { [unowned self] in owesSleep = false; debt.drop() }
        // Shut again before the next look, by someone who is using the Mac.
        at(6) { [unowned self] in owesSleep = true; isSleepDisabled = false }
        stop()
        await debt.task?.value
        debt.settle()               // the helper came back, say
        await debt.task?.value
        XCTAssertEqual(sleeps, 0)
        XCTAssertEqual(time, 6)
    }

    /// The same with what `StayAwake` makes of the lid and the displays.
    func testALidOrADisplayInTheMeantimeEndsIt() async {
        let changes: [(inout StayAwakeSituation) -> Void] = [
            { $0.isLidClosed = false }, { $0.hasExternalDisplay = true },
        ]
        for change in changes {
            var rules = StayAwakeRules()
            rules.worksWithLidClosed = true
            let model = StayAwakeModel(fixed: StayAwake(rules: rules), length: .untilStopped)
            var isSleepDisabled = false, sleeps = 0, looks = 0
            let debt = SleepDebt(
                isSleepDisabled: { isSleepDisabled }, owesSleep: { model.state.owesSleep },
                release: { false }, sleepNow: { sleeps += 1 }, now: { 0 },
                pause: { _ in
                    looks += 1
                    guard looks == 2 else { return }
                    var situation = model.state.situation
                    change(&situation)
                    model.update(situation)
                    isSleepDisabled = false
                })
            model.start()
            var shut = model.state.situation
            shut.isLidClosed = true
            model.update(shut)
            debt.hold()
            isSleepDisabled = true
            debt.held()
            model.stop()
            XCTAssertTrue(model.state.owesSleep)
            debt.settle()
            await debt.task?.value
            XCTAssertEqual(looks, 2)
            XCTAssertEqual(sleeps, 0)
        }
    }

    /// The helper does not let go at once, and by the time it has, the Mac has cooled.
    func testAMacThatCoolsWhileShutIsStillSentToSleep() async {
        var rules = StayAwakeRules()
        rules.worksWithLidClosed = true
        let model = StayAwakeModel(fixed: StayAwake(rules: rules), length: .untilStopped)
        func change(_ edit: (inout StayAwakeSituation) -> Void) {
            var situation = model.state.situation
            edit(&situation)
            model.update(situation)
        }
        var isSleepDisabled = false, sleeps = 0, looks = 0
        let debt = SleepDebt(
            isSleepDisabled: { isSleepDisabled }, owesSleep: { model.state.owesSleep },
            release: { false }, sleepNow: { sleeps += 1 }, now: { 0 },
            pause: { _ in
                looks += 1
                if looks == 1 { change { $0.isTooHot = false } }
                if looks == 2 { isSleepDisabled = false }
            })
        model.start()
        change { $0.isLidClosed = true }
        debt.hold()
        isSleepDisabled = true
        debt.held()
        change { $0.isTooHot = true }
        XCTAssertFalse(model.state.keepsLidAwake)
        debt.settle()
        await debt.task?.value
        XCTAssertFalse(model.state.keepsLidAwake)
        XCTAssertEqual(sleeps, 1)
    }

    func testWhatIsOwedIsLookedUpWhenItMatters() async {
        keepAwakeShut()
        at(6) { [unowned self] in owesSleep = false; isSleepDisabled = false }
        stop()
        await debt.task?.value
        XCTAssertEqual(sleeps, 0)
    }

    func testStayingAwakeAgainEndsItAndIsNotUndone() async {
        keepAwakeShut()
        at(6) { [unowned self] in owesSleep = false; debt.drop(); debt.hold() }
        stop()
        await debt.task?.value
        XCTAssertEqual(sleeps, 0)
        let before = releases
        // It is still off because of the first time, and so it is still ours.
        at(12) { [unowned self] in isSleepDisabled = false }
        stop()
        await debt.task?.value
        XCTAssertGreaterThan(releases, before)
        XCTAssertEqual(sleeps, 1)
    }

    func testAMacThatSleptAndWokeIsLeftAlone() async {
        keepAwakeShut()
        at(9) { [unowned self] in debt.drop(); isSleepDisabled = false }
        stop()
        await debt.task?.value
        XCTAssertEqual(sleeps, 0)
    }

    func testSleepTurnedOffBySomeoneElseIsLeftAlone() async {
        isSleepDisabled = true
        keepAwakeShut()
        letGo = { true }            // nothing of its own to undo
        at(6) { [unowned self] in isSleepDisabled = false }
        stop()
        await debt.task?.value
        XCTAssertEqual(sleeps, 0)
        XCTAssertEqual(time, 0, "nothing to wait for")
    }

    func testSleepTurnedOffBySomeoneElseIsLeftAloneWithoutAnAnswerToo() async {
        isSleepDisabled = true
        keepAwakeShut()
        at(6) { [unowned self] in isSleepDisabled = false }
        stop()
        await debt.task?.value
        XCTAssertEqual(sleeps, 0)
    }

    /// Turned off by hand while WattDrop kept it off too.
    func testSleepThatIsStillOffAfterTheReleaseIsSomeoneElses() async {
        keepAwakeShut()
        letGo = { true }
        at(6) { [unowned self] in isSleepDisabled = false }
        stop()
        await debt.task?.value
        XCTAssertEqual(sleeps, 0)
        XCTAssertEqual(time, 0)
    }

    /// An app that crashed and came back finds sleep turned off by its own helper.
    func testWhatTheHelperTurnedBackOnWasItsOwn() async {
        isSleepDisabled = true
        keepAwakeShut()
        letGo = succeed
        stop()
        await debt.task?.value
        XCTAssertEqual(sleeps, 1)
    }

    func testAMacThatWasNeverHeldOwesNothing() async {
        debt.hold()                 // and the helper refused
        stop()
        await debt.task?.value
        XCTAssertEqual(sleeps, 0)
    }

    func testItGivesUp() async {
        keepAwakeShut()
        stop()
        await debt.task?.value
        XCTAssertEqual(sleeps, 0)
        XCTAssertGreaterThan(time, HelperContract.lidLease)
        XCTAssertLessThanOrEqual(time, SleepDebt.patience + SleepDebt.checkEvery)
        XCTAssertLessThan(releases, 10)
        // Not even when it becomes possible later and the helper comes back.
        isSleepDisabled = false
        debt.settle()
        await debt.task?.value
        XCTAssertEqual(sleeps, 0)
    }

    func testItIsSentToSleepOnlyOnce() async {
        keepAwakeShut()
        letGo = succeed
        stop()
        debt.settle()
        await debt.task?.value
        debt.settle()
        await debt.task?.value
        XCTAssertEqual(sleeps, 1)
        XCTAssertEqual(releases, 1)
    }

    func testNothingIsDoneWhereNothingWasAsked() {
        stop()
        XCTAssertNil(debt.task)
    }
}
