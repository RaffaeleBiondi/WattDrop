import XCTest
@testable import WattDropKit

final class HistoryStoreTests: XCTestCase {

    private let start = Date(timeIntervalSinceReferenceDate: 780_000_000)
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WattDropTests-\(UUID().uuidString)/WattDrop")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
    }

    private func recorded(seconds: Double = 3600) -> PowerHistory {
        var history = PowerHistory()
        extend(&history, from: 0, through: seconds)
        return history
    }

    private func extend(_ history: inout PowerHistory, from: Double, through: Double) {
        for t in stride(from: from, through: through, by: 15) {
            let s = PowerSnapshot(adapterPower: 50, batteryPower: t < 1800 ? 10 : -10,
                                  systemLoad: t < 1800 ? 40 : 60)
            history.add(s, at: t, wallClock: start + t)
        }
    }

    private func file() throws -> Data { try Data(contentsOf: HistoryStore(directory: directory).file) }

    private func coveredDay(_ history: PowerHistory) -> Double { history.totals(for: .day).coveredSeconds }

    // MARK: round trip

    func testWhatIsSavedComesBack() throws {
        let history = recorded()
        let store = HistoryStore(directory: directory)
        store.saveNow(history)
        let loaded = HistoryStore(directory: directory).load(wallClock: start + 3600)
        for window in PowerHistory.Window.allCases {
            XCTAssertEqual(loaded.totals(for: window), history.totals(for: window))
            XCTAssertEqual(loaded.series(for: window), history.series(for: window))
        }
        XCTAssertLessThan(try file().count, 40_000)
    }

    /// The time the app was not running is a gap, and recording resumes in the
    /// right place on a monotonic clock that has nothing to do with the old one.
    func testRecordingResumesAfterARestart() {
        HistoryStore(directory: directory).saveNow(recorded())
        var history = HistoryStore(directory: directory).load(wallClock: start + 7200)
        XCTAssertEqual(coveredDay(history), 3600, accuracy: 1e-4)
        for t in [0.0, 10, 20] {
            history.add(PowerSnapshot(adapterPower: 30, systemLoad: 30), at: t, wallClock: start + 7200 + t)
        }
        XCTAssertEqual(coveredDay(history), 3620, accuracy: 1e-4)
        let points = history.series(for: .day)
        XCTAssertEqual(points.last?.watts?.input ?? 0, 30, accuracy: 1e-6)
        XCTAssertEqual(points.suffix(14).filter { $0.watts == nil }.count, 12)
    }

    func testOnlyTheUserCanReadTheFile() throws {
        let store = HistoryStore(directory: directory)
        store.saveNow(recorded())
        func mode(_ url: URL) throws -> Int {
            try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
        }
        XCTAssertEqual(try mode(store.file), 0o600)
        XCTAssertEqual(try mode(directory), 0o700)
        // And nothing half-written is left next to it.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 1)
    }

    // MARK: files that cannot be trusted

    func testAMissingFileIsAnEmptyHistory() {
        XCTAssertTrue(HistoryStore(directory: directory).load().series(for: .day).isEmpty)
    }

    func testDamagedFilesAreEmptyHistories() throws {
        let store = HistoryStore(directory: directory)
        store.saveNow(recorded())
        let good = try file()
        var damaged: [Data] = [Data(), Data("nonsense".utf8), good.prefix(3), good.prefix(20),
                               good.prefix(good.count / 2), good.dropLast(), good + [0]]
        var flipped = good
        flipped[good.count / 2] ^= 0x40
        damaged.append(flipped)
        var version = good
        version[4] = 99
        damaged.append(version)
        damaged.append(Data(repeating: 0xFF, count: good.count))
        for (i, data) in damaged.enumerated() {
            try data.write(to: store.file)
            XCTAssertTrue(store.load(wallClock: start + 3600).series(for: .day).isEmpty, "case \(i)")
        }
        try good.write(to: store.file)
        XCTAssertFalse(store.load(wallClock: start + 3600).series(for: .day).isEmpty)
    }

    /// A checksum proves the file is what was written, not that it makes sense.
    func testImpossibleValuesAreRefusedEvenWithAValidChecksum() {
        let values = recorded().archivedValues
        let now = start + 3600
        XCTAssertNotNil(PowerHistory(archive: PowerHistory.seal(values), wallClock: now))
        // The position in time, its label, a bucket's seconds, a bucket's joules.
        for index in 0...3 {
            for bad in [Double.nan, .infinity, -.infinity, 1e300] {
                var broken = values
                broken[index] = bad
                XCTAssertNil(PowerHistory(archive: PowerHistory.seal(broken), wallClock: now),
                             "\(bad) at \(index)")
            }
        }
    }

    func testDataOlderThanADayIsDropped() {
        let store = HistoryStore(directory: directory)
        store.saveNow(recorded())
        // 23.5 hours on, only the second half hour is still inside the window.
        XCTAssertEqual(coveredDay(store.load(wallClock: start + 3600 + 23.5 * 3600)), 1800, accuracy: 301)
        XCTAssertEqual(coveredDay(store.load(wallClock: start + 3600 + 86_400)), 0)
        XCTAssertEqual(coveredDay(store.load(wallClock: start + 1e9)), 0)
    }

    func testDataFromTheFutureIsDropped() {
        let store = HistoryStore(directory: directory)
        store.saveNow(recorded())
        // Half an hour back: what the clock says has not happened yet goes.
        var history = store.load(wallClock: start + 1800)
        XCTAssertEqual(coveredDay(history), 1800, accuracy: 1e-3)
        XCTAssertEqual(history.totals(for: .day).discharged, 0, accuracy: 0.05)
        XCTAssertTrue(history.series(for: .day).allSatisfy { $0.date <= start + 1800 + 300 })
        // And the ring still works from there.
        for t in [0.0, 15, 30] {
            history.add(PowerSnapshot(adapterPower: 5, systemLoad: 5), at: t, wallClock: start + 1800 + t)
        }
        XCTAssertEqual(coveredDay(history), 1830, accuracy: 1e-3)

        XCTAssertEqual(coveredDay(store.load(wallClock: start - 100_000)), 0)
        // A correction of a few seconds between quitting and starting is not that.
        XCTAssertEqual(coveredDay(store.load(wallClock: start + 3598)), 3600, accuracy: 1e-3)
    }

    // MARK: when it writes

    private func exists() -> Bool {
        FileManager.default.fileExists(atPath: HistoryStore(directory: directory).file.path)
    }

    func testSavesAreAtLeastTenMinutesApartAndOnlyWhenSomethingChanged() throws {
        let store = HistoryStore(directory: directory)
        var history = recorded(seconds: 600)
        store.saveIfDue(history, at: 1000)
        store.saveIfDue(history, at: 1599)
        store.waitUntilIdle()
        XCTAssertFalse(exists(), "the first save waits its turn too")

        store.saveIfDue(history, at: 1600)
        store.waitUntilIdle()
        XCTAssertTrue(exists())

        try FileManager.default.removeItem(at: store.file)
        store.saveIfDue(history, at: 3000)
        store.saveNow(history)
        XCTAssertFalse(exists(), "nothing new to write")

        extend(&history, from: 615, through: 700)
        store.saveIfDue(history, at: 3001)
        store.waitUntilIdle()
        XCTAssertTrue(exists())

        try FileManager.default.removeItem(at: store.file)
        extend(&history, from: 715, through: 800)
        store.saveIfDue(history, at: 3100)
        store.waitUntilIdle()
        XCTAssertFalse(exists(), "too soon")
        store.saveNow(history)
        XCTAssertTrue(exists(), "sleep and quit do not wait")
    }

    func testAFailedSaveIsNotRetriedOnEveryReading() throws {
        // A plain file where the folder should be: nothing can be written.
        let parent = directory.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try Data().write(to: directory)

        let store = HistoryStore(directory: directory)
        let history = recorded(seconds: 600)
        store.saveIfDue(history, at: 0)
        for t in stride(from: 600.0, to: 1200, by: 15) {
            store.saveIfDue(history, at: t)
            store.waitUntilIdle()
        }
        XCTAssertEqual(store.attempts, 1)
        XCTAssertTrue(store.load().series(for: .day).isEmpty)

        // The readings were never written, so the next turn tries again.
        try FileManager.default.removeItem(at: directory)
        store.saveIfDue(history, at: 1200)
        store.waitUntilIdle()
        XCTAssertEqual(store.attempts, 2)
        XCTAssertTrue(exists())
    }
}
