import Foundation

public enum ChargeDefaults {
    /// What turning the limit on for the first time asks for. The range is part
    /// of it: a burst of work that needs more than the adapter gives takes a few
    /// percent out of the battery, and those are not worth charging back.
    public static let standard = ChargeSettings(limit: 80, resumeBelow: 70)!
    /// Celsius, for when the heat pause is first turned on.
    public static let heatLimit = 35.0
}

/// The charge controls as they stand while being moved. Whatever is done to it,
/// `settings` is valid.
public struct ChargeDraft: Equatable, Sendable {
    /// Off, the battery charges to 100%.
    public var isLimited: Bool
    public private(set) var limit: Int
    public private(set) var hasRange: Bool
    public private(set) var resumeBelow: Int
    public var pausesForHeat: Bool
    public private(set) var heatLimit: Double

    /// - Parameters:
    ///   - settings: what is in force. Nil when nothing has been asked yet.
    ///   - last: the limit from before it was turned off, to come back to.
    public init(_ settings: ChargeSettings?, last: ChargeSettings? = nil) {
        let isLimited = settings.map(Self.limits) ?? false
        let shown = isLimited ? settings! : last.flatMap { Self.limits($0) ? $0 : nil } ?? ChargeDefaults.standard
        self.isLimited = isLimited
        limit = shown.limit
        hasRange = shown.resumeBelow != nil
        resumeBelow = shown.resumeBelow ?? Self.lowerEnd(for: shown.limit)
        pausesForHeat = settings?.heatLimit != nil
        heatLimit = settings?.heatLimit ?? last?.heatLimit ?? ChargeDefaults.heatLimit
    }

    private static func limits(_ settings: ChargeSettings) -> Bool {
        settings.limit < 100 || settings.resumeBelow != nil
    }

    /// Ten below, as in the standard settings.
    private static func lowerEnd(for limit: Int) -> Int { max(ChargeSettings.limits.lowerBound, limit - 10) }

    /// Where the lower end can go. Nil when the limit leaves no room for one.
    public var resumeRange: ClosedRange<Int>? {
        let top = limit - ChargeSettings.smallestRange
        return top >= ChargeSettings.limits.lowerBound ? ChargeSettings.limits.lowerBound...top : nil
    }

    public mutating func setLimit(_ percent: Int) {
        limit = min(max(percent, ChargeSettings.limits.lowerBound), ChargeSettings.limits.upperBound)
        guard let range = resumeRange else {
            hasRange = false
            return
        }
        if !range.contains(resumeBelow) { resumeBelow = Self.lowerEnd(for: limit) }
    }

    public mutating func setRange(_ on: Bool) { hasRange = on && resumeRange != nil }

    public mutating func setResumeBelow(_ percent: Int) {
        guard let range = resumeRange else { return }
        resumeBelow = min(max(percent, range.lowerBound), range.upperBound)
    }

    public mutating func setHeatLimit(_ celsius: Double) {
        heatLimit = min(max(celsius, ChargeSettings.heatLimits.lowerBound), ChargeSettings.heatLimits.upperBound)
    }

    public var settings: ChargeSettings { settings(over: nil) }

    /// - Parameter own: the limit macOS holds although none was asked for here.
    ///   Choosing something else, such as the heat pause, must not take it away.
    public func settings(over own: Int?) -> ChargeSettings {
        ChargeSettings(limit: isLimited ? limit : own ?? 100, resumeBelow: isLimited && hasRange ? resumeBelow : nil,
                       heatLimit: pausesForHeat ? heatLimit : nil) ?? ChargeDefaults.standard
    }

    /// Whether applying it makes macOS run the Mac off the battery for a while,
    /// cable or not. Not when a limit as low is in force already.
    public func startsDraining(from percent: Double, registered: Int?) -> Bool {
        isLimited && Double(limit) < percent.rounded() && limit < registered ?? 100
    }
}

/// What the helper is doing with the charge, in words.
public enum ChargeWords {
    public static func title(_ status: ChargeStatus, isCharging: Bool) -> String {
        let limit = status.settings?.limit ?? status.registeredLimit ?? 100
        switch status.activity {
        case .unlimited: return own(status).map { "macOS holds a limit of \($0)%" } ?? "No limit"
        case .chargingToLimit: return isCharging ? "Charging to \(limit)%" : "Waiting to charge to \(limit)%"
        case .atLimit: return "Holding at the limit"
        case .drainingToLimit: return "Running off the battery down to \(limit)%"
        case .holdingInRange: return "Holding inside the range"
        case .pausedForHeat: return "Paused while the battery cools down"
        case .chargingToFullOnce: return isCharging ? "Charging to 100% this once" : "Waiting to charge to 100%"
        case .fullOnce: return "Full until you unplug"
        case .calibrating: return "macOS is recalibrating the battery"
        case .onBattery: return "On battery"
        }
    }

    /// The limit of macOS's own that is in force when none was asked for here.
    private static func own(_ status: ChargeStatus) -> Int? {
        status.settings == nil ? status.registeredLimit.flatMap { $0 < 100 ? $0 : nil } : nil
    }

    /// Whether macOS holds a limit that these settings cannot have asked for,
    /// so that asking again makes sense.
    public static func isReplaced(_ status: ChargeStatus) -> Bool {
        guard status.problem != nil, let settings = status.settings, let registered = status.registeredLimit
        else { return false }
        return !((settings.resumeBelow ?? settings.limit)...settings.limit).contains(registered)
    }

    public static func detail(_ status: ChargeStatus) -> String? {
        switch status.activity {
        case .unlimited: return own(status) != nil ? "It was not set by WattDrop." : "The battery charges to 100%."
        case .chargingToLimit: return nil
        case .atLimit: return "The Mac runs off the adapter."
        case .drainingToLimit:
            return "The charge is above the limit. macOS uses it up first, even with the cable in."
        case .holdingInRange:
            guard let low = status.settings?.resumeBelow else { return nil }
            return "Charging starts again below \(low)%."
        case .pausedForHeat:
            guard let heat = status.settings?.heatLimit else { return nil }
            return String(format: "Charging stopped above %.0f\u{00B0}C. It goes on once the battery is 2\u{00B0} cooler.", heat)
        case .chargingToFullOnce, .fullOnce: return "The limit comes back when you unplug."
        case .calibrating: return "It charges past the limit to measure the battery. The limit comes back by itself."
        case .onBattery:
            guard let limit = status.registeredLimit, limit < 100 else { return nil }
            return "The limit applies when the cable is in."
        }
    }
}
