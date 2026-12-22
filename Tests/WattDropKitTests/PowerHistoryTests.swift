import XCTest
@testable import WattDropKit

final class PowerHistoryTests: XCTestCase {

    /// On a 5-minute boundary, so tests can place readings within a bucket.
    private let start = Date(timeIntervalSinceReferenceDate: 780_000_000)

    /// A machine using `load` watts, the balance going to or from the battery.
    private func reading(input: Double, battery: Double = 0, devices: Double = 0) -> PowerSnapshot {
        PowerSnapshot(
            adapterPower: input, batteryPower: battery, systemLoad: input - battery,
            devices: devices > 0
                ? [DevicePower(id: "p", name: "d", kind: .other, port: "1", watts: devices)] : []
        )
    }

    /// Feeds readings at the given seconds after `start`, both clocks agreeing.
    private func feed(_ history: inout PowerHistory, _ snapshot: PowerSnapshot,
                      at seconds: some Sequence<Double>) {
        for t in seconds { history.add(snapshot, at: t, wallClock: start + t) }
    }

    private func covered(_ history: PowerHistory, _ window: PowerHistory.Window = .tenMinutes) -> Double {
        history.totals(for: window).coveredSeconds
    }

    // MARK: energy

    /// Whatever the cadence, no energy may appear or disappear, and the three
    /// windows must tell the same story.
    func testEnergyEqualsTheIntegralOfIrregularReadings() {
        var history = PowerHistory()
        var t = 1.7, joules = 0.0
        history.add(reading(input: 40), at: t, wallClock: start + t)
        for i in 0..<60 {
            let step = [1.0, 3.0, 15.0, 1.13][i % 4]
            let watts = 40 + 30 * sin(Double(i))
            t += step
            joules += watts * step
            history.add(reading(input: watts), at: t, wallClock: start + t)
        }
        XCTAssertLessThan(t, 600)
        for window in PowerHistory.Window.allCases {
            let totals = history.totals(for: window)
            XCTAssertEqual(totals.input, joules / 3600, accuracy: 1e-6, "\(window)")
            XCTAssertEqual(totals.mac, joules / 3600, accuracy: 1e-6, "\(window)")
            XCTAssertEqual(totals.coveredSeconds, t - 1.7, accuracy: 1e-5, "\(window)")
        }
    }

    func testEachSeriesIsKeptApart() throws {
        var history = PowerHistory()
        feed(&history, reading(input: 60, battery: 20, devices: 10), at: stride(from: 0, through: 300, by: 5))
        let point = try XCTUnwrap(history.series(for: .oneHour).compactMap(\.watts).first)
        XCTAssertEqual(point.input, 60, accuracy: 1e-6)
        XCTAssertEqual(point.battery, 20, accuracy: 1e-6)
        XCTAssertEqual(point.devices, 10, accuracy: 1e-6)
        XCTAssertEqual(point.mac, 30, accuracy: 1e-6)
        let totals = history.totals(for: .oneHour)
        XCTAssertEqual(totals.input, 5, accuracy: 1e-6)
        XCTAssertEqual(totals.charged + totals.mac + totals.devices, totals.input, accuracy: 1e-6)
    }

    /// Averaging would call this a battery that did nothing.
    func testChargeAndDischargeInOneBucketDoNotCancel() throws {
        var history = PowerHistory()
        feed(&history, reading(input: 50, battery: 30), at: stride(from: 0, through: 120, by: 10))
        feed(&history, reading(input: 0, battery: -30), at: stride(from: 130, through: 240, by: 10))
        let totals = history.totals(for: .day)
        XCTAssertEqual(totals.charged, 1, accuracy: 1e-6)
        XCTAssertEqual(totals.discharged, 1, accuracy: 1e-6)
        let watts = try XCTUnwrap(history.series(for: .day).last?.watts)
        XCTAssertEqual(watts.battery, 0, accuracy: 1e-6)
    }

    func testASpanIsSharedAmongTheBucketsItCrosses() {
        var history = PowerHistory()
        history.add(reading(input: 10), at: 3, wallClock: start + 3)
        history.add(reading(input: 36), at: 17, wallClock: start + 17)
        // 3...17 touches four 5 s buckets, by 2, 5, 5 and 2 seconds.
        let points = history.series(for: .tenMinutes).suffix(4)
        for (point, seconds) in zip(points, [2.0, 5, 5, 2]) {
            XCTAssertEqual(point.watts?.input ?? -1, 36, accuracy: 1e-6)
            XCTAssertEqual(point.coveredSeconds, seconds, accuracy: 1e-6)
        }
    }

    // MARK: the ring

    func testWindowsHaveAFixedNumberOfOrderedPoints() {
        var history = PowerHistory()
        XCTAssertTrue(history.series(for: .day).isEmpty)
        feed(&history, reading(input: 20), at: stride(from: 0, through: 5000, by: 15))
        for (window, count) in [(PowerHistory.Window.tenMinutes, 120), (.oneHour, 120), (.day, 288)] {
            let points = history.series(for: window)
            XCTAssertEqual(points.count, count)
            for (a, b) in zip(points, points.dropFirst()) {
                XCTAssertEqual(b.date.timeIntervalSince(a.date), window.bucketWidth, accuracy: 1e-6)
            }
        }
    }

    func testADayOldReadingIsOverwritten() {
        var history = PowerHistory()
        feed(&history, reading(input: 100), at: stride(from: 0, through: 3600, by: 15))
        feed(&history, reading(input: 10), at: stride(from: 3615, through: 86_400 + 7260, by: 15))
        let totals = history.totals(for: .day)
        // Only the 10 W stretch is left: at most 24 h of it.
        XCTAssertEqual(totals.input, 10 * totals.coveredSeconds / 3600, accuracy: 1e-6)
        XCTAssertGreaterThan(totals.coveredSeconds, 86_400 - 301)
        XCTAssertLessThanOrEqual(totals.coveredSeconds, 86_400 + 1e-3)
        XCTAssertTrue(totals.isComplete)
        XCTAssertTrue(history.series(for: .day).allSatisfy { $0.watts != nil })
    }

    func testALongPauseEmptiesWhatItOutlasts() {
        var history = PowerHistory()
        feed(&history, reading(input: 20), at: stride(from: 0, through: 600, by: 10))
        history.interrupt()
        feed(&history, reading(input: 20), at: [600 + 7200])
        XCTAssertEqual(covered(history, .tenMinutes), 0)
        XCTAssertEqual(covered(history, .oneHour), 0)
        XCTAssertEqual(covered(history, .day), 600, accuracy: 1e-5)
        feed(&history, reading(input: 20), at: [600 + 7200 + 200_000])
        XCTAssertEqual(covered(history, .day), 0)
    }

    // MARK: gaps

    func testTheLongestOrdinarySpanCountsAndALongerOneIsAGap() {
        // A closed panel's 15 s timer may fire 30% late.
        XCTAssertGreaterThan(PowerHistory.maximumSpan, 19.5)
        XCTAssertLessThan(PowerHistory.maximumSpan, 30)

        var history = PowerHistory()
        feed(&history, reading(input: 20), at: [0, 19.5])
        XCTAssertEqual(covered(history), 19.5, accuracy: 1e-6)
        feed(&history, reading(input: 20), at: [79.5])
        XCTAssertEqual(covered(history), 19.5, accuracy: 1e-6)
        XCTAssertTrue(history.series(for: .tenMinutes).contains { $0.watts == nil })
        // Recording carries on from there.
        feed(&history, reading(input: 20), at: [84.5])
        XCTAssertEqual(covered(history), 24.5, accuracy: 1e-6)
    }

    func testAnInterruptionIsNotCoveredHoweverShort() {
        var history = PowerHistory()
        feed(&history, reading(input: 20), at: [0, 5])
        history.interrupt()
        feed(&history, reading(input: 20), at: [10, 15])
        XCTAssertEqual(covered(history), 10, accuracy: 1e-6)
        XCTAssertEqual(history.series(for: .tenMinutes).suffix(4).map { $0.watts == nil },
                       [false, true, false, true])
    }

    func testAnUnusableReadingLeavesAGapNotACorruptBucket() {
        var history = PowerHistory()
        feed(&history, reading(input: 20), at: [0, 5])
        feed(&history, reading(input: .nan), at: [10])
        feed(&history, reading(input: 20), at: [15, 20])
        XCTAssertEqual(covered(history), 10, accuracy: 1e-6)
        XCTAssertEqual(history.totals(for: .day).input, 20 * 10 / 3600, accuracy: 1e-6)
    }

    func testAMonotonicClockThatRestartsIsABreak() {
        var history = PowerHistory()
        history.add(reading(input: 20), at: 5000, wallClock: start)
        history.add(reading(input: 20), at: 5010, wallClock: start + 10)
        history.add(reading(input: 20), at: 3, wallClock: start + 20)
        history.add(reading(input: 20), at: 13, wallClock: start + 30)
        XCTAssertEqual(covered(history), 20, accuracy: 1e-6)
    }

    // MARK: the wall clock

    /// The readings were taken when they were taken: correcting the clock moves
    /// their labels, all together, and nothing else.
    func testMovingTheClockShiftsLabelsOnly() throws {
        for jump in [-7200.0, -40, 40, 7200, 200_000] {
            var history = PowerHistory()
            feed(&history, reading(input: 20), at: stride(from: 0, through: 100, by: 5))
            let before = history.series(for: .tenMinutes)
            for t in stride(from: 105.0, through: 200, by: 5) {
                history.add(reading(input: 40), at: t, wallClock: start + t + jump)
            }
            let points = history.series(for: .tenMinutes)
            XCTAssertEqual(covered(history), 200, accuracy: 1e-5, "\(jump)")
            XCTAssertEqual(history.totals(for: .day).input, (20.0 * 100 + 40 * 100) / 3600, accuracy: 1e-6)
            for (a, b) in zip(points, points.dropFirst()) {
                XCTAssertEqual(b.date.timeIntervalSince(a.date), 5, accuracy: 1e-6)
            }
            // The same first bucket, now labelled by the corrected clock.
            let old = try XCTUnwrap(before.first { $0.watts != nil })
            let new = try XCTUnwrap(points.first { $0.watts != nil })
            XCTAssertEqual(new.date.timeIntervalSince(old.date), jump, accuracy: 1e-6)
        }
    }

    /// NTP trims the clock by milliseconds all day. Following that would change
    /// every label, and redraw the whole chart, on each reading.
    func testSmallCorrectionsDoNotDisturbTheLabels() {
        var history = PowerHistory()
        feed(&history, reading(input: 20), at: [0, 5])
        let before = history.series(for: .day).map(\.date)
        history.add(reading(input: 20), at: 10, wallClock: start + 10.02)
        XCTAssertEqual(history.series(for: .day).map(\.date), before)
    }

    // MARK: totals

    func testCompletenessForgivesOnlyTheBucketStillFilling() {
        var history = PowerHistory()
        feed(&history, reading(input: 20), at: stride(from: 0, through: 580, by: 5))
        XCTAssertFalse(history.totals(for: .tenMinutes).isComplete)
        feed(&history, reading(input: 20), at: stride(from: 585, through: 1202, by: 5))
        XCTAssertTrue(history.totals(for: .tenMinutes).isComplete)
        XCTAssertFalse(history.totals(for: .oneHour).isComplete)
    }

    /// The store saves only when this moves.
    func testTheChangeCountFollowsRecordedTimeOnly() {
        var history = PowerHistory()
        let empty = history.changeCount
        feed(&history, reading(input: 20), at: [0])
        XCTAssertEqual(history.changeCount, empty)
        feed(&history, reading(input: 20), at: [5])
        XCTAssertNotEqual(history.changeCount, empty)
    }
}
