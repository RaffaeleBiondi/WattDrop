import XCTest
@testable import WattDropKit

final class BatteryDiaryTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    /// Midnight.
    private let start = Date(timeIntervalSince1970: 1_798_416_000)

    private func at(_ hours: Double, _ percent: Double, plugged: Bool = false, cycles: Int? = nil) -> BatteryDiary.Reading {
        .init(date: start + hours * 3600, percent: percent, isPluggedIn: plugged, cycles: cycles)
    }

    private func diary(_ readings: [BatteryDiary.Reading]) -> BatteryDiary {
        var diary = BatteryDiary()
        for reading in readings { diary.add(reading, calendar: calendar) }
        return diary
    }

    func testDaysAddUpWhatWasDrawnAndPutBack() {
        let diary = diary([at(8, 90), at(10, 70), at(11, 85, plugged: true), at(20, 60), at(25, 55)])
        XCTAssertEqual(diary.days.map(\.drained), [45, 5])
        XCTAssertEqual(diary.days.map(\.charged), [15, 0])
        XCTAssertEqual(diary.days.map(\.start), [start, start + 86_400])
    }

    func testAChargeRunsFromTheLowestToTheHighestLevel() {
        let diary = diary([at(8, 22), at(8.5, 30, plugged: true), at(9, 100, plugged: true), at(12, 100), at(13, 95)])
        XCTAssertEqual(diary.charges, [.init(start: start + 8 * 3600, end: start + 9 * 3600, from: 22, to: 100)])
        XCTAssertEqual(diary.lastFull, start + 9 * 3600)
    }

    func testAGaugeThatWaversIsNotACharge() {
        let diary = diary([at(8, 64), at(8.1, 63), at(8.2, 64), at(8.3, 63), at(8.4, 64)])
        XCTAssertTrue(diary.charges.isEmpty)
        XCTAssertEqual(diary.days[0].drained, 1)
        XCTAssertEqual(diary.days[0].charged, 0)
    }

    func testToppingUpAPointIsNotACharge() {
        let diary = diary([at(8, 79, plugged: true), at(9, 80, plugged: true), at(10, 80)])
        XCTAssertTrue(diary.charges.isEmpty)
    }

    func testACablePulledOutForAMomentDoesNotSplitACharge() {
        let diary = diary([at(8, 30, plugged: true), at(9, 50, plugged: true), at(9.05, 50), at(9.1, 51, plugged: true),
                           at(10, 90, plugged: true)])
        XCTAssertEqual(diary.charges.map(\.from), [30])
        XCTAssertEqual(diary.charges.map(\.to), [90])
    }

    func testEachTripThroughARangeIsACharge() {
        let diary = diary([at(1, 70, plugged: true), at(2, 80, plugged: true), at(9, 70, plugged: true), at(10, 80, plugged: true)])
        XCTAssertEqual(diary.charges.map(\.from), [70, 70])
    }

    func testAChargeNobodySawIsStillOne() {
        let diary = diary([at(8, 30), at(14, 90)])
        XCTAssertEqual(diary.charges.map(\.to), [90])
        XCTAssertEqual(diary.days[0].charged, 60)
    }

    func testAPauseOfDaysIsLeftOut() {
        let diary = diary([at(8, 90), at(80, 20)])
        XCTAssertEqual(diary.days.map(\.drained), [0, 0])
    }

    func testACompletedCycleIsSeenAndTheNextOneMeasured() {
        var diary = diary([at(8, 90, cycles: 588), at(9, 80, cycles: 588)])
        XCTAssertNil(diary.lastCompletion)
        XCTAssertNil(diary.nextCycle)
        diary.add(at(10, 70, cycles: 589), calendar: calendar)
        XCTAssertEqual(diary.lastCompletion, .init(cycles: 589, after: start + 9 * 3600, before: start + 10 * 3600))
        diary.add(at(12, 45, cycles: 589), calendar: calendar)
        XCTAssertEqual(diary.nextCycle!, 0.25, accuracy: 1e-9)
    }

    func testAnotherBatteryStartsOver() {
        let diary = diary([at(8, 90, cycles: 900), at(9, 90, cycles: 901), at(30, 90, cycles: 1)])
        XCTAssertNil(diary.lastCompletion)
        XCTAssertEqual(diary.replaced, start + 30 * 3600)
        XCTAssertEqual(diary.days.compactMap(\.cycles), [1])
    }

    func testReadingsFromThePastAreIgnored() {
        var diary = diary([at(8, 90), at(9, 80)])
        let before = diary
        XCTAssertFalse(diary.add(at(7, 10), calendar: calendar))
        XCTAssertEqual(diary, before)
    }

    // MARK: a clock that was wrong

    private let month = 30.0 * 24

    func testCarriesOnAfterTheClockRanAhead() {
        var diary = diary([at(-20, 95), at(-10, 85), at(month, 80)])
        for i in 0..<20 { diary.add(at(8 + Double(i) / 10, 79 - Double(i)), calendar: calendar) }
        // Not the drop across the jump, which nobody can date.
        XCTAssertEqual(diary.days.map(\.drained), [10, 19])
        XCTAssertEqual(diary.days.map(\.start), [start - 86_400, start])
    }

    func testASmallStepBackLosesNothingAndCountsNothingTwice() {
        let diary = diary([at(8, 90), at(9, 80), at(8.99, 81), at(8.995, 79), at(9.1, 78), at(10, 70)])
        XCTAssertEqual(diary.days.map(\.drained), [20])
        XCTAssertTrue(diary.charges.isEmpty)
    }

    func testAStepBackOverMidnightKeepsTheDaysInOrder() {
        let diary = diary([at(20, 90), at(25, 80), at(23.9, 79), at(25.5, 75), at(49, 70)])
        XCTAssertEqual(diary.days.map(\.start), [start, start + 86_400, start + 2 * 86_400])
        XCTAssertEqual(diary.days.map(\.drained), [0, 15, 5])
    }

    func testAMacThatStartsInThePastLosesNoHistory() {
        let years = -20.0 * 365 * 24
        let history = [at(1, 30, cycles: 588), at(3, 100, plugged: true, cycles: 588), at(30, 60, cycles: 589), at(31, 50, cycles: 589)]
        let good = diary(history)
        var diary = good
        diary.add(at(years, 48, cycles: 589), calendar: calendar)
        diary.add(at(years + 1, 47, cycles: 589), calendar: calendar)
        XCTAssertEqual(diary.days.map(\.drained), [1])
        diary.add(at(60, 46, cycles: 589), calendar: calendar)
        diary.add(at(61, 44, cycles: 589), calendar: calendar)
        XCTAssertEqual(Array(diary.days.dropFirst().prefix(2)), good.days)
        XCTAssertEqual(diary.days.last?.drained, 2)
        XCTAssertEqual(diary.days.map(\.start), diary.days.map(\.start).sorted())
        XCTAssertEqual(diary.charges, good.charges)
        XCTAssertEqual(diary.lastFull, good.lastFull)
        XCTAssertEqual(diary.lastCompletion, good.lastCompletion)
        XCTAssertEqual(diary.nextCycle!, 0.13, accuracy: 1e-9)
        // The day left behind does not stretch the chart.
        let trend = CycleTrend(diary, cycles: 589, design: 1000, setUp: start - 86_400, now: start + 61 * 3600)
        XCTAssertEqual(trend?.seen.map(\.cycles), [588, 589, 589, 589])
    }

    func testABatteryReplacedWhileTheClockWasLostIsDatedOnceItIsBack() {
        let diary = diary([at(8, 90, cycles: 900), at(9, 80, cycles: 901), at(-90_000, 50, cycles: 1), at(80, 50, cycles: 1)])
        XCTAssertEqual(diary.replaced, start + 80 * 3600)
        XCTAssertNil(diary.lastCompletion)
        XCTAssertEqual(diary.days.map(\.cycles), [1, nil, 1])
    }

    func testAClockThatWasBehindIsALongPause() {
        let diary = diary([at(-month, 90), at(1 - month, 85), at(8, 60), at(9, 55)])
        XCTAssertEqual(diary.days.map(\.drained), [5, 5])
    }

    func testCyclesAndChargesSeenWhileTheClockRanAheadAreNotInTheFuture() {
        var diary = diary([at(7, 50, cycles: 588), at(month, 40, cycles: 589),
                           at(month + 1, 100, plugged: true, cycles: 589)])
        diary.add(at(9, 98, cycles: 589), calendar: calendar)
        XCTAssertEqual(diary.lastCompletion, .init(cycles: 589, after: start + 7 * 3600, before: start + 9 * 3600))
        XCTAssertNil(diary.lastFull)
        diary.add(at(10, 90, cycles: 589), calendar: calendar)
        diary.add(at(11, 85, cycles: 590), calendar: calendar)
        XCTAssertEqual(diary.lastCompletion, .init(cycles: 590, after: start + 10 * 3600, before: start + 11 * 3600))
        // The count can also go up over the correction itself.
        diary.add(at(month, 80, cycles: 590), calendar: calendar)
        diary.add(at(12, 75, cycles: 591), calendar: calendar)
        XCTAssertEqual(diary.lastCompletion, .init(cycles: 591, after: start, before: start + 12 * 3600))
    }

    func testTimeReachesTheWrongDayAndGoesOnFromIt() {
        var diary = diary([at(8, 90, cycles: 5), at(month, 80, cycles: 5), at(month + 1, 75, cycles: 5)])
        for i in 0...40 { diary.add(at(9 + Double(i) * 20, 70 - Double(i), cycles: 5 + i / 20), calendar: calendar) }
        XCTAssertEqual(Set(diary.days.map(\.start)).count, diary.days.count)
        XCTAssertEqual(diary.days.map(\.start), diary.days.map(\.start).sorted())
        XCTAssertEqual(diary.days.reduce(0) { $0 + $1.drained }, 45)
        XCTAssertEqual(diary.lastCompletion?.before, start + (9 + 40 * 20) * 3600)
    }

    func testTheClockGoingBackTwiceKeepsEveryDay() {
        let diary = diary([at(8, 90), at(9, 80), at(-1000, 70), at(-999, 69), at(-2000, 60), at(-1999, 58), at(33, 50), at(34, 49)])
        XCTAssertEqual(diary.days.map(\.drained), [2, 1, 10, 1])
        XCTAssertEqual(diary.days.map(\.start), diary.days.map(\.start).sorted())
    }

    func testComingPartOfTheWayBackBringsNothingFromTheFuture() {
        var diary = diary([at(8, 90, cycles: 5), at(100, 80, cycles: 5), at(200, 70, cycles: 6), at(-500, 60, cycles: 6),
                           at(110, 50, cycles: 6)])
        XCTAssertEqual(diary.lastCompletion?.before, start - 500 * 3600)
        diary.add(at(210, 40, cycles: 6), calendar: calendar)
        XCTAssertEqual(diary.lastCompletion, .init(cycles: 6, after: start + 100 * 3600, before: start + 200 * 3600))
    }

    func testAFileStuckInTheFutureLoadsAndRecovers() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = BatteryDiaryStore(directory: folder)
        // As written before the diary could tell.
        let now = start.timeIntervalSinceReferenceDate, ahead = now + 30 * 86_400
        try Data("""
        {"days":[{"start":\(now),"charged":0,"drained":12,"cycles":7},{"start":\(ahead),"charged":0,"drained":0,"cycles":7}],
        "charges":[],"hasImported":true,"isCharging":false,
        "last":{"date":\(ahead + 60),"level":80,"cycles":7,"cyclesDate":\(ahead + 60)}}
        """.utf8).write(to: store.file)
        var diary = store.load()
        XCTAssertEqual(diary.days.count, 2)
        diary.add(at(9, 60, cycles: 7), calendar: calendar)
        diary.add(at(10, 55, cycles: 7), calendar: calendar)
        XCTAssertEqual(diary.days.map(\.drained), [17])
        // What was set apart is still there after another launch.
        store.saveNow(diary)
        diary = BatteryDiaryStore(directory: folder).load()
        diary.add(at(month + 1, 50, cycles: 7), calendar: calendar)
        XCTAssertEqual(diary.days.map(\.drained), [17, 0])
        XCTAssertTrue(diary.hasImported)
    }

    // MARK: over the years

    func testTheTrendGoesFromTheFirstDayToTheDesignFigure() throws {
        let now = start, setUp = now - 60 * CycleTrend.month
        let trend = try XCTUnwrap(CycleTrend(BatteryDiary(), cycles: 600, design: 1000, setUp: setUp, now: now))
        XCTAssertEqual(trend.perMonth!, 10, accuracy: 1e-6)
        XCTAssertEqual(trend.reachesDesign!.timeIntervalSince(now), 40 * CycleTrend.month, accuracy: 1)
        XCTAssertEqual(trend.seen.map(\.cycles), [600])
    }

    func testANewMacHasNoPaceYet() throws {
        let trend = try XCTUnwrap(CycleTrend(BatteryDiary(), cycles: 3, design: 1000, setUp: start - 86_400 * 20, now: start))
        XCTAssertNil(trend.perMonth)
        XCTAssertNil(trend.reachesDesign)
        XCTAssertNil(CycleTrend(BatteryDiary(), cycles: nil, design: 1000, setUp: start, now: start))
    }

    // MARK: the log

    func testReadsEveryWayTheLogPutsIt() {
        let log = """
        Time stamp                Domain          Message
        2026-12-22 00:01:41 +0100 Sleep               \tEntering Sleep state due to 'Low Power Sleep':TCPKeepAlive=inactive Using Batt (Charge:1%) 59432 secs
        2026-12-22 00:03:00 +0100 Notification        \tDisplay is turned on
        2026-12-23 11:02:14 +0100 DarkWake            \tdue to wifibt SMC.OutboxNotEmpty/ Using BATT (Charge:18%) 5 secs
        2026-12-23 11:03:14 +0100 DarkWake            \tdue to wifibt SMC.OutboxNotEmpty/ Using BATT (Charge:18%) 5 secs
        2026-12-24 14:34:36 +0100 Assertions          \tSummary- [System: PrevIdle DeclUser kDisp] Using Batt(Charge: 5
        2026-12-28 08:32:21 +0100 Assertions          \tSummary- [System: PrevIdle] Using AC(Charge: 37)
        """
        let readings = PowerLog.readings(in: Data(log.utf8))
        XCTAssertEqual(readings.map(\.percent), [1, 18, 37])
        XCTAssertEqual(readings.map(\.isPluggedIn), [false, false, true])
        XCTAssertEqual(readings[2].date, Date(timeIntervalSince1970: 1_798_443_141))
    }

    // MARK: on disk

    func testComesBackFromDisk() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BatteryDiaryStore(directory: folder)
        XCTAssertEqual(store.load(), BatteryDiary())
        let diary = diary([at(8, 22, cycles: 5), at(9, 80, plugged: true, cycles: 6)])
        store.saveNow(diary)
        XCTAssertEqual(BatteryDiaryStore(directory: folder).load(), diary)
        let mode = try FileManager.default.attributesOfItem(atPath: store.file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        try Data("nonsense".utf8).write(to: store.file)
        XCTAssertEqual(BatteryDiaryStore(directory: folder).load(), BatteryDiary())
    }
}
