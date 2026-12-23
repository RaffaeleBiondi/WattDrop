import Foundation
import IOKit

/// The structure `AppleSMC`'s user client takes and gives back, 80 bytes long.
///
/// `SMCReader` keeps its own copy private on purpose: the code that can only
/// read must not be able to borrow anything from the code that can write.
struct SMCMessage {
    struct Version {
        var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0
        var release: UInt16 = 0
    }

    struct PowerLimits {
        var version: UInt16 = 0, length: UInt16 = 0
        var cpu: UInt32 = 0, gpu: UInt32 = 0, memory: UInt32 = 0
    }

    struct KeyInfo {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
    }

    var key: UInt32 = 0
    var version = Version()
    var powerLimits = PowerLimits()
    var keyInfo = KeyInfo()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    /// The start of the payload, which is all this helper ever writes.
    var bytes: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0)
    var rest: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0, 0, 0)

    static let writeBytes: UInt8 = 6
    static let keyAtIndex: UInt8 = 8

    /// Four-character codes are packed big-endian into a UInt32.
    static func code(_ key: String) -> UInt32 {
        key.utf8.prefix(4).reduce(0) { ($0 << 8) | UInt32($1) }
    }

    static func name(_ code: UInt32) -> String? {
        String(bytes: [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xFF) }, encoding: .ascii)
    }
}

/// One exchange with the SMC. Nil if the kernel refused it; a reply can still
/// carry the SMC's own refusal in `result`.
protocol SMCExchanging: AnyObject {
    func exchange(_ message: SMCMessage) -> SMCMessage?
}

final class SMCPort: SMCExchanging {
    private var connection: io_connect_t = 0

    init?() {
        guard open() else { return nil }
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    func exchange(_ message: SMCMessage) -> SMCMessage? {
        if let reply = call(message) { return reply }
        // A connection can go stale across sleep. One fresh start, no more.
        guard open() else { return nil }
        return call(message)
    }

    private func call(_ message: SMCMessage) -> SMCMessage? {
        var input = message
        var output = SMCMessage()
        var size = MemoryLayout<SMCMessage>.stride
        let result = IOConnectCallStructMethod(
            connection, 2, &input, MemoryLayout<SMCMessage>.stride, &output, &size)
        guard result == kIOReturnSuccess, size == MemoryLayout<SMCMessage>.stride else { return nil }
        return output
    }

    private func open() -> Bool {
        if connection != 0 { IOServiceClose(connection) }
        connection = 0
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(service) }
        var handle: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &handle) == kIOReturnSuccess else { return false }
        connection = handle
        return true
    }
}
