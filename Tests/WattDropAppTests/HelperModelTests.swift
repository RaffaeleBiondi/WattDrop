import WattDropKit
import XCTest
@testable import WattDrop

@MainActor
final class HelperModelTests: XCTestCase {
    private final class Fake: HelperConnection {
        var isInstalled = false
        var answers: Int?
        var fanError: Error?
        var chargeError: Error?
        var chargeDelay: UInt64 = 0
        var status = ChargeStatus(settings: nil, activity: .unlimited)
        var applied: [ChargeSettings] = []
        var typing: CheckedContinuation<Void, Never>?
        var installs: (() throws -> Void)?

        func version() async -> Int? { answers }
        func setFan(_ command: FanCommand) async throws -> FanStatus {
            if let fanError { throw fanError }
            return FanStatus(command: command, limits: FanLimits(minimum: 2000, maximum: 6000)!, rpm: 3000)
        }
        func fanStatus() async throws -> FanStatus { try await setFan(.automatic) }
        func setCharge(_ settings: ChargeSettings) async throws -> ChargeStatus {
            try await Task.sleep(nanoseconds: chargeDelay)
            if let chargeError { throw chargeError }
            applied.append(settings)
            status = ChargeStatus(settings: settings, activity: .atLimit)
            return status
        }
        func chargeToFullOnce(_ on: Bool) async throws -> ChargeStatus { status }
        func chargeStatus() async throws -> ChargeStatus { status }
        func powerReport() async throws -> PowerReport { PowerReport() }
        var lidAsked: [Bool] = []
        var lidError: Error?
        func setLid(_ staysAwake: Bool) async throws -> LidStatus {
            lidAsked.append(staysAwake)
            if let lidError { throw lidError }
            return LidStatus(isHeld: staysAwake)
        }
        func install() async throws {
            if let installs { return try installs() }
            await withCheckedContinuation { typing = $0 }
        }
        func uninstall() async throws { throw HelperInstaller.Failure.removalCancelled }
    }

    func testTheLidIsAskedForAndForgotten() async {
        fake.answers = HelperContract.version
        await model.check()
        let held = await model.setLid(true)
        XCTAssertTrue(held && model.isLidHeld && model.asksForLid)
        let released = await model.setLid(false)
        XCTAssertTrue(released)
        XCTAssertFalse(model.isLidHeld || model.asksForLid)
        XCTAssertEqual(fake.lidAsked, [true, false])
    }

    func testARefusedLidIsSaid() async {
        fake.answers = HelperContract.version
        await model.check()
        fake.lidError = HelperLink.Failure.refused("No.")
        let held = await model.setLid(true)
        XCTAssertFalse(held || model.isLidHeld)
        XCTAssertEqual(model.lidProblem, "No.")
    }

    func testWithoutAHelperTheLidIsNotAskedFor() async {
        await model.check()
        let held = await model.setLid(true)
        XCTAssertFalse(held || model.asksForLid)
        XCTAssertEqual(fake.lidAsked, [])
    }

    func testLettingTheLidGoIsNotForgottenDuringAnInstallation() async {
        fake.answers = HelperContract.version
        await model.check()
        await model.setLid(true)
        let installing = Task { await model.install() }
        while fake.typing == nil { await Task.yield() }
        let released = await model.setLid(false)
        XCTAssertFalse(released, "nobody said so")
        XCTAssertFalse(model.asksForLid, "or it would be renewed for ever")
        fake.typing?.resume()
        await installing.value
    }

    /// The helper is lost while the Mac is shut, staying awake ends, and only then
    /// is it back.
    func testAShutMacSleepsThoughTheHelperWasAwayWhenItEnded() async {
        fake.isInstalled = true
        fake.answers = HelperContract.version
        await model.check()
        var isSleepDisabled = false, sleeps = 0
        let debt = SleepDebt(
            isSleepDisabled: { isSleepDisabled }, owesSleep: { true },
            release: { [model, fake] in
                guard await model.setLid(false) else { return false }
                isSleepDisabled = fake.lidAsked.last != false
                return true
            },
            sleepNow: { sleeps += 1 }, now: { 0 },
            pause: { [model] _ in while !model.isReady { try? await Task.sleep(for: .milliseconds(10)) } })
        model.onLidHeld = { debt.held() }
        debt.hold()
        await model.setLid(true)
        isSleepDisabled = true

        fake.answers = nil
        fake.fanError = HelperLink.Failure.unreachable
        await model.refreshFan()
        XCTAssertFalse(model.isReady || model.asksForLid)
        debt.settle()
        fake.answers = HelperContract.version
        fake.fanError = nil
        await debt.task?.value
        XCTAssertEqual(sleeps, 1)
        XCTAssertEqual(fake.lidAsked, [true, false])
    }

    private let noFan = HelperLink.Failure.refused(HelperContract.noFan)
    private let fake = Fake()
    private lazy var model = HelperModel(connection: fake, retry: .milliseconds(50))

    func testAPageChangeDoesNotEndAnInstallation() async {
        await model.check()
        XCTAssertEqual(model.state, .missing)
        let installing = Task { await model.install() }
        while fake.typing == nil { await Task.yield() }
        await model.check()
        XCTAssertEqual(model.state, .working)
        await model.install()       // comes back at once, or this would never end
        await model.uninstall()
        XCTAssertEqual(model.state, .working)
        fake.answers = HelperContract.version
        fake.typing?.resume()
        await installing.value
        XCTAssertEqual(model.state, .ready)
    }

    /// Its own defaults, so that the ones of the installed app stay out of it.
    private func emptyDefaults() -> UserDefaults {
        let name = "WattDropAppTests"
        UserDefaults().removePersistentDomain(forName: name)
        return UserDefaults(suiteName: name)!
    }

    func testAnUpdatedAppBringsItsHelperAlong() async {
        fake.answers = HelperContract.version - 1
        fake.installs = { [fake] in fake.answers = HelperContract.version }
        await model.checkAfterLaunch(emptyDefaults())
        XCTAssertEqual(model.state, .ready)
        XCTAssertNil(model.problem)
    }

    func testWhoeverCancelsIsNotAskedAtEveryLaunch() async {
        let defaults = emptyDefaults()
        var asked = 0
        fake.answers = HelperContract.version - 1
        fake.installs = { asked += 1; throw HelperInstaller.Failure.cancelled }
        await model.checkAfterLaunch(defaults)
        XCTAssertEqual(model.state, .outdated)
        await HelperModel(connection: fake).checkAfterLaunch(defaults)
        XCTAssertEqual(asked, 1)
        await model.install()
        XCTAssertEqual(asked, 2, "the button still works")
    }

    /// Neither without a helper, which is a choice, nor with the right one.
    func testNothingIsAskedWithoutAnOldHelper() async {
        fake.installs = { XCTFail("asked for the password") }
        await model.checkAfterLaunch(emptyDefaults())
        XCTAssertEqual(model.state, .missing)
        fake.answers = HelperContract.version
        await model.checkAfterLaunch(emptyDefaults())
        XCTAssertEqual(model.state, .ready)
    }

    func testAMacWithoutAFanHasNoProblem() async {
        fake.answers = HelperContract.version
        fake.fanError = noFan
        await model.check()
        XCTAssertEqual(model.state, .ready)
        XCTAssertNil(model.fan)
        XCTAssertNil(model.problem)
    }

    func testAChargeLimitThatWorkedReportsNoOtherProblem() async {
        fake.answers = HelperContract.version
        await model.check()
        fake.fanError = HelperLink.Failure.timedOut
        fake.chargeDelay = 200_000_000
        async let refusal = model.setCharge(ChargeSettings(limit: 80)!)
        try? await Task.sleep(nanoseconds: 50_000_000)
        await model.refreshFan()
        let answer = await refusal
        XCTAssertNil(answer)
        XCTAssertEqual(model.charge?.settings?.limit, 80)
        XCTAssertNotNil(model.problem, "the fan's own is still there")
        fake.fanError = nil
        await model.refreshFan()
        XCTAssertNil(model.problem)
    }

    func testARefusalStaysUntilSomethingElseIsAsked() async {
        fake.answers = HelperContract.version
        await model.check()
        fake.chargeError = HelperLink.Failure.refused("No.")
        let answer = await model.setCharge(ChargeSettings(limit: 80)!)
        XCTAssertEqual(answer, "No.")
        await model.refreshCharge()
        XCTAssertEqual(model.problem, "No.")
        await model.setFan(.automatic)
        XCTAssertNil(model.problem)
    }

    func testAPassingFailureOfARenewalIsForgotten() async throws {
        fake.answers = HelperContract.version
        await model.check()
        await model.setFan(.fixed(rpm: 4000))
        fake.fanError = HelperLink.Failure.timedOut
        try await Task.sleep(for: .seconds(HelperContract.renewal + 0.5))
        XCTAssertNotNil(model.problem)
        XCTAssertTrue(model.holdsFan)
        fake.fanError = nil
        try await Task.sleep(for: .seconds(HelperContract.renewal))
        XCTAssertNil(model.problem)
        await model.setFan(.automatic)
    }

    func testAnInstalledHelperThatDoesNotAnswerIsAskedAgain() async throws {
        fake.isInstalled = true
        await model.check()
        XCTAssertEqual(model.state, .silent)
        fake.answers = HelperContract.version
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.state, .ready)
        XCTAssertNotNil(model.fan, "which is what brings a saved curve back")
        // Lost and found again.
        fake.answers = nil
        fake.fanError = HelperLink.Failure.unreachable
        await model.refreshFan()
        XCTAssertEqual(model.state, .silent)
        XCTAssertNil(model.fan)
        fake.answers = HelperContract.version
        fake.fanError = nil
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.state, .ready)
    }

    func testACancelledRemovalPutsTheLimitBackUnlessItWasReplaced() async {
        fake.answers = HelperContract.version
        fake.status = ChargeStatus(settings: ChargeSettings(limit: 60), activity: .atLimit)
        await model.check()
        await model.uninstall()
        XCTAssertEqual(fake.applied.map(\.limit), [60])
        fake.status = ChargeStatus(settings: ChargeSettings(limit: 60), activity: .atLimit, hasYielded: true)
        await model.uninstall()
        XCTAssertEqual(fake.applied.count, 1)
        XCTAssertNotNil(model.problem)
    }
}
