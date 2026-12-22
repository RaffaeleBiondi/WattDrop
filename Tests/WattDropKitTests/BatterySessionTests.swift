import XCTest
@testable import WattDropKit

final class BatterySessionTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func reading(plugged: Bool, wh: Double?) -> PowerSnapshot {
        PowerSnapshot(externalConnected: plugged, remainingWh: wh)
    }

    func testMeasuresFromUnpluggingToPluggingIn() throws {
        var tracker = BatterySessionTracker()
        XCTAssertFalse(tracker.add(reading(plugged: true, wh: 60), at: t0))
        XCTAssertTrue(tracker.add(reading(plugged: false, wh: 60), at: t0))
        XCTAssertFalse(tracker.add(reading(plugged: false, wh: 44), at: t0 + 7200))

        var summary = try XCTUnwrap(tracker.session?.summary(at: t0 + 7200))
        XCTAssertFalse(summary.isOver)
        XCTAssertFalse(summary.startedUnseen)
        XCTAssertEqual(summary.usedWh, 16, accuracy: 1e-9)
        XCTAssertEqual(summary.averageWatts, 8, accuracy: 1e-9)

        XCTAssertTrue(tracker.add(reading(plugged: true, wh: 44), at: t0 + 7200))
        XCTAssertFalse(tracker.add(reading(plugged: true, wh: 60), at: t0 + 9000))
        summary = try XCTUnwrap(tracker.session?.summary(at: t0 + 9000))
        XCTAssertTrue(summary.isOver)
        XCTAssertEqual(summary.seconds, 7200)
        XCTAssertEqual(summary.usedWh, 16, accuracy: 1e-9)
    }

    func testSaysWhenTheStartWasMissed() {
        var tracker = BatterySessionTracker()
        tracker.add(reading(plugged: false, wh: 50), at: t0)
        XCTAssertEqual(tracker.session?.startedUnseen, true)
    }

    func testGoesOnAcrossARestart() {
        let saved = BatterySession(start: t0, startWh: 60, end: nil, latestWh: 60, startedUnseen: false)
        var tracker = BatterySessionTracker(saved: saved)
        tracker.add(reading(plugged: false, wh: 50), at: t0 + 3600)
        XCTAssertEqual(tracker.session?.start, t0)
        XCTAssertEqual(tracker.session?.latestWh, 50)
    }

    /// Either way the cable was in while nobody was looking.
    func testDropsASavedSessionThatCannotBeTrusted() {
        let saved = BatterySession(start: t0, startWh: 60, end: nil, latestWh: 40, startedUnseen: false)
        var plugged = BatterySessionTracker(saved: saved)
        XCTAssertTrue(plugged.add(reading(plugged: true, wh: 55), at: t0 + 3600))
        XCTAssertNil(plugged.session)

        var fuller = BatterySessionTracker(saved: saved)
        XCTAssertTrue(fuller.add(reading(plugged: false, wh: 55), at: t0 + 3600))
        XCTAssertEqual(fuller.session?.start, t0 + 3600)
    }

    func testSaysNothingTooEarlyOrTooLate() {
        var s = BatterySession(start: t0, startWh: 60, end: nil, latestWh: 59.9, startedUnseen: false)
        XCTAssertNil(s.summary(at: t0 + 30))
        XCTAssertNotNil(s.summary(at: t0 + 90))
        s.end = t0 + 90
        XCTAssertNil(s.summary(at: t0 + 90 + 86_401))
    }

    func testAMissingCapacityChangesNothing() {
        var tracker = BatterySessionTracker()
        XCTAssertFalse(tracker.add(reading(plugged: false, wh: nil), at: t0))
        XCTAssertNil(tracker.session)
    }
}

final class ChargeEstimateTests: XCTestCase {
    func testTimesAtTheCurrentRate() throws {
        let e = try XCTUnwrap(ChargeEstimate(percent: 50, fullWh: 60, watts: 30))
        XCTAssertEqual(try XCTUnwrap(e.toEighty), 2160, accuracy: 1e-6)
        XCTAssertEqual(e.toFull, 3600, accuracy: 1e-6)
        XCTAssertNil(ChargeEstimate(percent: 85, fullWh: 60, watts: 30)?.toEighty)
    }

    func testNothingToSayWithoutACharge() {
        XCTAssertNil(ChargeEstimate(percent: 50, fullWh: 60, watts: 0.5))
        XCTAssertNil(ChargeEstimate(percent: 100, fullWh: 60, watts: 30))
        XCTAssertNil(ChargeEstimate(percent: 50, fullWh: nil, watts: 30))
    }
}

final class AwakeHoldersTests: XCTestCase {
    private func assertion(_ pid: Int, _ process: String, _ kind: String, since: Double = 0,
                           onBehalfOf other: Int? = nil, resources: [String] = [], level: Int = 255) -> [String: Any] {
        var a: [String: Any] = [
            "AssertPID": pid, "Process Name": process, "AssertionTrueType": kind, "AssertLevel": level,
            "AssertStartWhen": Date(timeIntervalSince1970: since), "ResourcesUsed": resources]
        a["AssertionOnBehalfOfPID"] = other
        return a
    }
    private let names: [Int32: String] = [10: "VLC", 20: "caffeinate", 21: "caffeinate", 30: "Zoom"]

    func testNamesWhoeverIsBehindTheRequest() {
        let out = AwakeHolders.holders(in: [
            assertion(754, "coreaudiod", "PreventUserIdleSystemSleep", since: 5, onBehalfOf: 30, resources: ["audio-in", "Mic"]),
            assertion(754, "coreaudiod", "PreventUserIdleSystemSleep", since: 3, onBehalfOf: 10, resources: ["audio-out", "Speaker"]),
            assertion(10, "VLC", "PreventUserIdleDisplaySleep", since: 9),
        ]) { self.names[$0] ?? "?" }
        XCTAssertEqual(out.map(\.name), ["VLC", "Zoom"])
        XCTAssertEqual(out.map(\.reason), [.display, .microphone])
        XCTAssertEqual(out[0].since, Date(timeIntervalSince1970: 3))
    }

    func testOneRowForSeveralCopiesOfATool() {
        let out = AwakeHolders.holders(in: [
            assertion(20, "caffeinate", "PreventUserIdleSystemSleep"),
            assertion(21, "caffeinate", "PreventUserIdleSystemSleep"),
        ]) { self.names[$0] ?? "?" }
        XCTAssertEqual(out.count, 1)
    }

    func testLeavesOutWhatDoesNotPreventSleep() {
        XCTAssertTrue(AwakeHolders.holders(in: [
            assertion(556, "powerd", "PreventUserIdleSystemSleep"),
            assertion(614, "WindowServer", "UserIsActive"),
            assertion(10, "VLC", "PreventUserIdleSystemSleep", level: 0),
        ]) { _ in "x" }.isEmpty)
    }
}
