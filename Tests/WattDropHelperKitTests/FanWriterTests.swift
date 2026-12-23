import WattDropKit
import XCTest
@testable import WattDropHelperKit

/// The real writer against a fake SMC. No test here can reach the real one.
final class FanWriterTests: XCTestCase {
    private final class FakeSMC: SMCExchanging {
        var sent: [SMCMessage] = []
        var result: UInt8 = 0
        var answers = true

        func exchange(_ message: SMCMessage) -> SMCMessage? {
            sent.append(message)
            var reply = SMCMessage()
            reply.result = result
            return answers ? reply : nil
        }
    }

    private let smc = FakeSMC()
    private var writer: SMCWriter {
        SMCWriter(fans: [Fan(index: 0, limits: FanLimits(minimum: 2317, maximum: 6550)!)], port: smc)
    }

    private func bytes(_ message: SMCMessage) -> [UInt8] {
        withUnsafeBytes(of: message.bytes) { Array($0) }
    }

    /// The kernel turns away anything but 80 bytes, with the fields where it
    /// looks for them.
    func testTheMessageHasTheKernelsLayout() {
        XCTAssertEqual(MemoryLayout<SMCMessage>.stride, 80)
        XCTAssertEqual(MemoryLayout<SMCMessage>.offset(of: \.keyInfo), 28)
        XCTAssertEqual(MemoryLayout<SMCMessage>.offset(of: \.result), 40)
        XCTAssertEqual(MemoryLayout<SMCMessage>.offset(of: \.data8), 42)
        XCTAssertEqual(MemoryLayout<SMCMessage>.offset(of: \.data32), 44)
        XCTAssertEqual(MemoryLayout<SMCMessage>.offset(of: \.bytes), 48)
    }

    func testMode() {
        XCTAssertTrue(writer.setManual(true, fan: 0))
        XCTAssertTrue(writer.setManual(false, fan: 0))
        XCTAssertEqual(smc.sent.map { SMCMessage.name($0.key) }, ["F0md", "F0md"])
        XCTAssertEqual(smc.sent.map(\.data8), [6, 6])
        XCTAssertEqual(smc.sent.map(\.keyInfo.dataSize), [1, 1])
        XCTAssertEqual(smc.sent.map(bytes), [[1, 0, 0, 0], [0, 0, 0, 0]])
    }

    /// An M1 Pro spells it with a capital.
    func testModeGoesToTheKeyTheFanHas() {
        let limits = FanLimits(minimum: 1499, maximum: 4296)!
        let writer = SMCWriter(fans: [Fan(index: 0, limits: limits, modeKey: .capitalized),
                                      Fan(index: 1, limits: limits, modeKey: .capitalized)], port: smc)
        XCTAssertTrue(writer.setManual(true, fan: 0))
        XCTAssertTrue(writer.setManual(false, fan: 1))
        XCTAssertEqual(smc.sent.map { SMCMessage.name($0.key) }, ["F0Md", "F1Md"])
        XCTAssertEqual(smc.sent.map(bytes), [[1, 0, 0, 0], [0, 0, 0, 0]])
    }

    /// 6550 as this Mac's SMC gives it: 00 b0 cc 45.
    func testTargetIsALittleEndianFloat() {
        XCTAssertTrue(writer.setTarget(6550, fan: 0))
        XCTAssertEqual(SMCMessage.name(smc.sent[0].key), "F0Tg")
        XCTAssertEqual(smc.sent[0].keyInfo.dataSize, 4)
        XCTAssertEqual(bytes(smc.sent[0]), [0x00, 0xb0, 0xcc, 0x45])
    }

    func testBothKindsOfRefusalAreFailures() {
        smc.result = 0x86
        XCTAssertFalse(writer.setManual(true, fan: 0), "the SMC's")
        smc.result = 0
        smc.answers = false
        XCTAssertFalse(writer.setTarget(3000, fan: 0), "the kernel's")
    }

    func testNothingLeavesForAFanThatIsNotThere() {
        for fan in [1, -1, 10, 255] {
            XCTAssertFalse(writer.setManual(true, fan: fan))
            XCTAssertFalse(writer.setTarget(3000, fan: fan))
        }
        XCTAssertTrue(smc.sent.isEmpty)
    }

    func testNothingLeavesForASpeedOutsideTheLimits() {
        for rpm in [0, 2316, 6551, -1, Double.nan, .infinity] {
            XCTAssertFalse(writer.setTarget(rpm, fan: 0), "\(rpm)")
        }
        XCTAssertTrue(smc.sent.isEmpty)
    }

    func testAFanNumberThatDoesNotFitAKeyIsNeverUsed() {
        let writer = SMCWriter(fans: [Fan(index: 12, limits: FanLimits(minimum: 1, maximum: 2)!)], port: smc)
        XCTAssertFalse(writer.setManual(true, fan: 12))
        XCTAssertTrue(smc.sent.isEmpty)
    }
}
