import XCTest
@testable import WattDropKit

final class ChargeDraftTests: XCTestCase {
    func testFirstTimeOnAsksForTheStandardRange() {
        var draft = ChargeDraft(nil)
        XCTAssertFalse(draft.isLimited)
        XCTAssertEqual(draft.settings, ChargeSettings(limit: 100))
        draft.isLimited = true
        XCTAssertEqual(draft.settings, ChargeSettings(limit: 80, resumeBelow: 70))
        XCTAssertEqual(draft.settings, ChargeDefaults.standard)
    }

    func testOffAndOnAgainComesBackToTheSame() {
        let mine = ChargeSettings(limit: 60, resumeBelow: 45, heatLimit: 38)!
        var draft = ChargeDraft(mine)
        XCTAssertEqual(draft.settings, mine)
        draft.isLimited = false
        XCTAssertEqual(draft.settings, ChargeSettings(limit: 100, heatLimit: 38))
        draft = ChargeDraft(draft.settings, last: mine)
        XCTAssertFalse(draft.isLimited)
        draft.isLimited = true
        XCTAssertEqual(draft.settings, mine)
    }

    func testAlwaysValid() {
        var draft = ChargeDraft(ChargeDefaults.standard)
        for limit in -5...120 {
            draft.setLimit(limit)
            draft.setRange(true)
            for low in [-5, 20, 50, 99, 120] {
                draft.setResumeBelow(low)
                XCTAssertEqual(draft.settings.limit, draft.limit)
                XCTAssertEqual(draft.settings.resumeBelow, draft.hasRange ? draft.resumeBelow : nil)
            }
        }
        draft.pausesForHeat = true
        draft.setHeatLimit(500)
        XCTAssertEqual(draft.settings.heatLimit, 45)
    }

    func testTheRangeMovesWithTheLimitOnlyWhenItMust() {
        var draft = ChargeDraft(ChargeDefaults.standard)
        draft.setLimit(90)
        XCTAssertEqual(draft.resumeBelow, 70)
        draft.setLimit(60)
        XCTAssertEqual(draft.resumeBelow, 50)
        draft.setLimit(20)
        XCTAssertFalse(draft.hasRange, "no room below")
    }

    func testStartsDraining() {
        var draft = ChargeDraft(ChargeDefaults.standard)
        XCTAssertTrue(draft.startsDraining(from: 81, registered: 100))
        XCTAssertTrue(draft.startsDraining(from: 81, registered: nil))
        XCTAssertFalse(draft.startsDraining(from: 81, registered: 80), "it is on its way down already")
        XCTAssertFalse(draft.startsDraining(from: 80, registered: 100))
        draft.isLimited = false
        XCTAssertFalse(draft.startsDraining(from: 100, registered: 100))
    }

    func testEveryActivityHasWords() {
        let all: [ChargeStatus.Activity] = [.unlimited, .chargingToLimit, .atLimit, .drainingToLimit, .holdingInRange,
                                            .pausedForHeat, .chargingToFullOnce, .calibrating, .onBattery]
        for activity in all {
            let status = ChargeStatus(settings: ChargeDefaults.standard, activity: activity, registeredLimit: 80)
            XCTAssertFalse(ChargeWords.title(status, isCharging: true).isEmpty)
        }
        let waiting = ChargeStatus(settings: ChargeDefaults.standard, activity: .chargingToLimit)
        XCTAssertEqual(ChargeWords.title(waiting, isCharging: false), "Waiting to charge to 80%")
    }

    func testALimitOfMacOSsOwnIsNotCalledNone() {
        let status = ChargeStatus(settings: nil, activity: .unlimited, registeredLimit: 80)
        XCTAssertEqual(ChargeWords.title(status, isCharging: false), "macOS holds a limit of 80%")
        let none = ChargeStatus(settings: ChargeSettings(limit: 100), activity: .unlimited, registeredLimit: 100)
        XCTAssertEqual(ChargeWords.title(none, isCharging: false), "No limit")
    }

    func testTheHeatPauseAloneKeepsMacOSsOwnLimit() {
        var draft = ChargeDraft(nil)
        draft.pausesForHeat = true
        XCTAssertEqual(draft.settings(over: 80), ChargeSettings(limit: 80, heatLimit: 35))
        XCTAssertEqual(draft.settings(over: nil).limit, 100)
        draft.isLimited = true
        XCTAssertEqual(draft.settings(over: 90).limit, 80, "a limit chosen here counts")
    }

    /// Another program raised the limit, so even an unchanged one drains.
    func testMovingOnlyTheLowerEndCanDrainToo() {
        let draft = ChargeDraft(ChargeSettings(limit: 80, resumeBelow: 65))
        XCTAssertTrue(draft.startsDraining(from: 95, registered: 100))
        XCTAssertFalse(draft.startsDraining(from: 95, registered: 80))
        XCTAssertFalse(draft.startsDraining(from: 79, registered: 79))
    }

    func testOffersToSetTheLimitAgainOnlyWhenItWasReplaced() {
        func isReplaced(_ registered: Int?, _ problem: String?) -> Bool {
            ChargeWords.isReplaced(ChargeStatus(settings: ChargeDefaults.standard, activity: .atLimit,
                                                registeredLimit: registered, problem: problem))
        }
        XCTAssertTrue(isReplaced(90, "taken"))
        XCTAssertFalse(isReplaced(75, "no temperature"))
        XCTAssertFalse(isReplaced(90, nil), "still on its way")
        XCTAssertFalse(isReplaced(nil, "no answer"))
    }
}
