import XCTest
@testable import WattDropKit

final class HardwareBreakdownTests: XCTestCase {

    private let processes = ProcessCPUPower(performanceWatts: 9, efficiencyWatts: 1)

    private func energy(
        cpu: Double? = nil, p: Double? = nil, e: Double? = nil,
        gpu: Double? = nil, ane: Double? = nil, memory: Double? = nil
    ) -> EnergyReadings {
        EnergyReadings(cpuCounter: cpu == nil ? .frozen : .working, cpu: cpu, performanceCores: p,
                       efficiencyCores: e, gpu: gpu, neuralEngine: ane, memory: memory)
    }

    private func watts(_ b: HardwareBreakdown, _ c: HardwareComponent) -> Double? {
        b.rows.first { $0.component == c }?.watts
    }

    /// macOS 27: the GPU counter and the user's own processes are all there is.
    func testPartialCPUWhenTheCounterIsFrozen() throws {
        let b = HardwareBreakdown(macLoad: 40, energy: energy(gpu: 2), processes: processes)
        XCTAssertEqual(b.rows.map(\.component), [.cpu, .gpu, .unattributed])
        let cpu = b.rows[0]
        XCTAssertEqual(cpu.provenance, .partial)
        XCTAssertEqual(cpu.watts, 10, accuracy: 1e-9)
        XCTAssertEqual(cpu.share, 0.25, accuracy: 1e-9)
        XCTAssertEqual(cpu.split, .init(performanceWatts: 9, efficiencyWatts: 1))
        XCTAssertEqual(b.rows[1].provenance, .measured)
        XCTAssertEqual(watts(b, .unattributed)!, 28, accuracy: 1e-9)
        XCTAssertEqual(b.unavailable, [.neuralEngine, .ssd, .wifi, .bluetooth])
        XCTAssertEqual(b.unidentified, [.memory, .display])
        XCTAssertFalse(b.isScaled)
    }

    func testWholeCPUReplacesTheProcessCounters() {
        let b = HardwareBreakdown(
            macLoad: 40, energy: energy(cpu: 16, p: 12, e: 4, gpu: 2, ane: 0, memory: 1), processes: processes)
        XCTAssertEqual(b.rows.map(\.component), [.cpu, .gpu, .neuralEngine, .memory, .unattributed])
        XCTAssertEqual(b.rows[0].provenance, .measured)
        XCTAssertEqual(b.rows[0].watts, 16, accuracy: 1e-9)
        XCTAssertEqual(b.rows[0].split, .init(performanceWatts: 12, efficiencyWatts: 4))
        // A real zero is a reading and keeps its row.
        XCTAssertEqual(watts(b, .neuralEngine), 0)
        XCTAssertEqual(b.unavailable, [.ssd, .wifi, .bluetooth])
        XCTAssertEqual(b.unidentified, [.display])
        XCTAssertEqual(watts(b, .unattributed)!, 21, accuracy: 1e-9)
    }

    func testNothingReadable() {
        let b = HardwareBreakdown(macLoad: 40, energy: nil, processes: nil)
        XCTAssertEqual(b.rows.map(\.component), [.unattributed])
        XCTAssertEqual(b.rows[0].share, 1, accuracy: 1e-9)
        XCTAssertEqual(b.unavailable, [.cpu, .gpu, .neuralEngine, .ssd, .wifi, .bluetooth])
    }

    /// Sensors read a moment apart can add up to more than the load. The parts
    /// shrink together so they still fill it exactly.
    func testExcessIsScaledToTheLoad() {
        let b = HardwareBreakdown(macLoad: 10, energy: energy(gpu: 10), processes: processes)
        XCTAssertTrue(b.isScaled)
        XCTAssertEqual(watts(b, .cpu)!, 5, accuracy: 1e-9)
        XCTAssertEqual(watts(b, .gpu)!, 5, accuracy: 1e-9)
        XCTAssertEqual(b.rows[0].split!.performanceWatts, 4.5, accuracy: 1e-9)
        XCTAssertEqual(watts(b, .unattributed), 0)
    }

    func testRowsAlwaysAddUpToTheLoad() {
        for load in [0.001, 0.3, 7, 12, 40, 200] {
            for gpu in [0, 0.05, 6, 90] {
                let b = HardwareBreakdown(macLoad: load, energy: energy(gpu: gpu), processes: processes)
                XCTAssertEqual(b.rows.reduce(0) { $0 + $1.watts }, load, accuracy: 1e-9)
                XCTAssertEqual(b.rows.reduce(0) { $0 + $1.share }, 1, accuracy: 1e-9)
                XCTAssertTrue(b.rows.allSatisfy { $0.watts >= 0 && $0.share >= 0 && $0.share <= 1 })
            }
        }
    }

    /// With no load to divide there is nothing to say, not a list of zeros.
    func testNoLoadHasNoRows() {
        for load in [0, -3, .nan, .infinity] as [Double] {
            XCTAssertTrue(HardwareBreakdown(macLoad: load, energy: energy(gpu: 2), processes: processes).rows.isEmpty)
        }
    }

    func testNonsenseReadingsAreUnavailable() {
        let b = HardwareBreakdown(macLoad: 40, energy: energy(cpu: .nan, gpu: -1, ane: .infinity), processes: nil)
        XCTAssertEqual(b.rows.map(\.component), [.unattributed])
        XCTAssertEqual(b.unavailable, [.cpu, .gpu, .neuralEngine, .ssd, .wifi, .bluetooth])
    }

    func testFansPassThroughWithoutWatts() {
        let fans = [FanReading(rpm: 2317), FanReading(rpm: 0)]
        let b = HardwareBreakdown(macLoad: 40, energy: nil, processes: nil, fans: fans)
        XCTAssertEqual(b.fans, fans)
        XCTAssertEqual(watts(b, .unattributed)!, 40, accuracy: 1e-9)
    }

    func testVerifiedSensorsGetTheirRows() {
        let b = HardwareBreakdown(
            macLoad: 40, energy: energy(gpu: 2), processes: processes, sensors: [.display: 3, .memory: 1])
        XCTAssertEqual(b.rows.map(\.component), [.cpu, .gpu, .memory, .display, .unattributed])
        XCTAssertTrue(b.unidentified.isEmpty)
        XCTAssertEqual(watts(b, .unattributed)!, 24, accuracy: 1e-9)
    }
}

final class PowerSensorTests: XCTestCase {

    /// The candidates are recorded but proved for no Mac, so nothing may read
    /// them. Whoever fills this table has to change this test, and say why.
    func testNoSensorIsVerifiedYet() {
        XCTAssertTrue(PowerSensor.verified.isEmpty)
        XCTAssertEqual(PowerSensor.candidates.map(\.key), ["PBLR", "PZD1"])
        for model in ["Mac17,2", "Mac14,7", ""] {
            XCTAssertTrue(PowerSensor.usable(on: model).isEmpty)
        }
    }

    /// Meaning is proved one model at a time: keys are reused between them.
    func testVerificationIsPerModel() {
        let sensor = PowerSensor(component: .display, key: "PBLR", model: "Mac17,2")
        XCTAssertEqual(PowerSensor.usable(on: "Mac17,2", from: [sensor]), [sensor])
        XCTAssertTrue(PowerSensor.usable(on: "Mac16,1", from: [sensor]).isEmpty)
    }
}

final class HardwareFormatTests: XCTestCase {

    func testWatts() {
        XCTAssertEqual(HardwareFormat.watts(11.28), "11.3 W")
        XCTAssertEqual(HardwareFormat.watts(0.05), "0.1 W")
        // A small reading is not nothing.
        XCTAssertEqual(HardwareFormat.watts(0.03), "<0.1 W")
        XCTAssertEqual(HardwareFormat.watts(0), "0 W")
    }

    func testPercent() {
        XCTAssertEqual(HardwareFormat.percent(0.254), "25%")
        XCTAssertEqual(HardwareFormat.percent(0.001), "<1%")
        XCTAssertEqual(HardwareFormat.percent(0), "0%")
        XCTAssertEqual(HardwareFormat.percent(1), "100%")
    }

    func testFans() {
        XCTAssertNil(HardwareFormat.fans([]))
        XCTAssertEqual(HardwareFormat.fans([FanReading(rpm: 2317.4)]), "2317 rpm")
        XCTAssertEqual(HardwareFormat.fans([FanReading(rpm: 0)]), "Off")
        XCTAssertEqual(HardwareFormat.fans([FanReading(rpm: 0), FanReading(rpm: 0)]), "Off")
        XCTAssertEqual(HardwareFormat.fans([FanReading(rpm: 2317), FanReading(rpm: 2502)]), "2317 / 2502 rpm")
    }
}

final class HardwareSamplerTests: XCTestCase {

    func testHoldsNothingUntilStartedAndAfterStop() {
        let sampler = HardwareSampler()
        XCTAssertFalse(sampler.isRunning)
        XCTAssertNil(sampler.sample(macLoad: 30, processes: nil, at: 0))
        sampler.start()
        XCTAssertTrue(sampler.isRunning)
        XCTAssertNotNil(sampler.sample(macLoad: 30, processes: nil, at: 0))
        sampler.stop()
        XCTAssertFalse(sampler.isRunning)
        XCTAssertNil(sampler.sample(macLoad: 30, processes: nil, at: 3))
    }

    /// Whatever the machine offers, the rows account for the load given.
    func testLiveRowsAddUp() throws {
        let sampler = HardwareSampler()
        sampler.start()
        defer { sampler.stop() }
        _ = sampler.sample(macLoad: 30, processes: nil, at: 0)
        let b = try XCTUnwrap(sampler.sample(
            macLoad: 30, processes: ProcessCPUPower(performanceWatts: 4, efficiencyWatts: 1), at: 3))
        XCTAssertEqual(b.rows.reduce(0) { $0 + $1.watts }, 30, accuracy: 1e-6)
    }

    /// A too-early call has no new interval, and must not blank the rows.
    func testTooSoonKeepsTheLastReadings() throws {
        var values: [CounterValue] = [CounterValue(name: "GPU Energy", unit: "mJ", value: 0)]
        let sampler = HardwareSampler(open: { .init(counters: { values }, fans: { [] }, sensors: { [:] }) })
        sampler.start()
        _ = sampler.sample(macLoad: 30, processes: nil, at: 0)
        values = [CounterValue(name: "GPU Energy", unit: "mJ", value: 6_000)]
        let first = try XCTUnwrap(sampler.sample(macLoad: 30, processes: nil, at: 3))
        XCTAssertEqual(first.rows.first?.watts ?? 0, 2, accuracy: 1e-9)
        let again = try XCTUnwrap(sampler.sample(macLoad: 30, processes: nil, at: 3.1))
        XCTAssertEqual(again, first)
    }

    /// Nothing measured before a stop may leak into the next opening.
    func testRestartForgetsTheBaseline() throws {
        var values: [CounterValue] = [CounterValue(name: "GPU Energy", unit: "mJ", value: 0)]
        let sampler = HardwareSampler(open: { .init(counters: { values }, fans: { [] }, sensors: { [:] }) })
        sampler.start()
        _ = sampler.sample(macLoad: 30, processes: nil, at: 0)
        sampler.stop()
        values = [CounterValue(name: "GPU Energy", unit: "mJ", value: 900_000)]
        sampler.start()
        let b = try XCTUnwrap(sampler.sample(macLoad: 30, processes: nil, at: 5))
        XCTAssertEqual(b.rows.map(\.component), [.unattributed])
    }
}
