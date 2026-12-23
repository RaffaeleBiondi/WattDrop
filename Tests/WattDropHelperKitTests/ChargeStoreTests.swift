import PowerUIShim
import WattDropKit
import XCTest
@testable import WattDropHelperKit

final class ChargeStoreTests: XCTestCase {
    private var base = ""
    private var folder: String { base + "/WattDrop" }
    private var file: String { folder + "/" + ChargeStore.name }
    private var store: ChargeStore { ChargeStore(folder: folder) }

    override func setUpWithError() throws {
        base = NSTemporaryDirectory() + "wattdrop-charge-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: base) }

    private func record() -> ChargeRecord {
        var record = ChargeRecord(original: 90, settings: ChargeSettings(limit: 80, resumeBelow: 70, heatLimit: 35))
        record.isFilling = true
        record.lastCalibration = Date(timeIntervalSince1970: 5000)
        return record
    }

    private func mode(_ path: String) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
    }

    func testRoundTripAndPermissions() throws {
        XCTAssertNil(try store.load())
        try store.save(record())
        try store.save(record())
        XCTAssertEqual(try store.load(), record())
        XCTAssertEqual(try mode(folder), 0o700)
        XCTAssertEqual(try mode(file), 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder), [ChargeStore.name])
        XCTAssertTrue(store.remove())
        XCTAssertNil(try store.load())
        XCTAssertTrue(store.remove())
    }

    func testOpenFolderIsClosed() throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o777])
        try store.save(record())
        XCTAssertEqual(try mode(folder), 0o700)
    }

    func testDamagedFilesAreIgnored() throws {
        try store.save(record())
        let good = try XCTUnwrap(FileManager.default.contents(atPath: file))
        let text = try XCTUnwrap(String(data: good, encoding: .utf8))
        for bad in ["", "{", "[]",
                    text.replacingOccurrences(of: "\"original\":90", with: "\"original\":0"),
                    String(repeating: " ", count: 20_000) + text] {
            XCTAssertNotEqual(bad, text)
            try Data(bad.utf8).write(to: URL(fileURLWithPath: file))
            XCTAssertThrowsError(try store.load(), bad.prefix(200).description)
        }
        try store.save(record())
        XCTAssertEqual(try store.load(), record())
    }

    /// What the limit was before is worth more than all the rest.
    func testTheWayBackSurvivesWhatCannotBeRead() throws {
        try store.save(record())
        for text in ["{\"original\":90}", "{\"original\":90,\"settings\":{\"limit\":5},\"isFilling\":7}"] {
            try Data(text.utf8).write(to: URL(fileURLWithPath: file))
            XCTAssertEqual(try store.load(), ChargeRecord(original: 90))
        }
    }

    func testLinksAreNotFollowed() throws {
        let elsewhere = base + "/elsewhere"
        try store.save(record())
        try FileManager.default.moveItem(atPath: file, toPath: elsewhere)
        try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: elsewhere)
        XCTAssertThrowsError(try store.load())
        // Saving replaces the link and leaves what it points at alone.
        let before = FileManager.default.contents(atPath: elsewhere)
        try store.save(ChargeRecord(original: 100))
        XCTAssertEqual(FileManager.default.contents(atPath: elsewhere), before)
        XCTAssertEqual(try store.load()?.original, 100)

        let linked = base + "/linked"
        try FileManager.default.createSymbolicLink(atPath: linked, withDestinationPath: folder)
        XCTAssertThrowsError(try ChargeStore(folder: linked).load())
        XCTAssertThrowsError(try ChargeStore(folder: linked).save(record()))
        XCTAssertFalse(ChargeStore(folder: linked).remove())
    }

    func testFileOthersCanWriteIsNotTrusted() throws {
        try store.save(record())
        chmod(file, 0o666)
        XCTAssertThrowsError(try store.load())
    }

    // MARK: the log

    func testOnlyTheMessageItselfConfirms() {
        func line(_ message: String) -> String { "{\"eventMessage\":\"\(message)\",\"processID\":1}\n" }
        let ending = "{\"count\":0,\"finished\":1}\n"
        XCTAssertTrue(CalibrationLog.confirms(Data((line("mode ChargingUpForGauging") + ending).utf8)))
        XCTAssertTrue(CalibrationLog.confirms(Data(line("MCL will be ignored for now").utf8)))
        XCTAssertFalse(CalibrationLog.confirms(Data(ending.utf8)))
        XCTAssertFalse(CalibrationLog.confirms(Data()))
        let question = "Filtering the log data using \"eventMessage CONTAINS \\\"ChargingUpForGauging\\\"\"\n"
        XCTAssertFalse(CalibrationLog.confirms(Data((question + line("Called for MCL") + ending).utf8)))
    }

    func testRunStopsWhatTakesTooLong() {
        XCTAssertEqual(CalibrationLog.run("/bin/echo", ["hello"], for: 5), Data("hello\n".utf8))
        XCTAssertNil(CalibrationLog.run("/usr/bin/false", [], for: 5))
        XCTAssertNil(CalibrationLog.run("/nowhere", [], for: 5))
        let began = Date()
        XCTAssertNil(CalibrationLog.run("/bin/sleep", ["30"], for: 0.3))
        XCTAssertLessThan(Date().timeIntervalSince(began), 10)
    }

    // MARK: the private framework

    /// Both are refused before anything is touched, whoever runs the tests.
    func testRefusesWhatMacOSCannotHold() {
        XCTAssertEqual(Int(wd_charge_limit_write(19)), WD_LIMIT_OUT_OF_RANGE)
        XCTAssertEqual(Int(wd_charge_limit_write(101)), WD_LIMIT_OUT_OF_RANGE)
        XCTAssertThrowsError(try SystemChargeLimit().write(0))
    }

    /// A percentage or a clean error, over and over: which one depends on the Mac.
    func testReadingIsSafeAnywhere() {
        let limit = SystemChargeLimit()
        for _ in 0..<20 {
            do {
                let percent = try limit.read()
                XCTAssertTrue((1...100).contains(percent))
            } catch {
                XCTAssertTrue(error is ChargeError)
            }
        }
    }
}
