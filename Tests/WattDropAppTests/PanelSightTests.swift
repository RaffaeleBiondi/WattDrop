import XCTest
@testable import WattDrop

@MainActor
final class PanelSightTests: XCTestCase {
    private var isVisible = false
    private var changes: [Bool] = []
    private lazy var sight = PanelSight(isVisible: { [unowned self] in isVisible }, grace: 0.05) { [unowned self] in
        changes.append($0)
    }

    private func wait() async throws { try await Task.sleep(for: .milliseconds(200)) }

    func testItIsSeenFromTheMomentItOpensUntilItCloses() async throws {
        sight.opens()
        XCTAssertEqual(changes, [true])
        isVisible = true
        sight.opens()
        try await wait()
        sight.closes()
        XCTAssertEqual(changes, [true, false])
    }

    func testAPanelLeftOnAnotherDesktopIsNotSeenUntilOneComesBack() async throws {
        isVisible = true
        sight.opens()
        try await wait()
        isVisible = false
        sight.look()
        XCTAssertFalse(sight.isSeen)
        isVisible = true
        sight.look()
        XCTAssertTrue(sight.isSeen)
        XCTAssertEqual(changes, [true, false, true])
    }

    func testAPanelThatNeverComesUpIsNoticed() async throws {
        sight.opens()
        try await wait()
        XCTAssertEqual(changes, [true, false])
    }

    func testAClosedPanelIsNotLookedForAgain() async throws {
        sight.opens()
        sight.closes()
        isVisible = true
        try await wait()
        XCTAssertEqual(changes, [true, false])
    }
}
