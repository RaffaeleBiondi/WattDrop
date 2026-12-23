import Foundation
import WattDropKit

/// A fan this Mac has, and what it can do.
public struct Fan: Equatable, Sendable {
    /// The digit in its SMC keys.
    public let index: Int
    public let limits: FanLimits
    /// How this Mac spells the key for the mode.
    public let modeKey: FanModeKey

    public init(index: Int, limits: FanLimits, modeKey: FanModeKey = .lowercase) {
        self.index = index
        self.limits = limits
        self.modeKey = modeKey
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
/// It can write two keys per fan, the mode (`F<n>md` or `F<n>Md`, whichever the
/// fan has) and `F<n>Tg`, for the fans it was made with, and speeds within their
/// limits. Nothing outside this file can name another.
public final class SMCWriter: FanWriting {
    private enum Key {
        case mode, target

        func code(_ fan: Fan) -> UInt32 {
            switch self {
            case .mode: return SMCMessage.code(fan.modeKey.name(fan: fan.index))
            case .target: return SMCMessage.code("F\(fan.index)Tg")
            }
        }
    }

    private let port: SMCExchanging
    private let fans: [Int: Fan]

    /// Nil if the SMC cannot be opened.
    public convenience init?(fans: [Fan]) {
        guard let port = SMCPort() else { return nil }
        self.init(fans: fans, port: port)
    }

    init(fans: [Fan], port: SMCExchanging) {
        self.port = port
        // Keys have room for one digit.
        self.fans = Dictionary(fans.filter { (0...9).contains($0.index) }.map { ($0.index, $0) },
                               uniquingKeysWith: { first, _ in first })
    }

    public func setManual(_ manual: Bool, fan: Int) -> Bool {
        write(.mode, fan: fan, bytes: [UInt8(manual ? FanMode.manual : FanMode.automatic)])
    }

    /// Refuses a speed outside the fan's limits rather than correcting it: by
    /// this point one can only be a mistake.
    public func setTarget(_ rpm: Double, fan: Int) -> Bool {
        guard rpm.isFinite, let limits = fans[fan]?.limits, limits.clamp(rpm) == rpm else { return false }
        let bits = Float(rpm).bitPattern
        return write(.target, fan: fan, bytes: [0, 8, 16, 24].map { UInt8((bits >> UInt32($0)) & 0xFF) })
    }

    private func write(_ key: Key, fan: Int, bytes: [UInt8]) -> Bool {
        guard let fan = fans[fan] else { return false }
        var message = SMCMessage()
        message.key = key.code(fan)
        message.keyInfo.dataSize = UInt32(bytes.count)
        message.data8 = SMCMessage.writeBytes
        withUnsafeMutableBytes(of: &message.bytes) { $0.copyBytes(from: bytes) }
        // The kernel can carry a write that the SMC then turns down.
        guard let reply = port.exchange(message) else { return false }
        return reply.result == 0
    }
}
