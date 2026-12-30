import SwiftUI
import WattDropKit
import XCTest
@testable import WattDrop

@MainActor
final class StayAwakeModelTests: XCTestCase {
    private final class Fake: WakeHolding {
        var request: WakeRequest?
        var agrees = true
        func hold(_ request: WakeRequest?) -> Bool {
            self.request = agrees ? request : nil
            return agrees
        }
    }

    private let fake = Fake()

    private func emptyDefaults() -> UserDefaults {
        let name = "WattDropStayAwakeTests"
        UserDefaults().removePersistentDomain(forName: name)
        return UserDefaults(suiteName: name)!
    }

    func testMacOSIsAskedForWhatWasChosen() {
        let model = StayAwakeModel(holder: fake, defaults: nil)
        XCTAssertNil(fake.request)
        model.start(.minutes(30))
        XCTAssertEqual(fake.request, .systemAndDisplay)
        model.rules.keepsDisplayOn = false
        XCTAssertEqual(fake.request, .system)
        model.stop()
        XCTAssertNil(fake.request)
    }

    func testItLetsGoByItselfWhenTheTimeIsUp() async throws {
        let model = StayAwakeModel(holder: fake, defaults: nil)
        var ending: StayAwake.Ending?
        model.onEnding = { ending = $0 }
        model.start(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertNotNil(fake.request)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertNil(fake.request)
        XCTAssertFalse(model.isOn)
        XCTAssertEqual(ending, .timeIsUp)
    }

    func testClosingTheLidTurnsTheDisplayOffOnlyIfTheMacGoesOn() {
        let model = StayAwakeModel(holder: fake, defaults: nil)
        var shut = 0
        model.onShut = { shut += 1 }
        var situation = StayAwakeSituation()
        func lid(_ isClosed: Bool) { situation.isLidClosed = isClosed; model.update(situation) }
        model.start(.untilStopped)
        lid(true)
        XCTAssertEqual(shut, 0, "not chosen")
        lid(false)
        model.rules.worksWithLidClosed = true
        lid(true)
        lid(true)
        XCTAssertEqual(shut, 1)
        XCTAssertEqual(fake.request, .system)
        lid(false)
        XCTAssertEqual(fake.request, .systemAndDisplay)
        situation.hasExternalDisplay = true
        lid(true)
        XCTAssertEqual(shut, 1, "there is another display to work on")
        XCTAssertEqual(fake.request, .systemAndDisplay)
    }

    func testTheLidSaysHowLongHeatKeepsItOff() {
        let model = StayAwakeModel(holder: fake, defaults: nil)
        model.rules.worksWithLidClosed = true
        model.start(.untilStopped)
        var situation = StayAwakeSituation(hasExternalDisplay: true)
        func text(isClosed: Bool, isTooHot: Bool) -> String {
            situation.isLidClosed = isClosed
            situation.isTooHot = isTooHot
            model.update(situation)
            return StayAwakeText.lid(model.state, isHeld: false)
        }
        let usual = text(isClosed: false, isTooHot: false)
        XCTAssertEqual(text(isClosed: false, isTooHot: true), "Off for now, because the Mac is very hot")
        let latched = "Off until you open the lid, because the Mac got very hot"
        XCTAssertEqual(text(isClosed: true, isTooHot: true), latched)
        XCTAssertEqual(text(isClosed: true, isTooHot: false), latched)
        XCTAssertEqual(text(isClosed: false, isTooHot: false), usual)
    }

    func testUnpluggingOnALowBatteryLetsGo() {
        let model = StayAwakeModel(holder: fake, defaults: nil)
        var snapshot = PowerSnapshot()
        snapshot.percent = 15
        snapshot.externalConnected = true
        model.powerChanged(snapshot)
        model.start(.untilStopped)
        XCTAssertNotNil(fake.request)
        snapshot.externalConnected = false
        model.powerChanged(snapshot)
        XCTAssertNil(fake.request)
    }

    /// On the cable, with a battery to fall back on.
    private func laptop(_ model: StayAwakeModel, percent: Double = 80, isPluggedIn: Bool = true) {
        var snapshot = PowerSnapshot()
        snapshot.percent = percent
        snapshot.externalConnected = isPluggedIn
        model.powerChanged(snapshot)
    }

    func testANoticeIsAheadOnceASessionIsStarted() {
        let ways: [(StayAwakeModel) -> Void] = [
            { $0.toggle() }, { $0.start(.untilStopped) }, { $0.start(until: Date(timeIntervalSinceNow: 600)) },
        ]
        for start in ways {
            let model = StayAwakeModel(holder: fake, defaults: nil)
            var asked = 0
            model.onNoticeAhead = { asked += 1 }
            laptop(model)
            XCTAssertEqual(asked, 0, "nobody has asked for anything")
            start(model)
            XCTAssertEqual(asked, 1)
            laptop(model, percent: 50, isPluggedIn: false)
            model.stop()
            XCTAssertEqual(asked, 1)
        }
    }

    func testNoNoticeIsAheadWhereNoneCanCome() {
        let model = StayAwakeModel(holder: fake, defaults: nil)
        var asked = 0
        model.onNoticeAhead = { asked += 1 }
        model.powerChanged(nil)
        model.start(.untilStopped)
        XCTAssertEqual(asked, 0, "no battery")
        model.stop()

        laptop(model, percent: 15, isPluggedIn: false)
        model.start(.untilStopped)
        XCTAssertFalse(model.isOn)
        XCTAssertEqual(asked, 0, "too low to start")

        laptop(model)
        model.rules.batteryFloor = nil
        model.start(.untilStopped)
        XCTAssertEqual(asked, 0, "goes on at any charge")
        model.rules.batteryFloor = 20
        XCTAssertEqual(asked, 1, "now it may end")
    }

    func testAConditionLetsGoWithoutANotice() {
        let defaults = emptyDefaults()
        let model = StayAwakeModel(holder: fake, defaults: defaults)
        let app = StayAwakeApp(id: "com.example.render", name: "Render")
        // Also at the next launch, when the rules are there from the start.
        for model in [model, StayAwakeModel(holder: fake, defaults: defaults)] {
            var asked = 0, ending: StayAwake.Ending?
            model.onNoticeAhead = { asked += 1 }
            model.onEnding = { ending = $0 }
            var situation = StayAwakeSituation(isPluggedIn: false, charge: 80, runningApps: [app.id])
            model.update(situation)
            if model.rules.apps.isEmpty { model.rules.apps = [app] }
            XCTAssertTrue(model.isOn)
            situation.charge = 15
            model.update(situation)
            XCTAssertFalse(model.isOn)
            XCTAssertNil(ending)
            XCTAssertEqual(asked, 0)
        }
    }

    func testStepsMoveTheEndOfASessionButNeverEndIt() throws {
        let model = StayAwakeModel(holder: fake, defaults: nil)
        model.start(.minutes(8))
        let end = try XCTUnwrap(model.session?.end)
        model.add(minutes: 5)
        XCTAssertEqual(try XCTUnwrap(model.session?.end).timeIntervalSince(end), 300, accuracy: 1)
        for _ in 0..<5 { model.add(minutes: -5) }
        XCTAssertEqual(try XCTUnwrap(model.session?.end).timeIntervalSince(end), -300, accuracy: 1)
        XCTAssertTrue(model.isOn)
    }

    func testTheChoicesAreKeptButNotTheSession() {
        let defaults = emptyDefaults()
        let model = StayAwakeModel(holder: fake, defaults: defaults)
        model.rules.batteryFloor = 30
        model.start(.minutes(300))
        let next = StayAwakeModel(holder: Fake(), defaults: defaults)
        XCTAssertEqual(next.rules.batteryFloor, 30)
        XCTAssertEqual(next.length, .minutes(300))
        XCTAssertFalse(next.isOn)
    }

    func testARefusalIsReported() {
        let model = StayAwakeModel(holder: fake, defaults: nil)
        fake.agrees = false
        model.start(.minutes(30))
        XCTAssertTrue(model.hasFailed)
    }

    func testATimeThatHasPassedMeansTomorrow() throws {
        let calendar = Calendar.current
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: 18)))
        let earlier = try XCTUnwrap(calendar.date(bySettingHour: 7, minute: 30, second: 0, of: now))
        let next = try XCTUnwrap(StayAwakePage.next(earlier, after: now))
        XCTAssertEqual(calendar.dateComponents([.day, .hour, .minute], from: next),
                       DateComponents(day: 11, hour: 7, minute: 30))
    }

    func testTheCountdownIsWrittenLikeAClock() {
        XCTAssertEqual(StayAwakeText.countdown(3725), "1:02:05")
        XCTAssertEqual(StayAwakeText.countdown(65), "1:05")
        XCTAssertEqual(StayAwakeText.countdown(0), "0:00")
    }
}

/// Presses and turns the real dial, in a window nobody can see.
@MainActor
final class StayAwakeDialTests: XCTestCase {
    private let size: CGFloat = 200
    private var clicks = 0

    /// Counts its clicks, for the real ones shake the trackpad of whoever is
    /// working on this Mac.
    private func dial(_ model: StayAwakeModel) -> StayAwakeDialView {
        StayAwakeDialView(model: model, size: size, click: { [weak self] in self?.clicks += 1 })
    }

    private func window(_ model: StayAwakeModel) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: size, height: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: dial(model))
        window.contentView?.layoutSubtreeIfNeeded()
        // SwiftUI ignores the mouse in a window that is not up.
        window.alphaValue = 0
        window.orderFrontRegardless()
        settle()
        return window
    }

    private func settle() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }

    private func send(_ type: NSEvent.EventType, _ point: CGPoint, to window: NSWindow) {
        window.sendEvent(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        settle()
    }

    /// On the ring, a part of a turn from the top. Window coordinates go up.
    private func onRing(_ turn: Double) -> CGPoint {
        let radius = size * 0.437, angle = turn * 2 * .pi
        return CGPoint(x: size / 2 + radius * sin(angle), y: size / 2 + radius * cos(angle))
    }

    func testPressingTheVesselStartsAndStops() {
        let model = StayAwakeModel(holder: NoWakeHolder(), defaults: nil)
        let window = window(model), middle = CGPoint(x: size / 2, y: size / 2)
        for expected in [true, false] {
            send(.leftMouseDown, middle, to: window)
            send(.leftMouseUp, middle, to: window)
            XCTAssertEqual(model.isOn, expected)
        }
    }

    func testTurningTheRingChoosesALengthWithoutStarting() {
        let model = StayAwakeModel(holder: NoWakeHolder(), defaults: nil)
        let window = window(model)
        send(.leftMouseDown, onRing(0.25), to: window)
        for step in 1...5 { send(.leftMouseDragged, onRing(0.25 + 0.05 * Double(step)), to: window) }
        send(.leftMouseUp, onRing(0.5), to: window)
        XCTAssertEqual(model.length, .minutes(180))
        XCTAssertFalse(model.isOn)
        XCTAssertGreaterThan(clicks, 0)
        // On past the top, it stays at "until stopped".
        send(.leftMouseDown, onRing(0.5), to: window)
        for step in 1...11 { send(.leftMouseDragged, onRing(0.5 + 0.05 * Double(step)), to: window) }
        send(.leftMouseUp, onRing(1.05), to: window)
        XCTAssertEqual(model.length, .untilStopped)
    }

    /// Turns the ring from one point to another, in small steps.
    private func turn(from start: Double, to end: Double, in window: NSWindow) {
        for step in 1...10 {
            send(.leftMouseDragged, onRing(start + (end - start) * Double(step) / 10), to: window)
        }
    }

    /// A ring still held at the top would take a turn up from 30 minutes for
    /// one past the top, and stay where it is.
    private func expectRingFollows(_ model: StayAwakeModel, in window: NSWindow, line: UInt = #line) {
        model.stop()
        model.choose(.minutes(30))
        settle()
        send(.leftMouseDown, onRing(0.125), to: window)
        turn(from: 0.125, to: 0.25, in: window)
        send(.leftMouseUp, onRing(0.25), to: window)
        XCTAssertEqual(model.length, .minutes(60), line: line)
    }

    func testASessionCanBeTurnedToNoEndAndBackInOneGo() {
        let model = StayAwakeModel(holder: NoWakeHolder(), defaults: nil)
        let window = window(model)
        model.start(.minutes(480))
        settle()
        send(.leftMouseDown, onRing(0.75), to: window)
        turn(from: 0.75, to: 1, in: window)
        XCTAssertTrue(model.isOn)
        XCTAssertNil(model.session?.end)
        // SwiftUI keeps a view it has replaced, and its gesture, for a couple
        // of seconds.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 3))
        turn(from: 1, to: 0.75, in: window)
        XCTAssertEqual(model.length, .minutes(480))
        XCTAssertNotNil(model.session?.end)
        turn(from: 0.75, to: 1, in: window)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 3))
        send(.leftMouseUp, onRing(1), to: window)
        XCTAssertEqual(model.length, .untilStopped)
        expectRingFollows(model, in: window)
    }

    func testATurnCutShortLetsGoOfTheRing() {
        struct Host: View {
            let dial: StayAwakeDialView
            var isDisabled = false
            var body: some View { dial.disabled(isDisabled) }
        }
        let model = StayAwakeModel(holder: NoWakeHolder(), defaults: nil)
        model.length = .minutes(480)
        let window = window(model), view = NSHostingView(rootView: Host(dial: dial(model)))
        window.contentView = view
        settle()
        send(.leftMouseDown, onRing(0.75), to: window)
        turn(from: 0.75, to: 1, in: window)
        XCTAssertEqual(model.length, .untilStopped)
        view.rootView.isDisabled = true
        settle()
        view.rootView.isDisabled = false
        settle()
        send(.leftMouseUp, onRing(1), to: window)
        expectRingFollows(model, in: window)
    }

    func testNothingTicksWithoutAnythingToCount() {
        final class Ticks { var count = 0 }
        struct Host: View {
            let ticks: Ticks
            var isCounting = false
            var body: some View {
                TimelineView(Countdown(isCounting: isCounting)) { _ in
                    let _ = ticks.count += 1
                    Color.clear
                }
            }
        }
        let model = StayAwakeModel(holder: NoWakeHolder(), defaults: nil)
        let ticks = Ticks(), window = window(model), view = NSHostingView(rootView: Host(ticks: ticks))
        window.contentView = view
        for isCounting in [false, true, false] {
            view.rootView.isCounting = isCounting
            settle()
            ticks.count = 0
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 2.5))
            XCTAssertEqual(ticks.count > 0, isCounting)
            XCTAssertLessThanOrEqual(ticks.count, 3)
        }
    }
}
