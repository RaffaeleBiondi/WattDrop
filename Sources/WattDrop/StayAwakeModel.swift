import AppKit
import CoreGraphics
import WattDropKit

/// Keeps the Mac awake for as long as `StayAwake` says so.
///
/// Nothing here is polled. It looks again when macOS announces that the power,
/// the displays or the running apps have changed, and when the time is up.
@MainActor
final class StayAwakeModel: ObservableObject {
    @Published private(set) var state: StayAwake
    /// What Start asks for.
    @Published var length: StayAwakeLength {
        didSet { store(length, Self.lengthKey) }
    }
    /// macOS refused the request, which it is not known to do.
    @Published private(set) var hasFailed = false
    /// Whether someone is looking. Unseen, nothing moves.
    @Published var isPanelOpen = false
    @Published var isPageVisible = false

    /// Called when a session ends by itself.
    var onEnding: ((StayAwake.Ending) -> Void)?
    /// Called when the user starts or changes a session that a low battery may end,
    /// so before there is anything to tell them about it.
    var onNoticeAhead: (() -> Void)?
    /// Called when the lid closes on a Mac that goes on working.
    var onShut: (() -> Void)?

    private let holder: WakeHolding
    private let defaults: UserDefaults?
    private var timer: Timer?
    private var lid: LidWatcher?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    private static let rulesKey = "stayAwakeRules", lengthKey = "stayAwakeLength"

    /// - Parameter defaults: nil for renders, which must leave no trace.
    init(holder: WakeHolding, defaults: UserDefaults?) {
        self.holder = holder
        self.defaults = defaults
        func saved<T: Decodable>(_ key: String) -> T? {
            defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
        }
        state = StayAwake(rules: saved(Self.rulesKey) ?? StayAwakeRules())
        length = saved(Self.lengthKey) ?? .minutes(60)
    }

    /// For renders and tests: starts out like that, and asks macOS for nothing.
    init(fixed state: StayAwake, length: StayAwakeLength) {
        holder = NoWakeHolder()
        defaults = nil
        self.state = state
        self.length = length
    }

    deinit {
        timer?.invalidate()
        for (center, observer) in observers { center.removeObserver(observer) }
    }

    /// Starts following the Mac.
    func follow() {
        let workspace = NSWorkspace.shared.notificationCenter
        // A list of running apps arrives a moment after the news about it.
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didWakeNotification] {
            observe(workspace, name)
        }
        observe(.default, NSApplication.didChangeScreenParametersNotification)
        observe(.default, ProcessInfo.thermalStateDidChangeNotification)
        lid = LidWatcher { [weak self] in MainActor.assumeIsolated { self?.look() } }
        look()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.look() } }
        }
        observers.append((center, observer))
    }

    // MARK: - what the user asks for

    var rules: StayAwakeRules {
        get { state.rules }
        set {
            guard newValue != state.rules else { return }
            store(newValue, Self.rulesKey)
            change { $0.set(newValue, at: Date()) }
            tellOfNotice()
        }
    }

    var isOn: Bool { state.hold != nil }

    var session: StayAwakeSession? {
        if case .session(let session) = state.hold { return session }
        return nil
    }

    func toggle() { isOn ? stop() : start() }

    func start() {
        change { [length] in $0.start(length, at: Date()); return nil }
        tellOfNotice()
    }

    func start(_ length: StayAwakeLength) {
        self.length = length
        start()
    }

    func start(until end: Date) {
        change { $0.start(until: end, at: Date()); return nil }
        tellOfNotice()
    }

    func stop() { change { $0.stop(); return nil } }

    private func tellOfNotice() {
        if state.mayEndOnLowBattery { onNoticeAhead?() }
    }

    /// Sets the length, and starts anew with it if the Mac is being kept awake.
    func choose(_ length: StayAwakeLength) {
        self.length = length
        if isOn { start() }
    }

    /// Adds to what is left of a session, or else to the length.
    func add(minutes: Int) {
        guard let session else { return choose(length.adding(minutes: minutes)) }
        guard let end = session.end else {
            if minutes < 0 { choose(length.adding(minutes: minutes)) }
            return
        }
        let new = end.addingTimeInterval(TimeInterval(minutes * 60))
        // Taking away more than is left would end it, which is what Stop is for.
        let longest = Date(timeIntervalSinceNow: TimeInterval(StayAwakeLength.range.upperBound * 60))
        if new > Date(timeIntervalSinceNow: 30) { start(until: min(new, longest)) }
    }

    // MARK: - what the Mac does

    /// Nil on a Mac with no battery.
    func powerChanged(_ snapshot: PowerSnapshot?) {
        var situation = state.situation
        situation.isPluggedIn = snapshot?.externalConnected ?? true
        situation.charge = snapshot?.percent
        update(situation)
    }

    private func look() {
        var situation = state.situation
        situation.hasExternalDisplay = Self.hasExternalDisplay()
        situation.isLidClosed = MacLid.isClosed() ?? false
        situation.isTooHot = ProcessInfo.processInfo.thermalState == .critical
        situation.runningApps = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        update(situation)
    }

    /// Also how a render or a test says what is going on.
    func update(_ situation: StayAwakeSituation) {
        change { $0.update(situation, at: Date()) }
    }

    /// Displays that are asleep count too: they are still connected.
    private static func hasExternalDisplay() -> Bool {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &displays, &count) == .success else { return false }
        return displays.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 }
    }

    /// The one way anything changes: decides, tells macOS, and sets the alarm.
    private func change(_ edit: (inout StayAwake) -> StayAwake.Ending?) {
        var new = state
        let ending = edit(&new)
        let isShutting = new.situation.isLidClosed && !state.situation.isLidClosed
        if new != state { state = new }

        let request: WakeRequest? = new.hold == nil ? nil : new.keepsDisplayAwake ? .systemAndDisplay : .system
        let failed = !holder.hold(request)
        if failed != hasFailed { hasFailed = failed }

        let end = new.session?.end
        if timer?.fireDate != end {
            timer?.invalidate()
            timer = end.map { end in
                let timer = Timer(fire: end, interval: 0, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.timeIsUp() }
                }
                RunLoop.main.add(timer, forMode: .common)
                return timer
            }
        }
        if isShutting, new.keepsLidAwake, !new.situation.hasExternalDisplay { onShut?() }
        if let ending { onEnding?(ending) }
    }

    private func timeIsUp() {
        timer = nil
        update(state.situation)
    }

    private func store<T: Encodable>(_ value: T, _ key: String) {
        guard let defaults, let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }
}

/// Never asks macOS for anything.
final class NoWakeHolder: WakeHolding {
    func hold(_ request: WakeRequest?) -> Bool { true }
}

/// The words for all of it.
enum StayAwakeText {
    static func clock(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(date) ? time : "\(time) tomorrow"
    }

    /// What is left, to the second.
    static func countdown(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.up))
        let (hours, minutes, rest) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }

    static func reason(_ condition: StayAwakeCondition) -> String {
        switch condition {
        case .adapter: "while plugged in"
        case .externalDisplay: "while a display is connected"
        case .app(let app): "while \(app.name) is open"
        }
    }

    /// After the title of the section, and in the tooltip. Nil when off.
    static func note(_ hold: StayAwake.Hold?) -> String? {
        switch hold {
        case nil: nil
        case .session(let session): session.end.map { "until \(clock($0))" } ?? "until you stop it"
        case .condition(let condition): reason(condition)
        }
    }

    static let lidTitle = "Keep working with the lid closed"

    static func lid(_ state: StayAwake, isHeld: Bool, problem: String? = nil) -> String {
        if let problem { return problem }
        if state.rules.worksWithLidClosed, state.isTooHotForLid {
            return state.situation.isLidClosed ? "Off until you open the lid, because the Mac got very hot"
                : "Off for now, because the Mac is very hot"
        }
        if isHeld { return "On now. The display goes dark, and Sleep in the Apple menu does nothing until you stop" }
        return "The display goes dark and the Mac works on. Leave it where air gets to it, not in a bag"
    }
}
