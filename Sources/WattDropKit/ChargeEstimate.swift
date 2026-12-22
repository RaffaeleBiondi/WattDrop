import Foundation

/// How long charging still takes at the rate it is going.
public struct ChargeEstimate: Equatable, Sendable {
    /// Seconds to 80%, or nil once past it.
    public let toEighty: TimeInterval?
    /// Seconds to 100%. Too short in practice near the end, where charging
    /// slows down.
    public let toFull: TimeInterval

    /// Nil unless the pack is really filling.
    public init?(percent: Double, fullWh: Double?, watts: Double) {
        guard let fullWh, fullWh > 0, watts > 1, percent < 99.5 else { return nil }
        func seconds(to target: Double) -> TimeInterval { (target - percent) / 100 * fullWh / watts * 3600 }
        toEighty = percent < 79.5 ? seconds(to: 80) : nil
        toFull = seconds(to: 100)
    }
}
