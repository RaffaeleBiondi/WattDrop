import Foundation
import WattDropKit

/// What the charge rules need to know about the battery.
public struct ChargeReading: Equatable, Sendable {
    public var percent: Int
    public var isCharging: Bool
    public var externalPower: Bool
    /// Celsius. Nil when no sensor answers.
    public var temperature: Double?

    public init(percent: Int, isCharging: Bool, externalPower: Bool, temperature: Double?) {
        self.percent = percent
        self.isCharging = isCharging
        self.externalPower = externalPower
        self.temperature = temperature
    }
}

public protocol ChargeReadingSource: AnyObject {
    /// Nil without a battery.
    func read() -> ChargeReading?
}

public final class SystemChargeReading: ChargeReadingSource {
    private var smc = SMCReader()

    public init() {}

    public func read() -> ChargeReading? {
        // Zero is also what a missing figure reads as, and no limit may follow that.
        guard let source = PowerReader.readPowerSources(), source.percent > 0 else { return nil }
        // Rounded up: a limit one below the charge would have macOS drain it.
        return ChargeReading(
            percent: Int(source.percent.rounded(.up)), isCharging: source.isCharging,
            externalPower: source.externalConnected, temperature: temperature())
    }

    /// macOS 27 publishes the pack's temperature only through the SMC, whose
    /// connection can go stale over a sleep. Zero is what an absent sensor reads.
    private func temperature() -> Double? {
        if smc?.double("TB0T") == nil, smc?.reconnect() != true { smc = SMCReader() }
        guard let celsius = smc?.double("TB0T"), celsius > 0, celsius < 100 else { return nil }
        return celsius
    }
}
