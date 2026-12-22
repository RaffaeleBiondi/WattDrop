import XCTest
@testable import WattDropKit

private func counter(_ name: String, _ value: Int64, _ unit: String = "mJ") -> CounterValue {
    CounterValue(name: name, unit: unit, value: value)
}

final class EnergyChannelTests: XCTestCase {

    func testNamesAcrossChips() {
        XCTAssertEqual(EnergyChannel(counterName: "CPU Energy"), .cpu)
        XCTAssertEqual(EnergyChannel(counterName: "PCPU"), .performanceCores)
        XCTAssertEqual(EnergyChannel(counterName: "ECPU"), .efficiencyCores)
        XCTAssertEqual(EnergyChannel(counterName: "PACC1_CPU"), .performanceCores)
        XCTAssertEqual(EnergyChannel(counterName: "EACC_CPU"), .efficiencyCores)
        XCTAssertEqual(EnergyChannel(counterName: "GPU Energy"), .gpu)
        XCTAssertEqual(EnergyChannel(counterName: "ANE"), .neuralEngine)
        XCTAssertEqual(EnergyChannel(counterName: "ANE0_1"), .neuralEngine)
        XCTAssertEqual(EnergyChannel(counterName: "DRAM0"), .memory)
        // An Ultra is two dies, each with its own set.
        XCTAssertEqual(EnergyChannel(counterName: "DIE_1_CPU Energy"), .cpu)
        XCTAssertEqual(EnergyChannel(counterName: "DIE_0_PACC0_CPU"), .performanceCores)
    }

    /// Single cores, SRAM and the older GPU counter are already inside the
    /// channels above, so adding them would count the same joules twice.
    func testPartsOfOtherChannelsAreIgnored() {
        for name in ["PCPU0", "ECPU3", "PCPU_SRAM", "PCPUDTL01", "GPU", "GPU SRAM", "ECPM", "DISP", ""] {
            XCTAssertNil(EnergyChannel(counterName: name), name)
        }
    }
}

final class CounterMathTests: XCTestCase {

    func testUnits() {
        XCTAssertEqual(CounterMath.joulesPerCount(unit: "mJ"), 1e-3)
        XCTAssertEqual(CounterMath.joulesPerCount(unit: "uJ"), 1e-6)
        XCTAssertEqual(CounterMath.joulesPerCount(unit: "\u{00B5}J"), 1e-6)
        XCTAssertEqual(CounterMath.joulesPerCount(unit: "nJ"), 1e-9)
        // Some systems pad the label.
        XCTAssertEqual(CounterMath.joulesPerCount(unit: " nJ "), 1e-9)
        // A wrong guess is a thousandfold error, so no guess.
        XCTAssertNil(CounterMath.joulesPerCount(unit: "ticks"))
        XCTAssertNil(CounterMath.joulesPerCount(unit: ""))
    }

    func testDelta() {
        XCTAssertEqual(CounterMath.joules(from: counter("GPU Energy", 1_000_000_000, "nJ"),
                                          to: counter("GPU Energy", 3_500_000_000, "nJ"))!,
                       2.5, accuracy: 1e-9)
        XCTAssertEqual(CounterMath.joules(from: counter("ANE", 7), to: counter("ANE", 7)), 0)
    }

    /// A counter that went back was reset or wrapped, and which of the two
    /// cannot be told, so the stretch is unknown rather than negative or vast.
    func testBackwardsIsUnknown() {
        XCTAssertNil(CounterMath.joules(from: counter("ANE", 9), to: counter("ANE", 8)))
        XCTAssertNil(CounterMath.joules(from: counter("ANE", .max), to: counter("ANE", .min)))
    }

    /// The full range must not trap on overflow.
    func testExtremesDoNotTrap() {
        XCTAssertNotNil(CounterMath.joules(from: counter("ANE", .min), to: counter("ANE", .max)))
    }

    func testUnitChangeIsUnknown() {
        XCTAssertNil(CounterMath.joules(from: counter("ANE", 1, "mJ"), to: counter("ANE", 5, "nJ")))
    }
}

final class EnergyMeterTests: XCTestCase {

    /// CPU, split, GPU, ANE and memory counters after so many joules each.
    private func counters(
        p: Int64 = 0, e: Int64 = 0, gpu: Int64 = 0, ane: Int64 = 0, dram: Int64 = 0
    ) -> [CounterValue] {
        // Large non-zero starting values, as on a machine that has been up.
        [counter("CPU Energy", 869_383_026 + (p + e) * 1000),
         counter("PCPU", 753_363_616 + p * 1000),
         counter("ECPU", 116_019_409 + e * 1000),
         counter("GPU Energy", 34_401_223_657_693 + gpu * 1_000_000_000, "nJ"),
         counter("ANE", 15_645_641 + ane * 1000),
         counter("DRAM", 102_846_838 + dram * 1000)]
    }

    private let busy = 10.0

    /// Feeds one sample every two seconds and returns what came of the last.
    private func run(_ samples: [[CounterValue]], processWatts: Double? = 10) -> EnergyReadings? {
        var meter = EnergyMeter()
        var last: EnergyReadings?
        for (i, s) in samples.enumerated() {
            last = meter.add(s, at: 100 + Double(i) * 2, processCPUWatts: processWatts)
        }
        return last
    }

    func testFirstSampleHasNothingToCompareWith() {
        XCTAssertNil(run([counters()]))
    }

    /// `n` samples in which every channel but the Neural Engine moves steadily.
    private func steady(_ n: Int64) -> [[CounterValue]] {
        (0..<n).map { counters(p: 16 * $0, e: 4 * $0, gpu: 4 * $0, dram: 2 * $0) }
    }

    func testWorkingCounters() throws {
        let r = try XCTUnwrap(run(steady(5)))
        XCTAssertEqual(r.cpu!, 10, accuracy: 1e-9)
        XCTAssertEqual(r.performanceCores!, 8, accuracy: 1e-9)
        XCTAssertEqual(r.efficiencyCores!, 2, accuracy: 1e-9)
        XCTAssertEqual(r.gpu!, 2, accuracy: 1e-9)
        XCTAssertEqual(r.memory!, 1, accuracy: 1e-9)
        // Idle, and the CPU counter vouches for the group.
        XCTAssertEqual(r.neuralEngine, 0)
        XCTAssertEqual(r.cpuCounter, .working)
    }

    /// Until the CPU counter has proved itself, neither it nor the group is shown.
    func testCounterHasToProveItself() throws {
        let r = try XCTUnwrap(run(steady(4)))
        XCTAssertEqual(r.cpuCounter, .undetermined)
        XCTAssertNil(r.cpu)
        XCTAssertNil(r.neuralEngine)
        XCTAssertEqual(r.gpu!, 2, accuracy: 1e-9)
    }

    /// macOS 27: everything but the GPU stands still while the CPU is busy.
    func testFrozenGroupIsUnavailableNotZero() throws {
        let r = try XCTUnwrap(run([counters(), counters(gpu: 2), counters(gpu: 4)]))
        XCTAssertEqual(r.cpuCounter, .frozen)
        XCTAssertNil(r.cpu)
        XCTAssertNil(r.performanceCores)
        XCTAssertNil(r.neuralEngine)
        XCTAssertNil(r.memory)
        XCTAssertEqual(r.gpu!, 1, accuracy: 1e-9)
    }

    /// With nothing to show the CPU was used, a still counter proves nothing
    /// either way, and what is not known is not shown.
    func testStillCounterWithoutEvidenceIsUndetermined() throws {
        for watts in [nil, 0, 0.001] as [Double?] {
            let r = try XCTUnwrap(run([counters(), counters(), counters()], processWatts: watts))
            XCTAssertEqual(r.cpuCounter, .undetermined)
            XCTAssertNil(r.cpu)
            XCTAssertNil(r.neuralEngine)
            XCTAssertNil(r.gpu)
        }
    }

    /// The frozen counters catch up every so often, over one or two readings:
    /// figures seen on an M5, in joules. Whenever the meter starts,
    /// none of it may reach the rows.
    func testCatchUpIsNeverBelieved() throws {
        let p: [Int64] = [0, 0, 0, 0, 0, 0, 7522, 7566, 7566, 7566, 7566, 7566, 7566]
        for start in 0..<(p.count - 3) {
            var meter = EnergyMeter()
            for (i, joules) in p[start...].enumerated() {
                let r = meter.add(counters(p: joules, ane: joules / 100, dram: joules / 20),
                                  at: Double(i) * 5, processCPUWatts: busy)
                XCTAssertNil(r?.cpu)
                XCTAssertNil(r?.neuralEngine)
                XCTAssertNil(r?.memory)
                if i == p.count - 1 - start { XCTAssertEqual(r?.cpuCounter, .frozen) }
            }
        }
    }

    /// A counter that stops after having worked is dropped at once.
    func testWorkingThenFrozen() throws {
        let r = try XCTUnwrap(run(steady(5) + [steady(5)[4]]))
        XCTAssertEqual(r.cpuCounter, .frozen)
        XCTAssertNil(r.cpu)
        XCTAssertNil(r.neuralEngine)
    }

    /// The GPU counter is separate from the rest and has to prove itself: still
    /// from the start is unknown, still after having moved is idle.
    func testGPUZeroNeedsEvidence() throws {
        XCTAssertNil(try XCTUnwrap(run([counters(), counters()])).gpu)
        XCTAssertEqual(try XCTUnwrap(run([counters(), counters(gpu: 1), counters(gpu: 1)])).gpu, 0)
    }

    /// Memory refreshes for as long as it holds data, so it is never at zero.
    func testStillMemoryIsUnavailable() throws {
        let r = try XCTUnwrap(run((0..<5).map { counters(p: 10 * $0) }))
        XCTAssertEqual(r.cpuCounter, .working)
        XCTAssertNil(r.memory)
    }

    func testResetSkipsOneInterval() throws {
        var meter = EnergyMeter()
        _ = meter.add([counter("GPU Energy", 9_000, "mJ")], at: 0, processCPUWatts: busy)
        let reset = try XCTUnwrap(meter.add([counter("GPU Energy", 5, "mJ")], at: 2, processCPUWatts: busy))
        XCTAssertNil(reset.gpu)
        let next = try XCTUnwrap(meter.add([counter("GPU Energy", 4_005, "mJ")], at: 4, processCPUWatts: busy))
        XCTAssertEqual(next.gpu!, 2, accuracy: 1e-9)
    }

    func testTooSoonKeepsTheBaseline() throws {
        var meter = EnergyMeter()
        _ = meter.add(counters(), at: 0, processCPUWatts: busy)
        XCTAssertNil(meter.add(counters(gpu: 1), at: 0.5, processCPUWatts: busy))
        let r = try XCTUnwrap(meter.add(counters(gpu: 4), at: 2, processCPUWatts: busy))
        XCTAssertEqual(r.gpu!, 2, accuracy: 1e-9)
    }

    func testClockMovedBackStartsOver() throws {
        var meter = EnergyMeter()
        _ = meter.add(counters(), at: 1000, processCPUWatts: busy)
        XCTAssertNil(meter.add(counters(gpu: 50), at: 10, processCPUWatts: busy))
        XCTAssertEqual(try XCTUnwrap(meter.add(counters(gpu: 54), at: 12, processCPUWatts: busy)).gpu!,
                       2, accuracy: 1e-9)
    }

    /// Both dies of an Ultra are one chip to the reader; half of it is not.
    func testDiesAreSummedAndAMissingOneIsUnknown() throws {
        func dies(_ a: Int64, _ b: Int64?) -> [CounterValue] {
            [counter("DIE_0_GPU Energy", a * 1000)] + (b.map { [counter("DIE_1_GPU Energy", $0 * 1000)] } ?? [])
        }
        XCTAssertEqual(try XCTUnwrap(run([dies(0, 0), dies(4, 2)])).gpu!, 3, accuracy: 1e-9)
        XCTAssertNil(try XCTUnwrap(run([dies(0, 5), dies(4, nil)])).gpu)
        XCTAssertNil(try XCTUnwrap(run([dies(0, 5), dies(4, 1)])).gpu)
    }

    /// Some chips' cluster counters leave part of the CPU out. A split that
    /// does not add up to the total is not shown.
    func testSplitThatDoesNotAddUpIsDropped() throws {
        func s(_ k: Int64) -> [CounterValue] {
            [counter("CPU Energy", k * 10_000), counter("PCPU", k * 5_000), counter("ECPU", k * 1_000)]
        }
        let r = try XCTUnwrap(run((0..<5).map(s)))
        XCTAssertEqual(r.cpu!, 5, accuracy: 1e-9)
        XCTAssertNil(r.performanceCores)
        XCTAssertNil(r.efficiencyCores)
    }

    func testUnknownUnitIsNotReported() throws {
        let s = { (v: Int64) in [counter("GPU Energy", v, "??")] }
        XCTAssertNil(try XCTUnwrap(run([s(0), s(5_000)])).gpu)
    }
}

/// These run wherever the tests do, including CI machines with no counters at
/// all, so they only check what must hold everywhere.
final class EnergyCountersTests: XCTestCase {

    func testMissingLibraryGivesNothing() {
        XCTAssertNil(IOReportLibrary(path: "/usr/lib/libNoSuchThing.dylib"))
        // A real library without the symbols.
        XCTAssertNil(IOReportLibrary(path: "/usr/lib/libz.dylib"))
        XCTAssertNil(EnergyCounters(library: nil))
    }

    func testMissingGroupGivesNothing() {
        XCTAssertNil(EnergyCounters(library: .shared, group: "No Such Group"))
    }

    func testReadsOnlyTheChannelsUsed() throws {
        guard let counters = EnergyCounters() else { throw XCTSkip("no energy counters here") }
        let values = counters.read()
        XCTAssertFalse(values.isEmpty)
        for v in values { XCTAssertNotNil(EnergyChannel(counterName: v.name), v.name) }
    }

    /// Every object the library hands over must be given back. Leaking even one
    /// sample dictionary a time shows up as megabytes over this many.
    func testSamplingDoesNotLeak() throws {
        guard let counters = EnergyCounters() else { throw XCTSkip("no energy counters here") }
        for _ in 0..<100 { _ = counters.read() }
        let before = physicalFootprint()
        for _ in 0..<1000 { _ = counters.read() }
        let grown = Int64(physicalFootprint()) - Int64(before)
        XCTAssertLessThan(grown, 1_000_000)
    }

    func testOpeningAndClosingDoesNotLeak() throws {
        guard EnergyCounters() != nil else { throw XCTSkip("no energy counters here") }
        for _ in 0..<10 { _ = EnergyCounters()?.read() }
        let before = physicalFootprint()
        for _ in 0..<30 { _ = EnergyCounters()?.read() }
        let grown = Int64(physicalFootprint()) - Int64(before)
        XCTAssertLessThan(grown, 1_000_000)
    }

    private func physicalFootprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}
