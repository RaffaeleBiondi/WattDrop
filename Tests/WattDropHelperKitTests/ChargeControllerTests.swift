import WattDropKit
import XCTest
@testable import WattDropHelperKit

/// macOS as the controller sees it: a limit that takes effect a little after it
/// is asked for.
private final class FakeLimit: ChargeLimitSetting {
    var limit: Int
    var isObeying = true
    var readError: ChargeError?
    var writeError: ChargeError?
    /// Reads that still give the old limit after a write.
    var lag = 0
    private var coming: Int?
    private(set) var writes: [Int] = []

    init(_ limit: Int) { self.limit = limit }

    func read() throws -> Int {
        if let readError { throw readError }
        if let next = coming {
            if lag > 0 { lag -= 1 } else { limit = next; coming = nil }
        }
        return limit
    }
    func write(_ percent: Int) throws {
        // It goes through all the same, only later.
        if writeError == .noAnswer { limit = percent }
        if let writeError { throw writeError }
        writes.append(percent)
        guard isObeying else { return }
        if lag > 0 { coming = percent } else { limit = percent }
    }
}

private final class FakeBattery: ChargeReadingSource {
    var reading: ChargeReading?
    init(_ reading: ChargeReading) { self.reading = reading }
    func read() -> ChargeReading? { reading }
}

private final class FakeStore: ChargeStoring {
    var record: ChargeRecord?
    var fails = false
    var isUnreadable = false
    func load() throws -> ChargeRecord? {
        if isUnreadable { throw ChargeError.noRecord }
        return record
    }
    func save(_ record: ChargeRecord) throws {
        if fails { throw ChargeError.noRecord }
        self.record = record
    }
    func remove() -> Bool {
        if fails { return false }
        record = nil
        return true
    }
}

private final class FakeWatch: CalibrationWatching {
    private(set) var looks: [Bool] = []
    private var answer: ((Bool) -> Void)?
    func look(afterAbsence: Bool, completion: @escaping @Sendable (Bool) -> Void) {
        looks.append(afterAbsence)
        answer = completion
    }
    func finish(_ isOne: Bool) { answer?(isOne) }
}

final class ChargeControllerTests: XCTestCase {
    private let limit = FakeLimit(80)
    private let battery = FakeBattery(
        ChargeReading(percent: 80, isCharging: false, externalPower: true, temperature: 30))
    private let store = FakeStore()
    private let watch = FakeWatch()
    private var time = Date(timeIntervalSince1970: 1_000_000)
    private var isAwake = true
    private lazy var controller = make()

    private func make() -> ChargeController {
        ChargeController(limiter: limit, battery: battery, store: store, watch: watch,
                         isAwake: { [unowned self] in isAwake }, restorePatience: 1,
                         now: { [unowned self] in time })
    }

    @discardableResult
    private func at(_ percent: Int, charging: Bool = false, cable: Bool = true, celsius: Double? = 30,
                    after seconds: TimeInterval = 30) -> ChargeStatus {
        time += seconds
        battery.reading = ChargeReading(percent: percent, isCharging: charging, externalPower: cable, temperature: celsius)
        controller.tick()
        return controller.status()
    }

    private func settings(_ limit: Int, from low: Int? = nil, heat: Double? = nil) -> ChargeSettings {
        ChargeSettings(limit: limit, resumeBelow: low, heatLimit: heat)!
    }

    // MARK: the limit

    func testDoesNothingUntilAsked() {
        at(50, charging: true)
        at(90)
        XCTAssertEqual(limit.writes, [])
        XCTAssertNil(store.record)
        XCTAssertNil(controller.status().settings)
        XCTAssertEqual(controller.status().registeredLimit, 80)
    }

    func testWritesOnlyWhenTheLimitChanges() throws {
        _ = try controller.apply(settings(60))
        for percent in stride(from: 80, to: 60, by: -1) { at(percent) }
        XCTAssertEqual(limit.writes, [60])
        _ = try controller.apply(settings(60))
        XCTAssertEqual(limit.writes, [60])
        _ = try controller.apply(settings(65))
        XCTAssertEqual(limit.writes, [60, 65])
    }

    func testLimitAlreadyInForceIsNotWritten() throws {
        let status = try controller.apply(settings(80))
        XCTAssertEqual(limit.writes, [])
        XCTAssertEqual(status.activity, .atLimit)
        XCTAssertEqual(store.record?.original, 80)
    }

    func testLimitBelowTheChargeDrains() throws {
        XCTAssertEqual(try controller.apply(settings(70)).activity, .drainingToLimit)
        XCTAssertEqual(at(75).activity, .drainingToLimit)
        XCTAssertEqual(at(70).activity, .atLimit)
        XCTAssertEqual(at(60, charging: true).activity, .chargingToLimit)
        XCTAssertEqual(at(60, cable: false).activity, .onBattery)
    }

    func testNoLimit() throws {
        XCTAssertEqual(try controller.apply(settings(100)).activity, .unlimited)
        XCTAssertEqual(limit.writes, [100])
    }

    func testMacOSGetsAMinuteToTakeTheLimit() throws {
        limit.isObeying = false
        XCTAssertNil(try controller.apply(settings(60)).problem)
        XCTAssertNil(at(80, after: 50).problem)
        let status = at(80, after: 20)
        XCTAssertNotNil(status.problem)
        XCTAssertEqual(status.registeredLimit, 80)
        XCTAssertEqual(status.activity, .atLimit, "only the limit macOS reports counts")
        // Late is still good.
        limit.limit = 60
        XCTAssertNil(at(80).problem)
        XCTAssertEqual(controller.status().activity, .drainingToLimit)
    }

    func testAskingAgainRepeatsARequestThatWasNotTaken() throws {
        limit.isObeying = false
        _ = try controller.apply(settings(60))
        at(80, after: 70)
        limit.isObeying = true
        _ = try controller.apply(settings(60))
        XCTAssertEqual(limit.writes, [60, 60])
        XCTAssertNil(at(80).problem)
    }

    func testAnotherProgramIsReportedAndNotFought() throws {
        _ = try controller.apply(settings(60))
        at(80)
        limit.limit = 90
        let status = at(80)
        XCTAssertNotNil(status.problem)
        XCTAssertEqual(status.registeredLimit, 90)
        XCTAssertEqual(status.activity, .chargingToLimit)
        for percent in 81...89 { at(percent, charging: true) }
        XCTAssertEqual(limit.writes, [60])
        // Not after a restart either.
        controller = make()
        at(89)
        XCTAssertEqual(limit.writes, [60])
        // Until asked again.
        XCTAssertNil(try controller.apply(settings(60)).problem)
        XCTAssertEqual(limit.writes, [60, 60])
    }

    func testAskingAgainAfterAnotherProgramWithoutARestart() throws {
        _ = try controller.apply(settings(60))
        at(80)
        limit.limit = 90
        XCTAssertNil(try controller.apply(settings(60)).problem, "not even noticed yet")
        XCTAssertEqual(limit.writes, [60, 60])
        XCTAssertNil(at(80).problem)
    }

    func testRestartSetsTheLimitAgainIfMacOSLostIt() throws {
        _ = try controller.apply(settings(60))
        at(70)
        limit.limit = 100
        controller = make()
        at(70)
        XCTAssertEqual(limit.writes, [60, 60])
    }

    /// There is only one limit, which is macOS's. Ours stands in its place until
    /// it is turned off.
    func testTurningTheLimitOffGivesMacOSItsOwnBack() throws {
        _ = try controller.apply(settings(60, from: 50))
        at(60)
        let off = try controller.apply(.macOSOwn()!)
        XCTAssertNil(off.settings)
        XCTAssertEqual(limit.limit, 80)
        at(62, charging: true)
        XCTAssertNil(store.record, "nothing of ours is left")
        // So that System Settings can be used without a word from here.
        limit.limit = 90
        XCTAssertNil(at(62).problem)
        XCTAssertEqual(limit.limit, 90)
        _ = try controller.apply(settings(60))
        _ = try controller.apply(.macOSOwn()!)
        XCTAssertEqual(limit.limit, 90, "the latest one")
    }

    func testTurningOffLeavesALimitSetInTheMeantime() throws {
        _ = try controller.apply(settings(60))
        at(60)
        limit.limit = 95
        at(60)
        XCTAssertNil(try controller.apply(.macOSOwn()!).problem)
        at(60)
        XCTAssertEqual(limit.limit, 95)
        XCTAssertNil(store.record)
    }

    func testTurningOffNothingChangesNothing() throws {
        limit.limit = 60
        XCTAssertNil(try controller.apply(.macOSOwn()!).settings)
        XCTAssertEqual(limit.writes, [])
        XCTAssertNil(store.record)
    }

    func testTheHeatPauseAloneGoesBackToMacOSsLimit() throws {
        battery.reading?.percent = 50
        _ = try controller.apply(.macOSOwn(heatLimit: 35)!)
        XCTAssertEqual(at(50, charging: true, celsius: 38).activity, .pausedForHeat)
        XCTAssertEqual(limit.limit, 50)
        XCTAssertEqual(at(50, celsius: 30, after: 400).activity, .chargingToLimit)
        XCTAssertEqual(limit.limit, 80)
        XCTAssertEqual(controller.status().limit, 80)
    }

    /// Up to version 2 a limit that was turned off stayed behind as 100%.
    func testAnOlderRecordOfALimitTurnedOffIsUndone() throws {
        limit.limit = 100
        store.record = try JSONDecoder().decode(ChargeRecord.self, from: Data(#"{"original":80,"settings":{"limit":100}}"#.utf8))
        controller = make()
        at(70)
        XCTAssertEqual(limit.limit, 80)
        at(70)
        XCTAssertNil(store.record)
    }

    // MARK: the range

    /// The Mac needs more than the adapter gives, again and again, with the
    /// cable in the whole time.
    func testSmallDipsAreNotToppedUp() throws {
        _ = try controller.apply(ChargeDefaults.standard)
        XCTAssertEqual(limit.limit, 80)
        for percent in stride(from: 79, through: 70, by: -1) {
            let status = at(percent)
            XCTAssertEqual(limit.limit, percent, "macOS would start charging, or drain")
            XCTAssertEqual(status.activity, .holdingInRange)
            XCTAssertNil(status.problem)
            // Several ticks in between change nothing.
            at(percent)
            at(percent)
        }
        XCTAssertEqual(limit.writes, Array(stride(from: 79, through: 70, by: -1)))

        XCTAssertEqual(at(69).activity, .chargingToLimit)
        XCTAssertEqual(limit.limit, 80)
        // And all the way up, without stopping inside the range.
        for percent in 70...79 { XCTAssertEqual(at(percent, charging: true).activity, .chargingToLimit) }
        XCTAssertEqual(limit.limit, 80)
        XCTAssertEqual(at(80).activity, .atLimit)
        at(79)
        XCTAssertEqual(limit.limit, 79)
    }

    func testAWaveringReadingIsNotFollowedUp() throws {
        _ = try controller.apply(ChargeDefaults.standard)
        for _ in 0..<10 { at(79); at(80); at(79) }
        for _ in 0..<10 { at(78); at(79) }
        XCTAssertEqual(limit.writes, [79, 78])
    }

    func testNeverRegistersLessThanTheCharge() throws {
        _ = try controller.apply(ChargeDefaults.standard)
        for percent in [80, 77, 77, 74, 71, 70, 69, 75, 80, 78] {
            at(percent, charging: percent == 75)
            XCTAssertGreaterThanOrEqual(limit.limit, percent)
        }
    }

    func testChargeInsideTheRangeIsHeldFromTheStart() throws {
        battery.reading?.percent = 75
        XCTAssertEqual(try controller.apply(ChargeDefaults.standard).activity, .holdingInRange)
        XCTAssertEqual(limit.writes, [75])
    }

    func testUnpluggedAndPluggedInAgain() throws {
        _ = try controller.apply(ChargeDefaults.standard)
        at(76, cable: false)
        XCTAssertEqual(limit.limit, 76, "ready before the cable is back")
        XCTAssertEqual(at(75).activity, .holdingInRange)
        XCTAssertEqual(limit.limit, 75)
        at(65, cable: false)
        at(65)
        XCTAssertEqual(limit.limit, 80)
        // Out and in again half way: it still goes to the limit.
        at(74, cable: false)
        XCTAssertEqual(at(74, charging: true).activity, .chargingToLimit)
        XCTAssertEqual(limit.limit, 80)
    }

    func testFillingSurvivesARestart() throws {
        _ = try controller.apply(ChargeDefaults.standard)
        at(65)
        at(74, charging: true)
        controller = make()
        XCTAssertEqual(at(74, charging: true).activity, .chargingToLimit)
        XCTAssertEqual(limit.limit, 80)
    }

    func testAboveTheRangeDrainsToTheLimitOnly() throws {
        battery.reading?.percent = 95
        XCTAssertEqual(try controller.apply(ChargeDefaults.standard).activity, .drainingToLimit)
        XCTAssertEqual(limit.limit, 80)
    }

    func testChargedWhileAsleepIsNotDrainedAgain() throws {
        _ = try controller.apply(ChargeDefaults.standard)
        at(73)
        controller.willSleep()
        battery.reading?.percent = 78
        controller.didWake()
        XCTAssertEqual(limit.limit, 78)
    }

    // MARK: heat

    func testHeatPausesAndResumes() throws {
        battery.reading?.percent = 50
        _ = try controller.apply(settings(80, heat: 35))
        XCTAssertEqual(at(50, charging: true, celsius: 35).activity, .chargingToLimit)
        XCTAssertEqual(at(51, charging: true, celsius: 35.1).activity, .pausedForHeat)
        XCTAssertEqual(limit.limit, 51)
        // Cool too soon, then long enough but not cool.
        XCTAssertEqual(at(51, celsius: 30, after: 60).activity, .pausedForHeat)
        XCTAssertEqual(at(51, celsius: 33.5, after: 300).activity, .pausedForHeat)
        XCTAssertEqual(at(51, celsius: 33).activity, .chargingToLimit)
        XCTAssertEqual(limit.writes, [51, 80])
    }

    func testHeatWithoutChargingIsNoPause() throws {
        _ = try controller.apply(settings(80, heat: 35))
        XCTAssertEqual(at(80, celsius: 40).activity, .atLimit)
        XCTAssertEqual(at(60, cable: false, celsius: 40).activity, .onBattery)
        XCTAssertEqual(limit.writes, [])
    }

    func testMacOSCannotHoldBelowTwenty() throws {
        battery.reading?.percent = 12
        _ = try controller.apply(settings(80, heat: 35))
        XCTAssertEqual(at(12, charging: true, celsius: 40).activity, .chargingToLimit)
        XCTAssertEqual(limit.limit, 20)
        XCTAssertEqual(at(20, celsius: 40).activity, .pausedForHeat)
    }

    func testUnknownTemperatureIsNoPauseAndSaysSo() throws {
        battery.reading?.percent = 50
        _ = try controller.apply(settings(80, heat: 35))
        let status = at(50, charging: true, celsius: nil)
        XCTAssertEqual(status.activity, .chargingToLimit)
        XCTAssertNotNil(status.problem)
        XCTAssertEqual(limit.writes, [])
    }

    func testSleepEndsAPause() throws {
        battery.reading?.percent = 50
        _ = try controller.apply(settings(80, heat: 35))
        at(50, charging: true, celsius: 38)
        XCTAssertEqual(limit.limit, 50)
        controller.willSleep()
        XCTAssertEqual(limit.limit, 80)
        at(50, charging: true, celsius: 38)
        XCTAssertEqual(limit.limit, 80, "nothing is changed half asleep")
        controller.didWake()
        XCTAssertEqual(limit.limit, 50)
    }

    // MARK: a full charge

    func testFullOnceStaysFullUntilUnplugged() throws {
        _ = try controller.apply(ChargeDefaults.standard)
        XCTAssertEqual(try controller.chargeToFullOnce(true).activity, .chargingToFullOnce)
        for percent in 81...99 { XCTAssertEqual(at(percent, charging: true).activity, .chargingToFullOnce) }
        XCTAssertEqual(watch.looks, [])
        // Not straight back down: it is wanted full when the cable comes out.
        for percent in [100, 100, 99, 100] { XCTAssertEqual(at(percent).activity, .fullOnce) }
        XCTAssertEqual(limit.writes, [100])
        at(99, cable: false)
        XCTAssertEqual(limit.writes, [100, 80])
        XCTAssertEqual(at(99).activity, .drainingToLimit)
    }

    func testFullOnceEndsWithTheCable() throws {
        _ = try controller.apply(settings(80))
        _ = try controller.chargeToFullOnce(true)
        at(90, cable: false)
        XCTAssertEqual(limit.writes, [100, 80])
        XCTAssertThrowsError(try controller.chargeToFullOnce(true))
        XCTAssertEqual(limit.writes, [100, 80])
    }

    func testFullOnceStillPausesForHeatAndCanBeCalledOff() throws {
        _ = try controller.apply(settings(80, heat: 35))
        _ = try controller.chargeToFullOnce(true)
        XCTAssertEqual(at(85, charging: true, celsius: 36).activity, .pausedForHeat)
        XCTAssertEqual(limit.limit, 85)
        XCTAssertEqual(at(85, celsius: 32, after: 400).activity, .chargingToFullOnce)
        XCTAssertEqual(try controller.chargeToFullOnce(false).activity, .drainingToLimit)
        XCTAssertEqual(limit.writes, [100, 85, 100, 80])
    }

    func testFullOnceWithoutSettingsLeavesNoTrace() throws {
        _ = try controller.chargeToFullOnce(true)
        XCTAssertEqual(limit.limit, 100)
        at(100)
        XCTAssertEqual(limit.limit, 100)
        at(100, cable: false)
        XCTAssertEqual(limit.limit, 80)
        at(100)
        XCTAssertNil(store.record)
        limit.limit = 90
        XCTAssertNil(at(100).problem)
    }

    // MARK: calibration

    func testCalibrationIsLookedForOnceAndConfirmed() throws {
        _ = try controller.apply(ChargeDefaults.standard)
        at(80)
        at(81, charging: true)
        XCTAssertEqual(watch.looks, [], "one percent is drift")
        at(82, charging: true)
        at(83, charging: true)
        at(84, charging: true)
        XCTAssertEqual(watch.looks, [false])
        XCTAssertNotEqual(controller.status().activity, .calibrating)
        watch.finish(true)
        let status = at(85, charging: true)
        XCTAssertEqual(status.activity, .calibrating)
        XCTAssertNil(status.problem)
        XCTAssertNotNil(status.lastCalibration)
        XCTAssertNotNil(store.record?.lastCalibration)
        XCTAssertEqual(at(100).activity, .calibrating)
        XCTAssertEqual(at(81).activity, .calibrating)
        XCTAssertEqual(at(80).activity, .atLimit)
        XCTAssertEqual(limit.writes, [])
        XCTAssertEqual(watch.looks.count, 1)
    }

    func testUnconfirmedIsNotCalledCalibration() throws {
        _ = try controller.apply(settings(80))
        at(80)
        at(82, charging: true)
        watch.finish(false)
        for percent in 83...100 { at(percent, charging: true) }
        XCTAssertEqual(watch.looks.count, 1)
        let status = controller.status()
        XCTAssertNotEqual(status.activity, .calibrating)
        XCTAssertNotNil(status.problem)
        XCTAssertNil(status.lastCalibration)
    }

    func testCalibratedWhileAsleep() throws {
        _ = try controller.apply(ChargeDefaults.standard)
        at(75)
        controller.willSleep()
        time += 8 * 3600
        battery.reading?.percent = 100
        controller.didWake()
        XCTAssertEqual(watch.looks, [true])
        watch.finish(true)
        XCTAssertEqual(at(99).activity, .calibrating)
        XCTAssertEqual(limit.limit, 80, "back to the limit, not to where it was held")
    }

    func testComingDownIsNoCalibration() throws {
        battery.reading?.percent = 95
        _ = try controller.apply(settings(80))
        for percent in stride(from: 95, to: 80, by: -1) { at(percent) }
        at(90, cable: false)
        at(90)
        XCTAssertEqual(watch.looks, [])
    }

    func testAnswerAfterTheCableCameOutIsIgnored() throws {
        _ = try controller.apply(settings(80))
        at(80)
        at(82, charging: true)
        at(82, cable: false)
        watch.finish(true)
        XCTAssertEqual(at(82).activity, .drainingToLimit)
    }

    // MARK: putting things back

    func testOriginalIsSavedOnceAndRestored() throws {
        limit.limit = 90
        _ = try controller.apply(settings(60))
        _ = try controller.apply(settings(50))
        controller = make()
        _ = try controller.apply(settings(40))
        XCTAssertEqual(store.record?.original, 90)
        XCTAssertTrue(controller.restoreOriginal())
        XCTAssertEqual(limit.limit, 90)
        XCTAssertNil(store.record)
        at(50)
        XCTAssertEqual(limit.limit, 90)
        XCTAssertNil(controller.status().settings)
    }

    func testRestoringNothing() {
        XCTAssertTrue(controller.restoreOriginal())
        XCTAssertEqual(limit.writes, [])
    }

    func testFailedRestoreKeepsTheRecord() throws {
        _ = try controller.apply(settings(60))
        limit.writeError = .notSaved
        XCTAssertFalse(controller.restoreOriginal())
        XCTAssertNotNil(store.record)
        limit.writeError = nil
        XCTAssertTrue(controller.restoreOriginal())
    }

    func testRestoreLeavesAnotherProgramsLimit() throws {
        _ = try controller.apply(settings(60))
        at(70)
        limit.limit = 95
        at(70)
        XCTAssertTrue(controller.restoreOriginal())
        XCTAssertEqual(limit.limit, 95)
        XCTAssertNil(store.record)
    }

    /// The next to ask would otherwise take our own limit for the original.
    func testRestoringWaitsUntilMacOSAgrees() throws {
        _ = try controller.apply(settings(50))
        limit.lag = 2
        XCTAssertTrue(controller.restoreOriginal())
        XCTAssertEqual(limit.limit, 80)
        _ = try controller.apply(settings(50))
        XCTAssertEqual(store.record?.original, 80)
        limit.isObeying = false
        XCTAssertFalse(controller.restoreOriginal())
        XCTAssertEqual(store.record?.original, 80)
    }

    func testAnotherProgramsLimitIsWhatAFullChargeAndARemovalReturnTo() throws {
        _ = try controller.apply(settings(50))
        at(70)
        limit.limit = 90
        at(70)
        _ = try controller.chargeToFullOnce(false)
        XCTAssertEqual(limit.limit, 90)
        _ = try controller.chargeToFullOnce(true)
        XCTAssertEqual(limit.limit, 100)
        at(80, cable: false)
        XCTAssertEqual(limit.limit, 90)

        _ = try controller.apply(settings(60))
        XCTAssertTrue(controller.restoreOriginal())
        XCTAssertEqual(limit.limit, 90)
    }

    // MARK: failures

    /// It may still go through, and then somebody has to know how to undo it.
    func testARequestWithoutAnAnswerIsNotForgotten() throws {
        limit.writeError = .noAnswer
        _ = try controller.apply(settings(50))
        XCTAssertEqual(store.record?.original, 80)
        limit.writeError = nil
        XCTAssertEqual(at(80).settings, settings(50))
        XCTAssertTrue(controller.restoreOriginal())
        XCTAssertEqual(limit.limit, 80)
    }

    func testASleepThatNeverCameIsForgotten() throws {
        _ = try controller.apply(settings(80, from: 70))
        controller.willSleep()
        isAwake = false
        at(75, after: 300)
        XCTAssertEqual(limit.writes, [], "a short wake during the night")
        isAwake = true
        at(75, after: 61)
        XCTAssertEqual(limit.writes, [75])
    }

    func testNothingChangesWithoutAWayBack() {
        store.fails = true
        XCTAssertThrowsError(try controller.apply(settings(60)))
        XCTAssertEqual(limit.writes, [])
        XCTAssertNil(controller.status().settings)
    }

    func testRefusedLimitLeavesTheOldSettings() throws {
        _ = try controller.apply(settings(60))
        limit.writeError = .notSaved
        XCTAssertThrowsError(try controller.apply(settings(50)))
        XCTAssertEqual(controller.status().settings?.limit, 60)
        XCTAssertEqual(store.record?.settings?.limit, 60)
    }

    func testRefusedFirstLimitLeavesNoRecord() {
        limit.writeError = .notSaved
        XCTAssertThrowsError(try controller.apply(settings(50)))
        XCTAssertNil(store.record)
    }

    func testMissingFrameworkIsSaidPlainly() {
        limit.readError = .unavailable
        XCTAssertThrowsError(try controller.apply(settings(60))) {
            XCTAssertEqual($0.localizedDescription, "A charge limit is not available on this macOS.")
        }
        XCTAssertEqual(controller.status().problem, "A charge limit is not available on this macOS.")
        XCTAssertNil(controller.status().registeredLimit)
    }

    func testNoBattery() {
        battery.reading = nil
        XCTAssertThrowsError(try controller.apply(settings(60)))
    }

    /// A preference that macOS did not notice must not leave the battery at the
    /// level of a pause for good.
    func testALostRequestIsRepeatedNowAndThen() throws {
        battery.reading?.percent = 50
        _ = try controller.apply(settings(80, heat: 35))
        at(50, charging: true, celsius: 38)
        limit.isObeying = false
        at(50, celsius: 30, after: 400)
        XCTAssertEqual(limit.writes, [50, 80])
        for _ in 0..<120 { at(50) }
        XCTAssertNotNil(controller.status().problem)
        XCTAssertLessThanOrEqual(limit.writes.count, 2 + 13, "an hour of trying")
        limit.isObeying = true
        for _ in 0..<12 { at(50) }
        XCTAssertEqual(limit.limit, 80)
        XCTAssertNil(controller.status().problem)
    }

    func testOneLowReadingDoesNotDrain() throws {
        _ = try controller.apply(ChargeDefaults.standard)
        at(80)
        at(72)
        for _ in 0..<5 { at(80) }
        XCTAssertEqual(limit.limit, 80)
        at(75)
        at(78)
        XCTAssertEqual(limit.limit, 78)
    }

    func testAnUnconfirmedCalibrationReturnsToTheLimit() throws {
        _ = try controller.apply(ChargeDefaults.standard)
        at(75)
        for percent in 76...100 { at(percent, charging: true); watch.finish(false) }
        at(100)
        XCTAssertEqual(limit.limit, 80)
    }

    func testAWrongReadingWhileHotDoesNotDrain() throws {
        battery.reading?.percent = 70
        _ = try controller.apply(settings(80, heat: 35))
        at(1, charging: true, celsius: 36)
        for _ in 0..<5 { at(70, celsius: 36) }
        XCTAssertEqual(limit.limit, 70)
        XCTAssertEqual(controller.status().activity, .pausedForHeat)
    }

    func testEndingLeavesTheChosenLimit() throws {
        battery.reading?.percent = 50
        _ = try controller.apply(settings(80, heat: 35))
        at(50, charging: true, celsius: 38)
        XCTAssertEqual(limit.limit, 50)
        controller.willEnd()
        XCTAssertEqual(limit.limit, 80)
        XCTAssertNotNil(store.record)

        battery.reading?.percent = 80
        controller = make()
        _ = try controller.apply(ChargeDefaults.standard)
        at(75)
        XCTAssertEqual(limit.limit, 75)
        controller.willEnd()
        XCTAssertEqual(limit.limit, 80)
        // And the next helper goes on where this one was.
        controller = make()
        at(75)
        XCTAssertEqual(limit.limit, 75)
    }

    func testEndingAfterAFailedRestoreTriesTheOriginalAgain() throws {
        limit.limit = 90
        _ = try controller.apply(ChargeDefaults.standard)
        at(75)
        limit.isObeying = false
        XCTAssertFalse(controller.restoreOriginal())
        at(73)
        XCTAssertEqual(limit.writes.last, 90, "not followed any further")
        limit.isObeying = true
        controller.willEnd()
        XCTAssertEqual(limit.limit, 90)
    }

    func testEndingWithoutAnythingInForceChangesNothing() throws {
        controller.willEnd()
        _ = try controller.apply(settings(60))
        limit.limit = 90
        controller.willEnd()
        XCTAssertEqual(limit.writes, [60])
    }

    func testARecordThatCannotBeReadDoesNotLeaveATemporaryLimit() throws {
        store.isUnreadable = true
        limit.limit = 50
        controller = make()
        at(50)
        XCTAssertEqual(limit.limit, 100)
        at(50)
        XCTAssertNil(store.record)
        XCTAssertNil(controller.status().settings)
        // One that a person can have chosen stays.
        limit.limit = 85
        controller = make()
        at(50)
        XCTAssertEqual(limit.limit, 85)
    }

    func testALimitOnlyAProgramCanHaveSetIsNotTheOriginal() throws {
        limit.limit = 50
        _ = try controller.apply(settings(80))
        XCTAssertEqual(controller.status().originalLimit, 100)
        XCTAssertTrue(controller.restoreOriginal())
        XCTAssertEqual(limit.limit, 100)
    }

    /// Set in System Settings since the last look, a moment before.
    func testAFreshLimitOfSystemSettingsIsRespected() throws {
        battery.reading?.percent = 50
        _ = try controller.apply(settings(80, heat: 35))
        at(50, charging: true, celsius: 38)
        limit.limit = 100
        controller.willSleep()
        XCTAssertEqual(limit.limit, 100)
        XCTAssertTrue(controller.status().hasYielded)

        controller.didWake()
        _ = try controller.apply(settings(60))
        at(50)
        limit.limit = 95
        XCTAssertTrue(controller.restoreOriginal())
        XCTAssertEqual(limit.limit, 95)
    }

    func testClockSetBackDoesNotKeepAPauseForever() throws {
        battery.reading?.percent = 50
        _ = try controller.apply(settings(80, heat: 35))
        at(50, charging: true, celsius: 38)
        XCTAssertEqual(at(50, celsius: 30, after: -86_400).activity, .chargingToLimit)
    }
}
