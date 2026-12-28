import XCTest
@testable import WattDropKit

final class MonitoringPlanTests: XCTestCase {

    private func plan(
        panel: Bool = true, asleep: Bool = false, open: PanelSections = []
    ) -> MonitoringPlan {
        MonitoringPlan(panelVisible: panel, showsWatts: false, displayAsleep: asleep, open: open)
    }

    func testAClosedSectionCostsNothing() {
        let p = plan()
        XCTAssertEqual(p.flows, Motion.sampleInterval)
        XCTAssertNil(p.processes)
        XCTAssertFalse(p.readsHardware)
        XCTAssertFalse(p.drawsHistory)
    }

    func testEachSectionStartsOnlyItsOwnWork() {
        XCTAssertEqual(plan(open: .apps).processes, Motion.appInterval)
        XCTAssertFalse(plan(open: .apps).readsHardware)
        XCTAssertFalse(plan(open: .apps).drawsHistory)

        XCTAssertTrue(plan(open: .history).drawsHistory)
        XCTAssertNil(plan(open: .history).processes)
        XCTAssertFalse(plan(open: .history).readsHardware)
    }

    func testOnlyItsOwnSectionLooksForWhatKeepsTheMacAwake() {
        XCTAssertEqual(plan(open: .awake).awake, SamplingCadence.awakeInterval)
        XCTAssertNil(plan(open: [.apps, .history, .hardware, .battery]).awake)
        XCTAssertNil(plan(panel: false, open: .awake).awake)
        XCTAssertNil(plan(asleep: true, open: .awake).awake)
    }

    func testTheSensorsAreReadOnlyForWhatShowsThem() {
        XCTAssertEqual(plan(open: .temperatures).sensors, SamplingCadence.sensorInterval)
        XCTAssertEqual(plan(open: .fan).sensors, SamplingCadence.sensorInterval)
        XCTAssertNil(plan(open: [.apps, .history, .hardware, .battery, .awake]).sensors)
        XCTAssertNil(plan(panel: false, open: [.temperatures, .fan]).sensors)
        XCTAssertNil(plan(asleep: true, open: [.temperatures, .fan]).sensors)
    }

    func testTheHelperIsAskedOnlyWhileSomeoneLooks() {
        XCTAssertEqual(plan().helper, SamplingCadence.helperInterval)
        XCTAssertNil(plan(panel: false, open: .fan).helper)
        XCTAssertNil(plan(asleep: true, open: .fan).helper)
    }

    /// Everything the battery section shows comes with the flows.
    func testTheBatterySectionStartsNothing() {
        XCTAssertEqual(plan(open: .battery), plan())
    }

    func testStayingAwakeMeasuresNothing() {
        XCTAssertEqual(plan(open: .stayAwake), plan())
    }

    /// The breakdown's CPU row comes from the same pass as the app list.
    func testHardwareSharesTheProcessPass() {
        XCTAssertEqual(plan(open: .hardware).processes, Motion.appInterval)
        XCTAssertTrue(plan(open: .hardware).readsHardware)
        XCTAssertEqual(plan(open: [.apps, .hardware]).processes, Motion.appInterval)
    }

    /// Sections stay open in the settings while the panel is closed.
    func testAClosedPanelStopsEverySection() {
        let p = plan(panel: false, open: [.apps, .history, .hardware])
        XCTAssertEqual(p.flows, 15)
        XCTAssertNil(p.processes)
        XCTAssertFalse(p.readsHardware)
        XCTAssertFalse(p.drawsHistory)
    }

    func testTheBaselineIsKeptOnlyForASectionThatNeedsIt() {
        XCTAssertTrue(plan(panel: false, open: .apps).keepsProcessBaseline)
        XCTAssertTrue(plan(panel: false, open: .hardware).keepsProcessBaseline)
        XCTAssertFalse(plan(panel: false, open: .history).keepsProcessBaseline)
        XCTAssertFalse(plan(panel: false).keepsProcessBaseline)
    }

    func testNothingRunsWhileTheDisplaySleeps() {
        for panel in [true, false] {
            let p = plan(panel: panel, asleep: true, open: [.apps, .history, .hardware])
            XCTAssertNil(p.flows)
            XCTAssertNil(p.processes)
            XCTAssertFalse(p.readsHardware)
            XCTAssertFalse(p.drawsHistory)
            XCTAssertFalse(p.keepsProcessBaseline)
        }
    }
}
