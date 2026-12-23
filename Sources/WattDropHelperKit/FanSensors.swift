import Foundation
import IOKit
import WattDropKit

/// What the fan controller needs to see. Nil always means it could not be read.
public protocol FanSensing: AnyObject {
    /// The hottest CPU or GPU sensor, in Celsius.
    func hottest() -> Double?
    func rpm(fan: Int) -> Double?
    func target(fan: Int) -> Double?
    /// See `FanMode`.
    func mode(fan: Int) -> Int?
}

/// Makes one temperature of many sensors, or says that they cannot be trusted.
///
/// A fan that follows the maximum of whatever still answers would slow down when
/// the hottest sensors are the ones that went silent.
public struct ChipTemperature {
    public enum Part: Sendable { case cpu, gpu }

    /// Outside this a sensor is asleep or broken.
    public static let plausible: ClosedRange<Double> = 10...130

    /// The parts that have answered before, and so have to go on answering.
    private var answered: Set<Part> = []

    public init() {}

    /// The part of the chip a key belongs to. Nil for everything else.
    ///
    /// By the names known for this Mac, and by the letters where a chip is not
    /// known: `Tp` and `Te` are the CPU's cores, `Tg` the GPU's.
    public static func part(of key: String, in catalog: TemperatureCatalog = .current) -> Part? {
        switch catalog.group(of: key) {
        case .superCores, .efficiencyCores: return .cpu
        case .gpu: return .gpu
        case .battery, .other:
            if key.hasPrefix("Tp") || key.hasPrefix("Te") { return .cpu }
            return key.hasPrefix("Tg") ? .gpu : nil
        }
    }

    /// One pass over all sensors. A value is nil where the SMC did not answer.
    ///
    /// Nil unless at least two sensors make sense, since a single one could be
    /// stuck. Nil too if a part has stopped answering, or if no core has a
    /// temperature: a sleeping one may have none, but this runs on one that is
    /// awake.
    public mutating func hottest(of readings: [(part: Part, celsius: Double?)]) -> Double? {
        let answering = Set(readings.filter { $0.celsius != nil }.map(\.part))
        defer { answered.formUnion(answering) }
        guard answered.isSubset(of: answering) else { return nil }

        let sound = readings.compactMap { reading -> (part: Part, celsius: Double)? in
            guard let celsius = reading.celsius, Self.plausible.contains(celsius) else { return nil }
            return (reading.part, celsius)
        }
        guard sound.count >= 2, sound.contains(where: { $0.part == .cpu }) else { return nil }
        return sound.map(\.celsius).max()
    }
}

/// What it takes to find the fans, so that it can be tested without any.
public protocol FanKeyReading {
    func double(_ key: String) -> Double?
    /// Nil when the SMC did not answer, which is not the same as saying no.
    func has(_ key: String) -> Bool?
    func describe(_ key: String) -> (type: String, size: Int, bytes: [UInt8])?
}

extension SMCReader: FanKeyReading {}

/// The real sensors, read through `SMCReader`.
public final class SMCFanSensors: FanSensing {
    private let reader: SMCReader
    private var chipKeys: [(key: String, part: ChipTemperature.Part)] = []
    private var chip = ChipTemperature()
    private let modeKeys: [Int: String]

    public init(reader: SMCReader, fans: [Fan]) {
        self.reader = reader
        modeKeys = Dictionary(fans.map { ($0.index, $0.modeKey.name(fan: $0.index)) },
                              uniquingKeysWith: { first, _ in first })
    }

    public func hottest() -> Double? {
        // Looked for once, the first time it matters: it takes a few thousand
        // calls. The keys do not change while the machine is on.
        if chipKeys.isEmpty { chipKeys = Self.chipKeys(reader) ?? [] }
        if let value = read() { return value }
        // The connection can go stale across sleep.
        reader.reconnect()
        return read()
    }

    private func read() -> Double? {
        chip.hottest(of: chipKeys.map { ($0.part, reader.double($0.key)) })
    }

    public func rpm(fan: Int) -> Double? { value("F\(fan)Ac") }
    public func target(fan: Int) -> Double? { value("F\(fan)Tg") }
    public func mode(fan: Int) -> Int? { modeKeys[fan].flatMap(value).map { Int($0) } }

    /// The machine has no SMC at all, which is different from one that does not
    /// answer.
    public static var isMissing: Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { return true }
        IOObjectRelease(service)
        return false
    }

    private func value(_ key: String) -> Double? {
        if reader.double(key) == nil { reader.reconnect() }     // as above
        guard let value = reader.double(key), value.isFinite, value >= 0, value < 100_000 else { return nil }
        return value
    }

    /// The fans that have the keys `SMCWriter` knows, in the form it writes them.
    /// A Mac whose fans use other keys counts as having none that can be
    /// controlled.
    ///
    /// Nil if anything went unanswered, which is worth another try: a fan that is
    /// overlooked here is one that an earlier helper may have left held, and that
    /// nobody would give back.
    public static func fans(_ reader: FanKeyReading) -> [Fan]? {
        if reader.has("FNum") == false { return [] }
        guard let count = reader.double("FNum"), count.isFinite, count >= 0 else { return nil }
        var fans: [Fan] = []
        for index in 0..<min(10, Int(count)) {
            // Unanswered is not absent, so the other spelling settles nothing then.
            var modeKey: FanModeKey?
            for key in FanModeKey.allCases {
                guard let isThere = reader.has(key.name(fan: index)) else { return nil }
                if isThere { modeKey = key; break }
            }
            guard let modeKey else { continue }
            let keys = [modeKey.name(fan: index)] + ["Tg", "Mn", "Mx"].map { "F\(index)" + $0 }
            let present = keys.map(reader.has)
            if present.contains(false) { continue }
            guard !present.contains(nil),
                  let mode = reader.describe(keys[0]), let target = reader.describe(keys[1]),
                  let low = reader.double(keys[2]), let high = reader.double(keys[3])
            else { return nil }
            guard mode.type == "ui8 ", mode.size == 1, target.type == "flt ", target.size == 4,
                  let limits = FanLimits(minimum: low, maximum: high) else { continue }
            fans.append(Fan(index: index, limits: limits, modeKey: modeKey))
        }
        return fans
    }

    /// Every CPU and GPU sensor this machine has, by walking the SMC's own list.
    /// Nil if the SMC did not answer for one of them: a list with holes would be
    /// used until the helper ends.
    private static func chipKeys(_ reader: SMCReader) -> [(key: String, part: ChipTemperature.Part)]? {
        // The count is stored big-endian, unlike the other integers here.
        guard let raw = reader.bytes("#KEY"), raw.count == 4, let port = SMCPort() else { return nil }
        let count = raw.reduce(0) { ($0 << 8) | Int($1) }
        guard count < 20_000 else { return nil }
        var found: [(key: String, part: ChipTemperature.Part)] = []
        for index in 0..<count {
            var message = SMCMessage()
            message.data8 = SMCMessage.keyAtIndex
            message.data32 = UInt32(index)
            var reply = port.exchange(message)
            // A refusal can be a moment's; one that stays is a place without a key.
            for _ in 0..<3 where reply?.result != 0 { reply = port.exchange(message) }
            guard let reply else { return nil }
            guard reply.result == 0, let name = SMCMessage.name(reply.key),
                  let part = ChipTemperature.part(of: name) else { continue }
            found.append((name, part))
        }
        return found
    }
}
