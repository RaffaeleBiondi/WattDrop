import Foundation
import WattDropKit

/// What the fan controller needs to see. Nil always means it could not be read.
public protocol FanSensing: AnyObject {
    /// The hottest CPU or GPU sensor, in Celsius.
    func hottest() -> Double?
    func rpm(fan: Int) -> Double?
    func target(fan: Int) -> Double?
    /// 0 is Apple's control, 1 is manual.
    func mode(fan: Int) -> Int?
}

public enum ChipTemperature {
    /// Outside this a sensor is asleep or broken.
    public static let plausible: ClosedRange<Double> = 10...130
    /// `Tp` and `Te` are the CPU's cores, `Tg` the GPU's.
    static let prefixes = ["Tp", "Te", "Tg"]

    /// Nil unless at least two sensors make sense: a fan must not follow a
    /// single one, which could be stuck.
    public static func hottest(of readings: [Double]) -> Double? {
        let sound = readings.filter(plausible.contains)
        return sound.count >= 2 ? sound.max() : nil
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
    private var chipKeys: [String] = []

    public init(reader: SMCReader) {
        self.reader = reader
    }

    public func hottest() -> Double? {
        // Looked for once, the first time it matters: it takes a few thousand
        // calls. The keys do not change while the machine is on.
        if chipKeys.isEmpty { chipKeys = Self.chipKeys(reader) }
        if let value = read() { return value }
        // The connection can go stale across sleep.
        reader.reconnect()
        return read()
    }

    private func read() -> Double? {
        ChipTemperature.hottest(of: chipKeys.compactMap(reader.double))
    }

    public func rpm(fan: Int) -> Double? { value("F\(fan)Ac") }
    public func target(fan: Int) -> Double? { value("F\(fan)Tg") }
    public func mode(fan: Int) -> Int? { value("F\(fan)md").map { Int($0) } }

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
        guard let count = reader.double("FNum"), count.isFinite, count >= 0 else { return nil }
        var fans: [Fan] = []
        for index in 0..<min(10, Int(count)) {
            let keys = ["md", "Tg", "Mn", "Mx"].map { "F\(index)" + $0 }
            let present = keys.map(reader.has)
            if present.contains(false) { continue }
            guard !present.contains(nil),
                  let mode = reader.describe(keys[0]), let target = reader.describe(keys[1]),
                  let low = reader.double(keys[2]), let high = reader.double(keys[3])
            else { return nil }
            guard mode.type == "ui8 ", mode.size == 1, target.type == "flt ", target.size == 4,
                  let limits = FanLimits(minimum: low, maximum: high) else { continue }
            fans.append(Fan(index: index, limits: limits))
        }
        return fans
    }

    /// Every CPU and GPU sensor this machine has, by walking the SMC's own list.
    private static func chipKeys(_ reader: SMCReader) -> [String] {
        // The count is stored big-endian, unlike the other integers here.
        guard let raw = reader.bytes("#KEY"), raw.count == 4, let port = SMCPort() else { return [] }
        let count = raw.reduce(0) { ($0 << 8) | Int($1) }
        guard count < 20_000 else { return [] }
        return (0..<count).compactMap { index in
            var message = SMCMessage()
            message.data8 = SMCMessage.keyAtIndex
            message.data32 = UInt32(index)
            guard let reply = port.exchange(message), reply.result == 0,
                  let name = SMCMessage.name(reply.key),
                  ChipTemperature.prefixes.contains(where: name.hasPrefix)
            else { return nil }
            return name
        }
    }
}
