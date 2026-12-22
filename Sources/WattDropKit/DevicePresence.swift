import Foundation

/// Decides whether a port has something on it worth drawing.
///
/// The bar for appearing is higher than the bar for staying: a port leaks a few
/// milliwatts with only a cable in it, and a full phone sips and pauses. One
/// threshold would make an entry blink, and the whole diagram with it.
struct DevicePresence {
    /// Watts that make a device appear.
    static let appears = 0.10
    /// Watts below which it may be gone.
    static let lingers = 0.03
    /// Seconds it must stay below that before it is taken as gone.
    static let patience: TimeInterval = 5

    private(set) var isPresent = false
    private var quietSince: TimeInterval?

    /// - Parameters:
    ///   - watts: the draw, or nil when it could not be read. That is treated
    ///     as a lull: the device stays for now, but not for ever.
    ///   - connected: false once the port itself says the cable is out, which
    ///     outranks a sensor that can be a second behind.
    ///   - now: monotonic seconds, from the same clock on every call.
    @discardableResult
    mutating func update(watts: Double?, connected: Bool, at now: TimeInterval) -> Bool {
        guard connected else {
            isPresent = false
            quietSince = nil
            return false
        }
        if isPresent {
            if let watts, watts >= Self.lingers {
                quietSince = nil
            } else if let since = quietSince {
                if now - since >= Self.patience {
                    isPresent = false
                    quietSince = nil
                }
            } else {
                // Counted from the first quiet reading, not the last busy one:
                // readings can be 15 s apart, and one alone proves no lull.
                quietSince = now
            }
        } else if let watts, watts >= Self.appears {
            isPresent = true
        }
        return isPresent
    }
}

/// When to look a port up in the registry after something about it changed.
///
/// Power arrives before USB does: a device needs up to a few seconds to
/// enumerate, a hub longer. Looking costs far more than reading a sensor, so
/// there are a few looks, further and further apart, and then none until the
/// next change.
struct LookSchedule {
    private static let offsets: [TimeInterval] = [0, 1, 3, 6, 10]

    private var start: TimeInterval = 0
    private var next = offsets.count

    mutating func restart(at now: TimeInterval) {
        start = now
        next = 0
    }

    /// True when a look is due, which this call then uses up. A caller that
    /// comes back late gets one look for all it missed, not one for each.
    mutating func isDue(at now: TimeInterval) -> Bool {
        let missed = Self.offsets[next...].prefix { start + $0 <= now }.count
        next += missed
        return missed > 0
    }

    mutating func finish() {
        next = Self.offsets.count
    }
}
