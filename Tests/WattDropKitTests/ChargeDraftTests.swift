import XCTest
@testable import WattDropKit

final class ChargeDraftTests: XCTestCase {
    func testFirstTimeOnAsksForTheStandardRange() {
        var draft = ChargeDraft(nil)
        XCTAssertFalse(draft.isLimited)
        XCTAssertEqual(draft.settings, .macOSOwn()!)
        draft.isLimited = true
        XCTAssertEqual(draft.settings, ChargeSettings(limit: 80, resumeBelow: 70))
        XCTAssertEqual(draft.settings, ChargeDefaults.standard)
    }

    func testOffAndOnAgainComesBackToTheSame() {
        let mine = ChargeSettings(limit: 60, resumeBelow: 45, heatLimit: 38)!
        var draft = ChargeDraft(mine)
        XCTAssertEqual(draft.settings, mine)
        draft.isLimited = false
        XCTAssertEqual(draft.settings, .macOSOwn(heatLimit: 38)!)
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
        func status(_ registered: Int?, original: Int? = nil, hasYielded: Bool = false) -> ChargeStatus {
            ChargeStatus(settings: ChargeDefaults.standard, activity: .atLimit, registeredLimit: registered,
                         hasYielded: hasYielded, originalLimit: original)
        }
        XCTAssertTrue(draft.startsDraining(from: 81, status: status(100)))
        XCTAssertTrue(draft.startsDraining(from: 81, status: nil))
        XCTAssertFalse(draft.startsDraining(from: 81, status: status(80)), "it is on its way down already")
        XCTAssertFalse(draft.startsDraining(from: 80, status: status(100)))
        // Off, it is macOS's own limit that counts.
        draft.isLimited = false
        XCTAssertFalse(draft.startsDraining(from: 100, status: status(100)))
        XCTAssertTrue(draft.startsDraining(from: 95, status: status(95, original: 80)))
        XCTAssertFalse(draft.startsDraining(from: 60, status: status(60, original: 80)))
        XCTAssertFalse(draft.startsDraining(from: 95, status: status(90, original: 80, hasYielded: true)))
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
        let none = ChargeStatus(settings: .macOSOwn(heatLimit: 35), activity: .unlimited, registeredLimit: 100)
        XCTAssertEqual(ChargeWords.title(none, isCharging: false), "No limit")
    }

    func testTheHeatPauseAloneKeepsMacOSsOwnLimit() {
        var draft = ChargeDraft(nil)
        draft.pausesForHeat = true
        XCTAssertEqual(draft.settings, .macOSOwn(heatLimit: 35)!)
        let status = ChargeStatus(settings: draft.settings, activity: .pausedForHeat, registeredLimit: 55, originalLimit: 80)
        XCTAssertEqual(status.limit, 80)
        XCTAssertEqual(draft.goal(status), 80)
        draft.isLimited = true
        draft.setLimit(65)
        XCTAssertEqual(draft.goal(status), 65)
    }

    /// Another program raised the limit, so even an unchanged one drains.
    func testMovingOnlyTheLowerEndCanDrainToo() {
        let draft = ChargeDraft(ChargeSettings(limit: 80, resumeBelow: 65))
        func status(_ registered: Int) -> ChargeStatus {
            ChargeStatus(settings: draft.settings, activity: .atLimit, registeredLimit: registered)
        }
        XCTAssertTrue(draft.startsDraining(from: 95, status: status(100)))
        XCTAssertFalse(draft.startsDraining(from: 95, status: status(80)))
        XCTAssertFalse(draft.startsDraining(from: 79, status: status(79)))
    }

    /// A slider at the end is a choice: 100% also where macOS has a lower limit.
    func testALimitOfAHundredIsNotTheSameAsNone() throws {
        var draft = ChargeDraft(ChargeDefaults.standard)
        draft.setLimit(100)
        XCTAssertTrue(ChargeDraft(draft.settings).isLimited)
        XCTAssertNotEqual(ChargeSettings(limit: 100), .macOSOwn())
        let copy = try JSONDecoder().decode(ChargeSettings.self, from: JSONEncoder().encode(draft.settings))
        XCTAssertEqual(copy, draft.settings)
        // From before there was a difference.
        let old = try JSONDecoder().decode(ChargeSettings.self, from: Data(#"{"limit":100}"#.utf8))
        XCTAssertTrue(old.asksForNothing)
        XCTAssertTrue(try JSONDecoder().decode(ChargeSettings.self, from: Data(#"{"limit":60}"#.utf8)).isLimited)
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
