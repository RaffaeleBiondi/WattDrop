import Foundation
import IOKit

/// The part of the SMC the port reader needs, so it can be tested without one.
public protocol SMCReading: AnyObject {
    /// A key's value, or nil if it is absent, unreadable or of an unknown type.
    func double(_ key: String) -> Double?
    /// A key's payload as it comes, or nil if it is absent or unreadable.
    func bytes(_ key: String) -> [UInt8]?
    /// Whether this machine has the key; nil when the SMC did not answer, which
    /// is not the same as saying no.
    func has(_ key: String) -> Bool?
}

/// What a connection has already said about its keys.
///
/// Every read needs a key's size and type, and asking for them doubles the cost
/// of the read. Neither changes while the connection lasts, and nor does a key
/// being absent. A call that merely failed is not an answer and is not kept.
struct SMCKeyCache<Info> {
    enum Lookup {
        case found(Info), absent, failed
    }

    private var known: [UInt32: Lookup] = [:]

    mutating func lookup(_ key: UInt32, ask: () -> Lookup) -> Lookup {
        if let answer = known[key] { return answer }
        let answer = ask()
        if case .failed = answer { return answer }
        known[key] = answer
        return answer
    }

    mutating func clear() {
        known.removeAll()
    }
}

extension SMCKeyCache.Lookup: Equatable where Info: Equatable {}

/// Read-only access to the System Management Controller's power sensors.
///
/// `AppleSmartBattery` only republishes about once a minute, which is far too
/// slow for a live diagram. The SMC exposes the same three figures as float
/// sensors that update roughly every second:
///
///   * `PDTR` - power delivered in from the adapter
///   * `PPBR` - battery power, positive into the pack
///   * `PSTR` - total system power
///
/// This opens the SMC user client for reading only. It never writes a key.
public final class SMCReader: SMCReading {
    private var connection: io_connect_t = 0
    private var keys = SMCKeyCache<KeyInfo>()

    public init?() {
        guard Self.open(&connection) else { return nil }
    }

    /// Drops the user client and opens a fresh one.
    ///
    /// The connection can go stale across sleep, and every read afterwards
    /// fails silently - which would leave the app quietly falling back to
    /// IORegistry figures that only refresh once a minute, with no sign that
    /// anything was wrong.
    @discardableResult
    public func reconnect() -> Bool {
        if connection != 0 { IOServiceClose(connection) }
        connection = 0
        keys.clear()
        return Self.open(&connection)
    }

    private static func open(_ conn: inout io_connect_t) -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(service) }
        var handle: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &handle) == kIOReturnSuccess else { return false }
        conn = handle
        return true
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    /// Read a four-character key as a Double, or nil if the key is absent or
    /// carries a type this reader does not decode.
    public func double(_ key: String) -> Double? {
        guard let (info, bytes) = payload(key) else { return nil }
        return Self.decode(bytes: bytes, type: Self.typeName(info.dataType))
    }

    /// The raw payload of a key, for the ones that are not numbers.
    public func bytes(_ key: String) -> [UInt8]? {
        payload(key)?.bytes
    }

    /// Whether the machine has a key, or nil if the SMC did not answer.
    public func has(_ key: String) -> Bool? {
        switch keyInfo(key) {
        case .found: return true
        case .absent: return false
        case .failed: return nil
        }
    }

    /// Type code, byte length and raw payload for a key. Used to discover what
    /// a machine actually exposes.
    public func describe(_ key: String) -> (type: String, size: Int, bytes: [UInt8])? {
        guard let (info, bytes) = payload(key) else { return nil }
        return (Self.typeName(info.dataType), Int(info.dataSize), bytes)
    }

    // MARK: - finding out what there is

    /// How many keys the machine has, or nil if the SMC did not say.
    ///
    /// The one count that comes big-endian, unlike every other integer.
    public var keyCount: Int? {
        guard let raw = bytes("#KEY"), raw.count == 4 else { return nil }
        return raw.reduce(0) { $0 << 8 | Int($1) }
    }

    /// The name of the key at a position, from 0 up to `keyCount`. Nil if there
    /// is none, or if its name is not four printable characters.
    public func key(at index: Int) -> String? {
        guard let position = UInt32(exactly: index) else { return nil }
        var input = ParamStruct()
        input.data8 = Self.readKeyAtIndex
        input.data32 = position
        guard let out = call(input), out.result == 0 else { return nil }
        let name = Self.typeName(out.key)
        return name.count == 4 && name.utf8.allSatisfy { (0x20..<0x7F).contains($0) } ? name : nil
    }

    /// A key's type code, without reading its value.
    public func type(of key: String) -> String? {
        guard case .found(let info) = keyInfo(key) else { return nil }
        return Self.typeName(info.dataType)
    }

    // MARK: - plumbing

    private static let readBytes: UInt8 = 5
    private static let readKeyAtIndex: UInt8 = 8
    private static let readKeyInfo: UInt8 = 9

    /// The SMC's own code for "no such key".
    private static let keyNotFound: UInt8 = 0x84

    private func keyInfo(_ key: String) -> SMCKeyCache<KeyInfo>.Lookup {
        let code = Self.code(key)
        return keys.lookup(code) {
            var input = ParamStruct()
            input.key = code
            input.data8 = Self.readKeyInfo
            guard let out = call(input) else { return .failed }
            switch out.result {
            case 0: return .found(out.keyInfo)
            case Self.keyNotFound: return .absent
            default: return .failed
            }
        }
    }

    private func payload(_ key: String) -> (info: KeyInfo, bytes: [UInt8])? {
        guard case .found(let info) = keyInfo(key) else { return nil }
        var input = ParamStruct()
        input.key = Self.code(key)
        input.keyInfo.dataSize = info.dataSize
        input.data8 = Self.readBytes
        // The SMC zeroes the key field in its reply, so there is nothing to
        // echo-check; a non-zero `result` is the only failure signal.
        guard var out = call(input), out.result == 0 else { return nil }
        let bytes: [UInt8] = withUnsafeBytes(of: &out.bytes) { raw in
            Array(raw.prefix(Int(info.dataSize)))
        }
        return (info, bytes)
    }

    /// One exchange with the SMC, or nil if it did not take place. The reply can
    /// still carry a refusal in its `result`.
    private func call(_ input: ParamStruct) -> ParamStruct? {
        var input = input
        // A fresh, zeroed output every time: reusing a buffer here is how a
        // failed read silently returns the previous key's payload.
        var output = ParamStruct()
        var outSize = MemoryLayout<ParamStruct>.stride
        let result = IOConnectCallStructMethod(
            connection, 2, &input, MemoryLayout<ParamStruct>.stride, &output, &outSize
        )
        guard result == kIOReturnSuccess,
              outSize == MemoryLayout<ParamStruct>.stride
        else { return nil }
        return output
    }

    /// Four-character codes are packed big-endian into a UInt32.
    private static func code(_ key: String) -> UInt32 {
        var v: UInt32 = 0
        for ch in key.utf8.prefix(4) { v = (v << 8) | UInt32(ch) }
        return v
    }

    private static func typeName(_ type: UInt32) -> String {
        String(bytes: [
            UInt8((type >> 24) & 0xFF), UInt8((type >> 16) & 0xFF),
            UInt8((type >> 8) & 0xFF), UInt8(type & 0xFF),
        ], encoding: .ascii) ?? ""
    }

    /// Decodes one SMC payload.
    ///
    /// Split out as a pure function partly so it can be tested, and partly
    /// because the chained shift-and-or expressions it replaces took the
    /// type checker past its limit on some toolchains. Each step is now
    /// explicitly typed.
    ///
    /// Integer types are **little-endian** on Apple silicon, established by
    /// cross-checking two keys against IORegistry: `B0AV` reads 13227 mV that
    /// way against a pack voltage of 13228, and `B0CT` reads 23 against a cycle
    /// count of 23. Big-endian gives nonsense for both.
    static func decode(bytes b: [UInt8], type: String) -> Double? {
        switch type {
        case "flt ":
            guard b.count >= 4 else { return nil }
            var bits = UInt32(b[3])
            bits = (bits << 8) | UInt32(b[2])
            bits = (bits << 8) | UInt32(b[1])
            bits = (bits << 8) | UInt32(b[0])
            return Double(Float(bitPattern: bits))

        case "ui8 ":
            guard let first = b.first else { return nil }
            return Double(first)

        case "ui16":
            guard b.count >= 2 else { return nil }
            let low = UInt16(b[0])
            let high = UInt16(b[1]) << 8
            return Double(low | high)

        case "si16":
            guard b.count >= 2 else { return nil }
            let low = UInt16(b[0])
            let high = UInt16(b[1]) << 8
            return Double(Int16(bitPattern: low | high))

        case "ui32":
            guard b.count >= 4 else { return nil }
            var value = UInt32(b[3])
            value = (value << 8) | UInt32(b[2])
            value = (value << 8) | UInt32(b[1])
            value = (value << 8) | UInt32(b[0])
            return Double(value)

        case "sp78":
            // Signed fixed point, big-endian: 7 integer bits and 8 fractional.
            guard b.count >= 2 else { return nil }
            let high = UInt16(b[0]) << 8
            let raw = Int16(bitPattern: high | UInt16(b[1]))
            return Double(raw) / 256

        default:
            return nil
        }
    }

    // MARK: - the AppleSMC user-client structures

    private struct Version {
        var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0
        var release: UInt16 = 0
    }

    private struct PLimitData {
        var version: UInt16 = 0, length: UInt16 = 0
        var cpuPLimit: UInt32 = 0, gpuPLimit: UInt32 = 0, memPLimit: UInt32 = 0
    }

    private struct KeyInfo {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
    }

    private struct ParamStruct {
        var key: UInt32 = 0
        var vers = Version()
        var pLimitData = PLimitData()
        var keyInfo = KeyInfo()
        var padding: UInt16 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
             0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }
}
