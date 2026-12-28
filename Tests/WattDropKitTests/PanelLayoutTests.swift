import XCTest
@testable import WattDropKit

final class PanelLayoutTests: XCTestCase {

    func testKeepingAwakeComesLast() {
        XCTAssertEqual(PanelLayout.canonical.last, .awake)
        XCTAssertEqual(PanelLayout.all([]), PanelLayout.canonical)
    }

    func testDropsUnknownAndRepeatedSectionsAndKeepsTheOrder() {
        let stored: [PanelSections] = [.fan, PanelSections(rawValue: 1024), .apps, .fan, [.apps, .history], []]
        XCTAssertEqual(PanelLayout.cleaned(stored), [.fan, .apps])
    }

    func testWhatIsNotChosenFollowsInTheUsualOrder() {
        XCTAssertEqual(PanelLayout.all([.awake, .fan]),
                       [.awake, .fan, .stayAwake, .apps, .history, .hardware, .temperatures, .battery])
    }

    func testAddingInAnyOrderEndsInTheUsualOne() {
        var chosen: [PanelSections] = []
        for section in [PanelSections.awake, .fan, .apps, .battery, .history, .stayAwake, .temperatures, .hardware] {
            chosen = PanelLayout.adding(section, to: chosen)
        }
        XCTAssertEqual(chosen, PanelLayout.canonical)
    }

    func testAddingLeavesTheUsersOrderAlone() {
        XCTAssertEqual(PanelLayout.adding(.history, to: [.awake, .apps, .fan]), [.awake, .apps, .history, .fan])
    }

    func testAddingTwiceOrSomethingUnknownChangesNothing() {
        XCTAssertEqual(PanelLayout.adding(.apps, to: [.fan, .apps]), [.fan, .apps])
        XCTAssertEqual(PanelLayout.adding(PanelSections(rawValue: 1024), to: [.fan]), [.fan])
    }

    func testRemoving() {
        XCTAssertEqual(PanelLayout.removing(.apps, from: [.fan, .apps, .awake]), [.fan, .awake])
        XCTAssertEqual(PanelLayout.removing(.history, from: [.fan]), [.fan])
    }

    func testDraggingCountsPlacesBeforeTheMove() {
        let chosen: [PanelSections] = [.apps, .history, .fan]
        XCTAssertEqual(PanelLayout.moving(from: 0, to: 2, in: chosen), [.history, .apps, .fan])
        XCTAssertEqual(PanelLayout.moving(from: 2, to: 0, in: chosen), [.fan, .apps, .history])
        XCTAssertEqual(PanelLayout.moving(from: 1, to: 1, in: chosen), chosen)
        XCTAssertEqual(PanelLayout.moving(from: 1, to: 2, in: chosen), chosen)
    }

    /// Dropped among the sections that are off, it goes to the end of those on.
    func testDraggingBeyondTheChosenOnesMeansLast() {
        let chosen: [PanelSections] = [.apps, .history, .fan]
        XCTAssertEqual(PanelLayout.moving(from: 0, to: 7, in: chosen), [.history, .fan, .apps])
        XCTAssertEqual(PanelLayout.moving(from: 5, to: 0, in: chosen), chosen)
    }

    func testStepping() {
        let chosen: [PanelSections] = [.apps, .history, .fan]
        XCTAssertEqual(PanelLayout.moving(.fan, by: -1, in: chosen), [.apps, .fan, .history])
        XCTAssertEqual(PanelLayout.moving(.apps, by: 1, in: chosen), [.history, .apps, .fan])
        XCTAssertEqual(PanelLayout.moving(.apps, by: -1, in: chosen), chosen)
        XCTAssertEqual(PanelLayout.moving(.fan, by: 1, in: chosen), chosen)
        XCTAssertEqual(PanelLayout.moving(.awake, by: 1, in: chosen), chosen)
    }

    func testASectionTakenOutOfThePanelIsNotVisibleEvenIfItWasLeftOpen() {
        XCTAssertEqual(PanelLayout.visible([.apps, .fan], open: [.apps, .history]), .apps)
        XCTAssertEqual(PanelLayout.visible([], open: [.apps, .history]), [])
    }

    // MARK: - pages

    func testEachPageMeasuresOnlyWhatItShows() {
        func measures(_ page: WindowPage) -> PanelSections { page.measures(chosen: [.awake], open: [.awake, .apps]) }
        XCTAssertEqual(measures(.power), [.apps, .hardware])
        XCTAssertEqual(measures(.history), .history)
        XCTAssertEqual(measures(.general), [])
        XCTAssertEqual(measures(.stayAwake), .awake)
        XCTAssertEqual(measures(.menuBar), .awake)
    }
}
