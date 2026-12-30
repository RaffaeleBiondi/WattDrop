import Foundation

/// How long the Mac is to be kept awake when asked by hand.
public enum StayAwakeLength: Equatable, Codable, Sendable {
    case minutes(Int)
    case untilStopped

    /// What can be asked for in minutes.
    public static let range = 1...(24 * 60)

    public var seconds: TimeInterval? {
        if case .minutes(let minutes) = self { return TimeInterval(minutes * 60) }
        return nil
    }

    /// A few minutes more or less. Past the longest one there is no end, and
    /// back from there comes the longest one.
    public func adding(minutes: Int) -> StayAwakeLength {
        switch self {
        case .untilStopped:
            return minutes < 0 ? .minutes(Self.range.upperBound) : self
        case .minutes(let old):
            let new = old + minutes
            return new > Self.range.upperBound ? .untilStopped : .minutes(max(Self.range.lowerBound, new))
        }
    }

    /// "45m", "2h", "1h 30m", "∞".
    public var short: String {
        guard case .minutes(let minutes) = self else { return "\u{221E}" }
        let (hours, rest) = minutes.quotientAndRemainder(dividingBy: 60)
        if hours == 0 { return "\(rest)m" }
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }
}

/// The dial: where on its turn a length sits, 0 at the top and 1 back there.
///
/// Short lengths get more room than long ones, or five minutes would be a
/// hair's breadth. The end of the turn means "until stopped".
public enum StayAwakeDial {
    /// Between these the scale is even.
    static let marks: [(turn: Double, minutes: Double)] = [(0, 0), (0.25, 60), (0.5, 180), (0.75, 480), (0.96, 1440)]

    public static func turn(for length: StayAwakeLength) -> Double {
        length.seconds.map(turn(forSeconds:)) ?? 1
    }

    public static func turn(forSeconds seconds: TimeInterval) -> Double {
        let minutes = max(0, seconds / 60)
        for (low, high) in zip(marks, marks.dropFirst()) where minutes <= high.minutes {
            return low.turn + (high.turn - low.turn) * (minutes - low.minutes) / (high.minutes - low.minutes)
        }
        return marks.last!.turn
    }

    /// The length there, rounded to steps that grow with it.
    public static func length(at turn: Double) -> StayAwakeLength {
        let last = marks.last!
        // Half of the gap belongs to each side.
        guard turn < (last.turn + 1) / 2 else { return .untilStopped }
        var minutes = last.minutes
        for (low, high) in zip(marks, marks.dropFirst()) where turn < high.turn {
            minutes = low.minutes + (high.minutes - low.minutes) * (max(0, turn) - low.turn) / (high.turn - low.turn)
            break
        }
        let step: Double = minutes < 60 ? 5 : minutes < 180 ? 15 : minutes < 480 ? 30 : 60
        return .minutes(max(5, Int((minutes / step).rounded() * step)))
    }

    /// Where the pointer has taken the dial. It stops at the top instead of
    /// jumping from the shortest length to the longest.
    public static func dragged(from old: Double, to new: Double) -> Double {
        if new - old > 0.5 { return 0 }
        if old - new > 0.5 { return 1 }
        return new
    }
}

/// One stretch asked for by hand.
public struct StayAwakeSession: Equatable, Sendable {
    public let start: Date
    /// Nil for one that lasts until it is stopped.
    public var end: Date?

    public init(start: Date, end: Date?) {
        self.start = start
        self.end = end
    }

    public func remaining(at now: Date) -> TimeInterval? {
        end.map { max(0, $0.timeIntervalSince(now)) }
    }

    /// The part still to come, 1 at the start.
    public func level(at now: Date) -> Double {
        guard let end, let left = remaining(at: now), end > start else { return 1 }
        return min(1, left / end.timeIntervalSince(start))
    }
}

/// Something that keeps the Mac awake by itself for as long as it is true.
public enum StayAwakeCondition: Hashable, Sendable {
    case adapter
    case externalDisplay
    case app(StayAwakeApp)
}

public struct StayAwakeApp: Hashable, Codable, Sendable, Identifiable {
    /// The bundle identifier.
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// What the user chose. Kept between launches.
public struct StayAwakeRules: Equatable, Codable, Sendable {
    /// Otherwise the display goes dark as usual and the Mac works on behind it.
    public var keepsDisplayOn = true
    /// Go on working when the lid is closed. Takes the helper.
    public var worksWithLidClosed = false
    /// On battery, never go on below this charge. Nil for no such limit.
    public var batteryFloor: Int? = 20
    public var whilePluggedIn = false
    public var withExternalDisplay = false
    public var apps: [StayAwakeApp] = []

    public static let floors = [5, 10, 20, 30, 50]

    /// With the lid closed macOS no longer puts the Mac to sleep before the battery
    /// is empty, so below this WattDrop does, whatever was chosen.
    static let lidFloor = 5.0

    public init() {}

    /// Rules saved by an earlier version lack what was added since.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let usual = StayAwakeRules()
        keepsDisplayOn = try c.decodeIfPresent(Bool.self, forKey: .keepsDisplayOn) ?? usual.keepsDisplayOn
        worksWithLidClosed = try c.decodeIfPresent(Bool.self, forKey: .worksWithLidClosed) ?? usual.worksWithLidClosed
        // Left out when there is none.
        batteryFloor = try c.decodeIfPresent(Int.self, forKey: .batteryFloor)
        whilePluggedIn = try c.decodeIfPresent(Bool.self, forKey: .whilePluggedIn) ?? usual.whilePluggedIn
        withExternalDisplay = try c.decodeIfPresent(Bool.self, forKey: .withExternalDisplay) ?? usual.withExternalDisplay
        apps = try c.decodeIfPresent([StayAwakeApp].self, forKey: .apps) ?? usual.apps
    }

    /// Those that are true now, in the order in which they are named.
    func met(in situation: StayAwakeSituation) -> [StayAwakeCondition] {
        var met: [StayAwakeCondition] = []
        for app in apps where situation.runningApps.contains(app.id) { met.append(.app(app)) }
        if withExternalDisplay, situation.hasExternalDisplay { met.append(.externalDisplay) }
        if whilePluggedIn, situation.isPluggedIn { met.append(.adapter) }
        return met
    }
}

/// What the rules are held against.
public struct StayAwakeSituation: Equatable, Sendable {
    public var isPluggedIn: Bool
    /// Nil on a Mac with no battery.
    public var charge: Double?
    public var hasExternalDisplay: Bool
    /// Bundle identifiers.
    public var runningApps: Set<String>
    public var isLidClosed = false
    /// macOS says that the Mac is about as hot as it may get.
    public var isTooHot = false

    /// Closed, and with no other display to work on.
    var isShut: Bool { isLidClosed && !hasExternalDisplay }

    public init(isPluggedIn: Bool = true, charge: Double? = nil, hasExternalDisplay: Bool = false,
                runningApps: Set<String> = []) {
        self.isPluggedIn = isPluggedIn
        self.charge = charge
        self.hasExternalDisplay = hasExternalDisplay
        self.runningApps = runningApps
    }
}

/// Decides whether the Mac is to be kept awake, and why. Knows nothing of
/// timers or of macOS: whoever holds it calls `update` when something changed.
public struct StayAwake: Equatable, Sendable {
    public enum Hold: Equatable, Sendable {
        case session(StayAwakeSession)
        case condition(StayAwakeCondition)
    }

    /// Why a session ended without being asked to.
    public enum Ending: Equatable, Sendable { case timeIsUp, batteryIsLow }

    public private(set) var rules: StayAwakeRules
    public private(set) var situation: StayAwakeSituation
    public private(set) var session: StayAwakeSession?
    /// Conditions that were true when the user pressed Stop. They count again
    /// once they have stopped being true.
    private var dismissed: Set<StayAwakeCondition> = []
    /// Too hot to stay awake shut. A closed Mac that was let go for that cools,
    /// and held again would only get hot again, in a bag perhaps. So with the lid
    /// closed this stays true until it is opened.
    public private(set) var isTooHotForLid = false
    /// The same for the battery, whose gauge wavers. The cable ends it too.
    private var isTooLowForLid = false

    public init(rules: StayAwakeRules = StayAwakeRules(), situation: StayAwakeSituation = StayAwakeSituation()) {
        self.rules = rules
        self.situation = situation
        weighLid()
    }

    /// Running on a battery that is at the floor or below it.
    public var isBatteryLow: Bool {
        guard !situation.isPluggedIn, let charge = situation.charge, let floor = rules.batteryFloor else { return false }
        return charge <= Double(floor)
    }

    /// Whether `batteryIsLow` can still come. Never for a condition, which lets go
    /// without a word, and on the cable too, since it can be pulled out.
    public var mayEndOnLowBattery: Bool {
        session != nil && situation.charge != nil && rules.batteryFloor != nil
    }

    /// Nil when the Mac may sleep.
    public var hold: Hold? {
        if isBatteryLow { return nil }
        if let session { return .session(session) }
        return rules.met(in: situation).first { !dismissed.contains($0) }.map(Hold.condition)
    }

    /// Whether closing the lid is to leave the Mac awake. A closed Mac cools
    /// badly, and nobody sees that its battery runs out.
    public var keepsLidAwake: Bool {
        hold != nil && rules.worksWithLidClosed && !isTooHotForLid && !isTooLowForLid
    }

    /// Takes in the heat and the battery, on top of what a closed lid remembers.
    private mutating func weighLid() {
        let isClosed = situation.isLidClosed
        isTooHotForLid = situation.isTooHot || (isTooHotForLid && isClosed)
        let floor = max(StayAwakeRules.lidFloor, Double(rules.batteryFloor ?? 0))
        isTooLowForLid = !situation.isPluggedIn
            && ((situation.charge ?? 100) <= floor || (isTooLowForLid && isClosed))
    }

    /// Someone who asks for it at another display is there to see to the Mac. With
    /// none, it may be in a bag, and only opening the lid tells.
    private mutating func forgetLid() {
        guard !situation.isShut else { return }
        isTooHotForLid = false
        isTooLowForLid = false
        weighLid()
    }

    /// Behind a closed lid there is nothing to see.
    public var keepsDisplayAwake: Bool {
        hold != nil && rules.keepsDisplayOn && !(situation.isShut && keepsLidAwake)
    }

    /// The lid was closed while the Mac was kept awake, and now it is not. macOS
    /// does not catch up on the sleep it skipped.
    public var owesSleep: Bool { situation.isShut && !keepsLidAwake }

    /// Starts anew, also when a session is running. Does nothing on a low
    /// battery.
    public mutating func start(_ length: StayAwakeLength, at now: Date) {
        guard !isBatteryLow else { return }
        session = StayAwakeSession(start: now, end: length.seconds.map(now.addingTimeInterval))
        forgetLid()
    }

    /// Starts a session that ends then, or moves the end of the present one.
    public mutating func start(until end: Date, at now: Date) {
        guard !isBatteryLow, end > now else { return }
        // Without an end there was nothing to measure the rest against.
        let start = session.flatMap { $0.end == nil ? nil : $0.start } ?? now
        session = StayAwakeSession(start: start, end: end)
        forgetLid()
    }

    /// Lets the Mac sleep, also where a condition would keep it awake.
    public mutating func stop() {
        session = nil
        dismissed = Set(rules.met(in: situation))
    }

    /// A condition that has just been turned on counts even if it was dismissed.
    public mutating func set(_ new: StayAwakeRules, at now: Date) -> Ending? {
        dismissed.formIntersection(rules.met(in: situation))
        rules = new
        // Measured anew, against what may be another floor.
        isTooLowForLid = false
        return update(situation, at: now)
    }

    /// Takes in what changed, the time included.
    public mutating func update(_ new: StayAwakeSituation, at now: Date) -> Ending? {
        situation = new
        weighLid()
        dismissed.formIntersection(rules.met(in: new))
        guard let session else { return nil }
        if let end = session.end, end <= now {
            self.session = nil
            return .timeIsUp
        }
        if isBatteryLow {
            self.session = nil
            return .batteryIsLow
        }
        return nil
    }
}
