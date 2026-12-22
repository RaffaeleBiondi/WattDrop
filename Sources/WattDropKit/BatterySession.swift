import Foundation

/// A stretch without a cable: since the last unplugging, or the one before the
/// cable came back.
///
/// Energy comes from what the pack held at each end, not from adding readings
/// up, so time asleep and time when the app was not running are included.
public struct BatterySession: Codable, Equatable, Sendable {
    public var start: Date
    public var startWh: Double
    /// Nil while it lasts.
    public var end: Date?
    public var latestWh: Double
    /// True when the cable was already out at the first reading, so the real
    /// start is earlier and unknown.
    public var startedUnseen: Bool

    public init(start: Date, startWh: Double, end: Date?, latestWh: Double, startedUnseen: Bool) {
        self.start = start
        self.startWh = startWh
        self.end = end
        self.latestWh = latestWh
        self.startedUnseen = startedUnseen
    }

    public struct Summary: Equatable, Sendable {
        public let isOver: Bool
        public let startedUnseen: Bool
        public let seconds: TimeInterval
        public let usedWh: Double
        public var averageWatts: Double { usedWh / (seconds / 3600) }
    }

    /// Nil in the first minute, when the figures would be noise, and for a
    /// session that ended more than a day ago, like the rest of the history.
    public func summary(at now: Date) -> Summary? {
        let seconds = (end ?? now).timeIntervalSince(start)
        let usedWh = startWh - latestWh
        guard seconds >= 60, usedWh > 0 else { return nil }
        if let end, now.timeIntervalSince(end) > 86_400 { return nil }
        return Summary(isOver: end != nil, startedUnseen: startedUnseen, seconds: seconds, usedWh: usedWh)
    }
}

/// Follows the cable from reading to reading.
public struct BatterySessionTracker {
    public private(set) var session: BatterySession?
    /// Whether the last reading was on battery. Nil before the first.
    private var wasOnBattery: Bool?

    /// - Parameter saved: what the last run left behind.
    public init(saved: BatterySession? = nil) { session = saved }

    /// Returns whether a session began or ended, which is when it is worth
    /// saving: how it goes on in between can be read off the pack again.
    @discardableResult
    public mutating func add(_ snapshot: PowerSnapshot, at now: Date) -> Bool {
        guard let wh = snapshot.remainingWh, wh > 0 else { return false }
        let before = session
        defer { wasOnBattery = !snapshot.externalConnected }

        if snapshot.externalConnected {
            guard let open = session, open.end == nil else { return false }
            if wasOnBattery == true {
                session?.end = now
            } else {
                // Plugged in while the app was not running: when is unknown.
                session = nil
            }
            return session != before
        }

        if let open = session, open.end == nil,
           // A pack that gained charge was plugged in unseen since.
           wasOnBattery == true || wh <= open.latestWh + 0.3 {
            session?.latestWh = wh
            return false
        }
        session = BatterySession(start: now, startWh: wh, end: nil, latestWh: wh,
                                 startedUnseen: wasOnBattery == nil)
        return true
    }
}
