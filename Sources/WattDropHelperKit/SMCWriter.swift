import Foundation
import WattDropKit

/// A fan this Mac has, and what it can do.
public struct Fan: Equatable, Sendable {
    /// The digit in its SMC keys.
    public let index: Int
    public let limits: FanLimits

    public init(index: Int, limits: FanLimits) {
        self.index = index
        self.limits = limits
    }
}

/// The two things that can be done to a fan. True means the SMC accepted the
/// write, not that the fan obeyed: that is read back.
public protocol FanWriting: AnyObject {
    /// False gives the fan back to Apple.
    func setManual(_ manual: Bool, fan: Int) -> Bool
    func setTarget(_ rpm: Double, fan: Int) -> Bool
}

/// The only code in WattDrop that writes to the SMC.
///
/// It can write two keys per fan, `F<n>md` and `F<n>Tg`, for the fans it was
/// made with, and speeds within their limits. The keys are spelled here and
/// nowhere else; nothing outside this file can name one.
public final class SMCWriter: FanWriting {
    private enum Key {
        case mode, target

        func code(fan: Int) -> UInt32 {
            switch self {
            case .mode: return SMCMessage.code("F\(fan)md")
            case .target: return SMCMessage.code("F\(fan)Tg")
            }
        }
    }

    private let port: SMCExchanging
    private let limits: [Int: FanLimits]

    /// Nil if the SMC cannot be opened.
    public convenience init?(fans: [Fan]) {
        guard let port = SMCPort() else { return nil }
        self.init(fans: fans, port: port)
    }

    init(fans: [Fan], port: SMCExchanging) {
        self.port = port
        // Keys have room for one digit.
        limits = Dictionary(fans.filter { (0...9).contains($0.index) }.map { ($0.index, $0.limits) },
                            uniquingKeysWith: { first, _ in first })
    }

    public func setManual(_ manual: Bool, fan: Int) -> Bool {
        write(.mode, fan: fan, bytes: [manual ? 1 : 0])
    }

    /// Refuses a speed outside the fan's limits rather than correcting it: by
    /// this point one can only be a mistake.
    public func setTarget(_ rpm: Double, fan: Int) -> Bool {
        guard rpm.isFinite, let limits = limits[fan], limits.clamp(rpm) == rpm else { return false }
        let bits = Float(rpm).bitPattern
        return write(.target, fan: fan, bytes: [0, 8, 16, 24].map { UInt8((bits >> UInt32($0)) & 0xFF) })
    }

    private func write(_ key: Key, fan: Int, bytes: [UInt8]) -> Bool {
        guard limits[fan] != nil else { return false }
        var message = SMCMessage()
        message.key = key.code(fan: fan)
        message.keyInfo.dataSize = UInt32(bytes.count)
        message.data8 = SMCMessage.writeBytes
        withUnsafeMutableBytes(of: &message.bytes) { $0.copyBytes(from: bytes) }
        // The kernel can carry a write that the SMC then turns down.
        guard let reply = port.exchange(message) else { return false }
        return reply.result == 0
    }
}
