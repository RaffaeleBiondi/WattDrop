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
