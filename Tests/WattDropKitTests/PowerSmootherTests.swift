import XCTest
@testable import WattDropKit

/// A reading that obeys conservation of energy by construction.
private func reading(adapter: Double, battery: Double, connected: Bool = true) -> PowerSnapshot {
    PowerSnapshot(externalConnected: connected, adapterPower: adapter,
                  batteryPower: battery, systemLoad: adapter - battery)
}

private func imbalance(_ s: PowerSnapshot) -> Double {
    s.adapterPower - s.batteryPower - s.systemLoad
}

final class PowerSmootherTests: XCTestCase {

    /// With nothing to blend from, the first reading is the truth.
    func testFirstReadingPassesThrough() {
        var smoother = PowerSmoother()
        let first = reading(adapter: 40, battery: 10)
        XCTAssertEqual(smoother.smooth(first, at: 1000), first)
    }

    /// The feel the panel was tuned to: 35% of the way there after a second.
    func testOneSecondMovesThirtyFivePercent() {
        var smoother = PowerSmoother()
        _ = smoother.smooth(reading(adapter: 40, battery: 10), at: 0)
        let out = smoother.smooth(reading(adapter: 50, battery: 0), at: 1)
        XCTAssertEqual(out.adapterPower, 43.5, accuracy: 1e-9)
        XCTAssertEqual(out.batteryPower, 6.5, accuracy: 1e-9)
        XCTAssertEqual(out.systemLoad, 37, accuracy: 1e-9)
    }

    /// An extra event-driven read must not hurry the numbers along.
    func testTwoHalfStepsEqualOneWholeStep() {
        let start = reading(adapter: 40, battery: 10)
        let target = reading(adapter: 50, battery: 0)
        var whole = PowerSmoother()
        _ = whole.smooth(start, at: 0)
        var halves = PowerSmoother()
        _ = halves.smooth(start, at: 0)
        _ = halves.smooth(target, at: 0.5)

        let a = whole.smooth(target, at: 1)
        let b = halves.smooth(target, at: 1)
        XCTAssertEqual(a.adapterPower, b.adapterPower, accuracy: 1e-9)
        XCTAssertEqual(a.batteryPower, b.batteryPower, accuracy: 1e-9)
        XCTAssertEqual(a.systemLoad, b.systemLoad, accuracy: 1e-9)
    }

    /// After 15 s in the background the old value says nothing about now.
    func testLongGapNearlyPassesThrough() {
        var smoother = PowerSmoother()
        _ = smoother.smooth(reading(adapter: 40, battery: 10), at: 0)
        let out = smoother.smooth(reading(adapter: 50, battery: 0), at: 15)
        XCTAssertEqual(out.adapterPower, 50, accuracy: 0.05)
        XCTAssertEqual(out.systemLoad, 50, accuracy: 0.05)
    }

    /// Two reads at one instant, or a caller whose times run backwards, must
    /// not extrapolate away from both readings.
    func testNoElapsedTimeHoldsTheOldValue() {
        var smoother = PowerSmoother()
        _ = smoother.smooth(reading(adapter: 40, battery: 10), at: 10)
        XCTAssertEqual(smoother.smooth(reading(adapter: 50, battery: 0), at: 10).adapterPower, 40)
        XCTAssertEqual(smoother.smooth(reading(adapter: 50, battery: 0), at: 5).adapterPower, 40)
    }

    /// Plugging in moves the flows by different amounts: here only two of the
    /// three pass the snap threshold. Snapping each on its own left the diagram
    /// with ribbons that did not add up for several seconds.
    func testPluggingInKeepsTheFlowsBalanced() {
        var smoother = PowerSmoother()
        _ = smoother.smooth(reading(adapter: 0, battery: -15, connected: false), at: 0)
        for second in 1...10 {
            let out = smoother.smooth(reading(adapter: 60, battery: 30), at: TimeInterval(second))
            XCTAssertEqual(imbalance(out), 0, accuracy: 1e-9, "after \(second) s")
            XCTAssertEqual(out.adapterPower, 60, accuracy: 1e-9)
        }
    }

    /// The same jump without a cable event, so the threshold alone decides.
    func testLargeJumpSnapsAllThreeFlows() {
        var smoother = PowerSmoother()
        _ = smoother.smooth(reading(adapter: 0, battery: -15), at: 0)
        let fresh = reading(adapter: 60, battery: 30)
        XCTAssertEqual(smoother.smooth(fresh, at: 1), fresh)
    }

    /// A pulled cable delivers nothing, at once - even from a small adapter,
    /// whose loss is well inside the range that would otherwise be blended.
    func testUnpluggingDropsTheAdapterAtOnce() {
        for before in [reading(adapter: 60, battery: 30), reading(adapter: 18, battery: 2)] {
            var smoother = PowerSmoother()
            _ = smoother.smooth(before, at: 0)
            for second in 1...10 {
                let out = smoother.smooth(reading(adapter: 0, battery: -15, connected: false),
                                          at: TimeInterval(second))
                XCTAssertEqual(out.adapterPower, 0)
                XCTAssertEqual(imbalance(out), 0, accuracy: 1e-9)
            }
        }
    }

    /// Everything that is not a flow comes from the fresh reading.
    func testOnlyTheFlowsAreSmoothed() {
        var smoother = PowerSmoother()
        _ = smoother.smooth(.sample, at: 0)
        var fresh = PowerSnapshot.sample
        fresh.percent = 12
        fresh.temperature = 41
        fresh.remainingWh = 8
        fresh.adapterPower += 5
        fresh.systemLoad += 5
        var out = smoother.smooth(fresh, at: 1)
        XCTAssertNotEqual(out.adapterPower, fresh.adapterPower)
        out.adapterPower = fresh.adapterPower
        out.batteryPower = fresh.batteryPower
        out.systemLoad = fresh.systemLoad
        XCTAssertEqual(out, fresh)
    }

    private func feeding(_ watts: [String: Double], adapter: Double = 40) -> PowerSnapshot {
        var s = reading(adapter: adapter, battery: 10)
        s.devices = watts.sorted { $0.key < $1.key }.map {
            DevicePower(id: $0.key, name: $0.key, kind: .other, port: $0.key, watts: $0.value)
        }
        return s
    }

    /// Devices are part of the load, so they move at its pace.
    func testDevicesAreSmoothedLikeTheFlows() {
        var smoother = PowerSmoother()
        _ = smoother.smooth(feeding(["a": 10, "b": 2]), at: 0)
        var fresh = feeding(["a": 20, "b": 2], adapter: 50)
        fresh.devices.reverse()
        fresh.devices[1].name = "iPhone"
        let out = smoother.smooth(fresh, at: 1)
        XCTAssertEqual(out.devices.map(\.id), ["b", "a"], "matched by id, not by place")
        XCTAssertEqual(out.devices[0].watts, 2, accuracy: 1e-9)
        XCTAssertEqual(out.devices[1].watts, 13.5, accuracy: 1e-9)
        XCTAssertEqual(out.devices[1].name, "iPhone")
        XCTAssertEqual(imbalance(out), 0, accuracy: 1e-9)
    }

    /// The Mac's own share must not swell for the seconds a new device would
    /// take to glide in.
    func testADeviceComingOrGoingSnapsEverything() {
        let changes: [(before: [String: Double], after: [String: Double])] = [
            ([:], ["a": 4]), (["a": 4], [:]), (["a": 4], ["b": 4]),
        ]
        for (before, after) in changes {
            var smoother = PowerSmoother()
            _ = smoother.smooth(feeding(before), at: 0)
            let fresh = feeding(after, adapter: 44)
            XCTAssertEqual(smoother.smooth(fresh, at: 1), fresh)
        }
    }

    func testSmoothedDevicesStayWithinTheLoad() {
        var smoother = PowerSmoother()
        _ = smoother.smooth(feeding(["a": 30], adapter: 40), at: 0)     // all of a 30 W load
        for second in 1...10 {
            let out = smoother.smooth(feeding(["a": 12], adapter: 22), at: TimeInterval(second))
            XCTAssertLessThanOrEqual(out.devices[0].watts, out.systemLoad + 1e-9)
        }
    }

    /// After waking, the reading from before sleep must not be blended in.
    func testResetForgetsTheLastReading() {
        var smoother = PowerSmoother()
        _ = smoother.smooth(reading(adapter: 40, battery: 10), at: 0)
        smoother.reset()
        let fresh = reading(adapter: 50, battery: 0)
        XCTAssertEqual(smoother.smooth(fresh, at: 0.1), fresh)
    }
}
