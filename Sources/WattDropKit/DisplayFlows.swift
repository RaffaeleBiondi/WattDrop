import Foundation

/// Who takes part in the diagram.
public enum FlowNodeID: Hashable, Sendable {
    case adapter
    case battery
    case mac
    /// One port, by `DevicePower.id`.
    case device(String)
}

/// The figures the diagram prints, rounded once and made to add up.
///
/// Rounding each number by itself leaves sums that are a hundredth out, which
/// is all it takes to make a diagram about conservation look wrong. So what is
/// consumed is rounded to whole centiwatts, and what supplies it is *derived*
/// by adding those up. Integers cannot drift.
public struct DisplayFlows: Equatable, Sendable {
    public struct Flow: Equatable, Sendable, Identifiable {
        public let id: FlowNodeID
        public let centiwatts: Int
        public var watts: Double { Double(centiwatts) / 100 }

        public init(id: FlowNodeID, centiwatts: Int) {
            self.id = id
            self.centiwatts = centiwatts
        }
    }

    /// What the pack is doing, by the same figures the diagram shows.
    public enum BatteryState: Equatable, Sendable {
        case charging, discharging, holding
    }

    /// Adapter, then the battery when it is giving.
    public let sources: [Flow]
    /// The Mac, the battery when it is taking, then each device.
    public let sinks: [Flow]

    public var isEmpty: Bool { sinks.isEmpty }

    public var battery: BatteryState {
        if sources.contains(where: { $0.id == .battery }) { return .discharging }
        if sinks.contains(where: { $0.id == .battery }) { return .charging }
        return .holding
    }

    public init(_ snapshot: PowerSnapshot) {
        var sinks: [Flow] = []
        func sink(_ id: FlowNodeID, _ watts: Double) {
            let rounded = Self.centiwatts(watts)
            if rounded > Self.negligible { sinks.append(Flow(id: id, centiwatts: rounded)) }
        }
        sink(.mac, snapshot.macLoad)
        // Without an adapter there is nothing to charge from, whatever a sensor
        // that has not caught up with the cable still says.
        if snapshot.externalConnected { sink(.battery, snapshot.batteryInput) }
        for device in snapshot.devices { sink(.device(device.id), device.watts) }

        let used = sinks.reduce(0) { $0 + $1.centiwatts }
        var battery = used
        if snapshot.externalConnected {
            battery = min(used, Self.centiwatts(snapshot.batteryOutput))
            if battery <= Self.negligible { battery = 0 }
            // The same courtesy the other way round: an adapter giving a
            // hundredth of a watt is not worth a card.
            if used - battery <= Self.negligible { battery = used }
        }

        var sources: [Flow] = []
        if used > battery { sources.append(Flow(id: .adapter, centiwatts: used - battery)) }
        if battery > 0 { sources.append(Flow(id: .battery, centiwatts: battery)) }
        self.sources = sources
        self.sinks = sinks
    }

    /// At or below this a flow is noise and gets no card.
    private static let negligible = 1

    private static func centiwatts(_ watts: Double) -> Int {
        guard watts.isFinite, watts > 0 else { return 0 }
        return Int((min(watts, 100_000) * 100).rounded())
    }
}
