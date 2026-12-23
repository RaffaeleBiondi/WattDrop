import Foundation

/// A part of the Mac that power could be charged to.
public enum HardwareComponent: String, Sendable, Equatable, CaseIterable {
    case cpu, gpu, neuralEngine, memory, display, ssd, wifi, bluetooth
    /// The load that no reading accounts for.
    case unattributed
}

/// A fan's speed. Nothing reports a fan's wattage, so none is given.
public struct FanReading: Equatable, Sendable {
    public let rpm: Double

    public init(rpm: Double) {
        self.rpm = rpm
    }
}

/// An SMC key that reports the power of one component.
///
/// Apple documents none of these. A key earns a place in `verified` for one
/// model by an experiment that moves that component and nothing else, because
/// the same four letters can mean something different on the next Mac.
public struct PowerSensor: Equatable, Sendable {
    public let component: HardwareComponent
    public let key: String
    /// As in `hw.model`, e.g. "Mac17,2".
    public let model: String

    public init(component: HardwareComponent, key: String, model: String) {
        self.component = component
        self.key = key
        self.model = model
    }

    /// Keys that look right and are not proved. Never read, never shown.
    public static let candidates = [
        PowerSensor(component: .memory, key: "PZD1", model: "Mac17,2"),
    ]

    /// Keys whose meaning has been established.
    ///
    /// `PBLR` on an M5 MacBook Pro: three swings of the built-in display between
    /// 10% and 100% brightness took it from 0.27 W to 5.3 W and back, and moved
    /// none of the other 52 power keys.
    public static let verified = [
        PowerSensor(component: .display, key: "PBLR", model: "Mac17,2"),
    ]

    public static func usable(on model: String, from table: [PowerSensor] = verified) -> [PowerSensor] {
        table.filter { $0.model == model }
    }
}

/// One line of the breakdown.
public struct HardwareRow: Equatable, Sendable, Identifiable {
    public enum Provenance: Equatable, Sendable {
        /// The whole component, from a counter or sensor.
        case measured
        /// Only a part of it: for the CPU, the user's own processes.
        case partial
        /// What is left of the load once the other rows are taken out.
        case remainder
    }

    public struct Split: Equatable, Sendable {
        public let performanceWatts: Double
        public let efficiencyWatts: Double

        public init(performanceWatts: Double, efficiencyWatts: Double) {
            self.performanceWatts = performanceWatts
            self.efficiencyWatts = efficiencyWatts
        }
    }

    public let component: HardwareComponent
    public let watts: Double
    /// Share of the Mac's load, 0...1.
    public let share: Double
    public let provenance: Provenance
    /// Performance and efficiency cores, for the CPU when known.
    public let split: Split?

    public var id: HardwareComponent { component }
}

/// Where the Mac's own load goes, by component.
///
/// The rows always add up to the load exactly. Readings come from different
/// sensors, taken over slightly different moments, so on a sudden drop they can
/// add up to more than it. They are then all scaled down by the same factor:
/// their proportions are still right, no row is singled out to pay for the
/// mismatch, and the remainder is zero rather than negative. `isScaled` says
/// that it happened.
public struct HardwareBreakdown: Equatable, Sendable {
    /// Always in the same order, so rows do not trade places as watts move,
    /// with the remainder last. Empty when there is no load to divide.
    public let rows: [HardwareRow]
    public let fans: [FanReading]
    /// Components with no reading on this Mac.
    public let unavailable: [HardwareComponent]
    /// Components that may have a sensor which has not been identified. Their
    /// power is in the remainder too.
    public let unidentified: [HardwareComponent]
    public let isScaled: Bool
    /// The counters have not run long enough to say what is unavailable.
    public let isSettling: Bool

    /// - Parameters:
    ///   - macLoad: `PowerSnapshot.macLoad`, accessories already taken out.
    ///   - processes: stands in for the CPU when its counter cannot be used.
    ///   - sensors: watts from verified SMC sensors.
    public init(
        macLoad: Double,
        energy: EnergyReadings?,
        processes: ProcessCPUPower?,
        sensors: [HardwareComponent: Double] = [:],
        fans: [FanReading] = [],
        isSettling: Bool = false
    ) {
        var parts: [(component: HardwareComponent, watts: Double,
                     provenance: HardwareRow.Provenance, split: HardwareRow.Split?)] = []
        func add(_ component: HardwareComponent, _ watts: Double?) {
            guard let watts, watts.isFinite, watts >= 0 else { return }
            parts.append((component, watts, .measured, nil))
        }

        if let cpu = energy?.cpu, cpu.isFinite, cpu >= 0 {
            var split: HardwareRow.Split?
            if let p = energy?.performanceCores, let e = energy?.efficiencyCores {
                split = .init(performanceWatts: p, efficiencyWatts: e)
            }
            parts.append((.cpu, cpu, .measured, split))
        } else if let processes, processes.watts.isFinite, processes.watts >= 0 {
            parts.append((.cpu, processes.watts, .partial, .init(
                performanceWatts: processes.performanceWatts,
                efficiencyWatts: processes.efficiencyWatts)))
        }
        add(.gpu, energy?.gpu)
        add(.neuralEngine, energy?.neuralEngine)
        // The counter covers the whole of memory by definition; a sensor only
        // as far as the experiment that verified it.
        add(.memory, energy?.memory ?? sensors[.memory])
        add(.display, sensors[.display])

        let found = Set(parts.map(\.component))
        unavailable = [.cpu, .gpu, .neuralEngine, .ssd, .wifi, .bluetooth].filter { !found.contains($0) }
        unidentified = [.memory, .display].filter { !found.contains($0) }
        self.fans = fans
        self.isSettling = isSettling

        guard macLoad.isFinite, macLoad > 0 else {
            rows = []
            isScaled = false
            return
        }
        let total = parts.reduce(0) { $0 + $1.watts }
        let scale = total > macLoad ? macLoad / total : 1
        isScaled = scale < 1
        let remainder = isScaled ? 0 : max(0, macLoad - total)
        rows = parts.map { part in
            HardwareRow(
                component: part.component,
                watts: part.watts * scale,
                share: min(1, part.watts * scale / macLoad),
                provenance: part.provenance,
                split: part.split.map {
                    .init(performanceWatts: $0.performanceWatts * scale,
                          efficiencyWatts: $0.efficiencyWatts * scale)
                }
            )
        } + [HardwareRow(component: .unattributed, watts: remainder, share: remainder / macLoad,
                         provenance: .remainder, split: nil)]
    }
}

/// Text for the breakdown. A small reading must not round to nothing, since
/// nothing is exactly what the section promises never to claim by accident.
public enum HardwareFormat {
    public static func watts(_ w: Double) -> String {
        if w <= 0 { return "0 W" }
        return w < 0.05 ? "<0.1 W" : String(format: "%.1f W", w)
    }

    public static func percent(_ share: Double) -> String {
        if share <= 0 { return "0%" }
        return share < 0.005 ? "<1%" : String(format: "%.0f%%", share * 100)
    }

    /// Nil on a Mac with no fans.
    public static func fans(_ fans: [FanReading]) -> String? {
        guard !fans.isEmpty else { return nil }
        guard fans.contains(where: { $0.rpm >= 0.5 }) else { return "Off" }
        return fans.map { String(format: "%.0f", $0.rpm) }.joined(separator: " / ") + " rpm"
    }
}
