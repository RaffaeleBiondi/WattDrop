import WattDropKit
import XCTest
@testable import WattDropHelperKit

/// Safe from any thread, since the service calls it from a queue of its own.
final class FakeSleepSwitch: SleepSwitching {
    private let lock = NSLock()
    private var off = false, willing = true, present = true
    private var asked: [Bool] = []

    var isOff: Bool { get { lock.withLock { off } } set { lock.withLock { off = newValue } } }
    var obeys: Bool { get { lock.withLock { willing } } set { lock.withLock { willing = newValue } } }
    var isThere: Bool { get { lock.withLock { present } } set { lock.withLock { present = newValue } } }
    var calls: [Bool] { lock.withLock { asked } }
    var isDisabled: Bool? { isOff }

    func disable(_ on: Bool) -> Bool {
        lock.withLock {
            asked.append(on)
            guard willing else { return false }
            off = on
            return true
        }
    }
}

final class FakeLidMark: LidMarking {
    private let lock = NSLock()
    private var isMade = false
    var fails = false

    var isSet: Bool { lock.withLock { isMade } }
    func set() throws {
        if fails { throw LidError.noMark }
        lock.withLock { isMade = true }
    }
    func remove() -> Bool {
        lock.withLock { isMade = false }
        return true
    }
}

final class LidControllerTests: XCTestCase {
    private let sleep = FakeSleepSwitch()
    private let mark = FakeLidMark()
    private lazy var lid = LidController(sleep: sleep, mark: mark)

    /// Someone ran `pmset disablesleep 1`, and that is theirs to undo.
    func testSleepTurnedOffBySomeoneElseStaysOff() throws {
        sleep.isOff = true
        XCTAssertTrue(try lid.hold().isHeld)
        XCTAssertTrue(lid.release())
        XCTAssertTrue(sleep.isOff)
        XCTAssertEqual(sleep.calls, [])
    }

    func testNothingIsTurnedOffWithoutAWayBack() {
        mark.fails = true
        XCTAssertThrowsError(try lid.hold())
        XCTAssertEqual(sleep.calls, [])
    }

    func testAMacOSWithoutTheSwitchLeavesNoMark() {
        sleep.isThere = false
        XCTAssertThrowsError(try lid.hold())
        XCTAssertFalse(mark.isSet)
        XCTAssertTrue(lid.release())
    }

    /// It may still act on it later.
    func testARefusalKeepsTheMarkUntilItIsUndone() {
        sleep.obeys = false
        XCTAssertThrowsError(try lid.hold())
        XCTAssertTrue(mark.isSet)
        sleep.obeys = true
        XCTAssertTrue(lid.release())
        XCTAssertFalse(mark.isSet)
    }

    func testRenewingChangesNothing() throws {
        _ = try lid.hold()
        _ = try lid.hold()
        XCTAssertEqual(sleep.calls, [true])
    }

    func testTheSwitchIsThereOnThisMac() {
        XCTAssertTrue(SystemSleepSwitch().isThere)
        XCTAssertNotNil(MacLid.isSleepDisabled())
    }

    func testTheMarkOutlivesWhoMadeIt() throws {
        let folder = NSTemporaryDirectory() + "WattDropLid-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: folder) }
        XCTAssertFalse(LidMark(folder: folder).isSet)
        XCTAssertTrue(LidMark(folder: folder).remove())
        try LidMark(folder: folder).set()
        try LidMark(folder: folder).set()
        XCTAssertTrue(LidMark(folder: folder).isSet)
        XCTAssertNil(try ChargeStore(folder: folder).load(), "the limit's record is another file")
        XCTAssertTrue(LidMark(folder: folder).remove())
        XCTAssertFalse(LidMark(folder: folder).isSet)
    }
}
