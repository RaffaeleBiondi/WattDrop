import WattDropKit
import XCTest
@testable import WattDropHelperKit

/// A shell script stands in for `powermetrics`, which needs root.
final class PowerReporterTests: XCTestCase {

    private static let sample = """
        <plist version="1.0"><dict><key>processor</key><dict>\
        <key>cpu_power</key><real>20174</real><key>gpu_power</key><real>82.5</real>\
        <key>ane_power</key><real>0</real></dict>\
        <key>thermal_pressure</key><string>Nominal</string></dict></plist>
        """

    private func setup(_ script: String = "echo '\(sample)'; exec sleep 30") -> PowerReporter.Setup {
        var setup = PowerReporter.Setup()
        setup.path = "/bin/sh"
        setup.arguments = ["-c", script]
        setup.isRoot = { true }
        setup.readProcesses = { [] }
        setup.user = { 501 }
        return setup
    }

    private func wait(_ what: String, until condition: () throws -> Bool) rethrows {
        for _ in 0..<500 {
            if try condition() { return }
            usleep(10_000)
        }
        XCTFail("never happened: \(what)")
    }

    private func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    func testRefusesWithoutRoot() {
        var setup = setup()
        setup.isRoot = { false }
        let reporter = PowerReporter(setup)
        XCTAssertThrowsError(try reporter.report())
        XCTAssertNil(reporter.childPid)
    }

    func testOneChildServesEveryReport() throws {
        let reporter = PowerReporter(setup())
        XCTAssertNil(reporter.childPid)
        XCTAssertEqual(try reporter.report(), PowerReport())
        let pid = try XCTUnwrap(reporter.childPid)
        // In the helper's own group, which launchd clears with it.
        XCTAssertEqual(getpgid(pid), getpgrp())

        try wait("a sample") { try reporter.report().cpu != nil }
        let report = try reporter.report()
        XCTAssertEqual(report.cpu ?? 0, 20.174, accuracy: 1e-9)
        XCTAssertEqual(report.gpu ?? 0, 0.0825, accuracy: 1e-9)
        XCTAssertEqual(report.neuralEngine, 0)
        XCTAssertEqual(report.thermalPressure, .nominal)
        XCTAssertEqual(reporter.childPid, pid)

        reporter.stop()
        XCTAssertFalse(isAlive(pid))
        XCTAssertNil(reporter.childPid)
        reporter.stop()
        XCTAssertNil(try reporter.report().cpu, "forgotten")
        reporter.stop()
    }

    func testStopsByItselfWhenNobodyAsks() throws {
        var setup = setup()
        setup.idle = 0.3
        let reporter = PowerReporter(setup)
        _ = try reporter.report()
        let pid = try XCTUnwrap(reporter.childPid)
        // Asking keeps it going past the limit.
        for _ in 0..<5 {
            usleep(100_000)
            _ = try reporter.report()
        }
        XCTAssertEqual(reporter.childPid, pid)
        wait("the child to go") { reporter.childPid == nil }
        XCTAssertFalse(isAlive(pid))
    }

    func testEndsWithItsReporter() throws {
        var reporter: PowerReporter? = PowerReporter(setup())
        _ = try reporter?.report()
        let pid = try XCTUnwrap(reporter?.childPid)
        reporter = nil
        wait("the child to go") { !isAlive(pid) }
    }

    /// One that will not listen is not left behind either.
    func testAStubbornChildIsKilled() throws {
        let reporter = PowerReporter(setup("trap '' TERM; echo '\(Self.sample)'; while :; do read -t 1 x < /dev/zero; done"))
        try wait("a sample") { try reporter.report().cpu != nil }
        let pid = try XCTUnwrap(reporter.childPid)
        reporter.stop()
        XCTAssertFalse(isAlive(pid))
    }

    func testGivesUpOnAChildThatKeepsDying() throws {
        let log = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: log) }
        let reporter = PowerReporter(setup("echo x >> '\(log.path)'"))
        for _ in 0..<(PowerReporter.maximumStarts + 4) {
            _ = try reporter.report()
            wait("the child to end") { reporter.childPid == nil }
        }
        let starts = try String(contentsOf: log, encoding: .utf8).filter { $0 == "x" }.count
        XCTAssertEqual(starts, PowerReporter.maximumStarts)
        // The rest of the report does not depend on it.
        XCTAssertNoThrow(try reporter.report())
        reporter.stop()
    }

    func testAMissingProgramIsNotFatal() throws {
        var setup = setup()
        setup.path = "/nonexistent"
        let reporter = PowerReporter(setup)
        for _ in 0..<6 { XCTAssertNil(try reporter.report().cpu) }
        XCTAssertNil(reporter.childPid)
    }

    func testOldWattsAreNotRepeated() throws {
        var clock = 100.0
        var setup = setup()
        setup.now = { clock }
        let reporter = PowerReporter(setup)
        try wait("a sample") { try reporter.report().cpu != nil }
        clock += 11
        XCTAssertNil(try reporter.report().cpu)
        reporter.stop()
    }

    func testProcessesAreSplitByOwner() throws {
        var clock = 100.0, seconds: UInt64 = 0
        func process(_ pid: Int32, _ real: uid_t, _ effective: uid_t, watts: UInt64) -> ProcessSample {
            ProcessSample(pid: pid, ppid: 1, name: "secret", energyNanojoules: watts * seconds * 1_000_000_000,
                          performanceNanojoules: seconds * 1_000_000_000, startTime: 1,
                          realUser: real, effectiveUser: effective)
        }
        var setup = setup()
        setup.now = { clock }
        setup.readProcesses = {
            [process(1, 0, 0, watts: 2), process(2, 0, 88, watts: 4),
             process(3, 501, 501, watts: 8), process(4, 0, 501, watts: 16)]
        }
        let reporter = PowerReporter(setup)
        XCTAssertNil(try reporter.report().allProcesses)
        clock += 0.5
        XCTAssertNil(try reporter.report().allProcesses, "too soon to say")
        clock += 2.5
        seconds = 3
        let report = try reporter.report()
        XCTAssertEqual(report.allProcesses, ProcessCPUPower(performanceWatts: 4, efficiencyWatts: 26))
        XCTAssertEqual(report.systemProcesses, ProcessCPUPower(performanceWatts: 2, efficiencyWatts: 4))
        clock += 0.2
        XCTAssertEqual(try reporter.report(), report, "the last figures stand")
        let sent = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
        XCTAssertFalse(sent.contains("secret"))
        reporter.stop()
        XCTAssertNil(try reporter.report().allProcesses)
        reporter.stop()
    }
}
