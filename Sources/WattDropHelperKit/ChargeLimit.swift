import Foundation
import PowerUIShim
import WattDropKit

/// What can go wrong with a charge request, in words for the page.
public enum ChargeError: LocalizedError, Equatable {
    case unavailable, noAnswer, notRoot, notSaved, noBattery, noCable, noRecord

    public var errorDescription: String? {
        switch self {
        case .unavailable: return "A charge limit is not available on this macOS."
        case .noAnswer: return "macOS does not report its charge limit."
        case .notRoot: return "Only the helper can change the charge limit."
        case .notSaved: return "macOS did not store the charge limit."
        case .noBattery: return "The battery cannot be read."
        case .noCable: return "Plug in the cable first."
        case .noRecord: return "The present limit could not be saved, so it was left alone."
        }
    }
}

/// The limit macOS itself enforces, asleep or awake.
public protocol ChargeLimitSetting: AnyObject {
    func read() throws -> Int
    /// Returns once the request is handed over, before macOS has acted on it.
    func write(_ percent: Int) throws
}

/// The real one. Another process answers these calls, so none is waited for
/// longer than `patience`: the caller also looks after a fan.
public final class SystemChargeLimit: ChargeLimitSetting, @unchecked Sendable {
    private static let patience: DispatchTimeInterval = .seconds(3)
    private let queue = DispatchQueue(label: "WattDrop.charge-limit", qos: .utility)
    private let lock = NSLock()
    /// A call has not come back yet. Nothing more is queued behind it.
    private var isBusy = false

    public init() {}

    public func read() throws -> Int { try check(ask { wd_charge_limit_read() }) }

    public func write(_ percent: Int) throws {
        guard ChargeSettings.limits.contains(percent) else { throw ChargeError.notSaved }
        _ = try check(ask { wd_charge_limit_write(Int32(percent)) })
    }

    private final class Answer: @unchecked Sendable { var code: Int32 = 0 }

    private func ask(_ question: @escaping @Sendable () -> Int32) throws -> Int32 {
        let isFree = lock.withLock {
            defer { isBusy = true }
            return !isBusy
        }
        guard isFree else { throw ChargeError.noAnswer }
        let answer = Answer()
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in
            answer.code = question()
            lock.withLock { isBusy = false }
            done.signal()
        }
        guard done.wait(timeout: .now() + Self.patience) == .success else { throw ChargeError.noAnswer }
        return answer.code
    }

    private func check(_ code: Int32) throws -> Int {
        switch Int(code) {
        case 0...: return Int(code)
        case Int(WD_LIMIT_UNAVAILABLE): throw ChargeError.unavailable
        case Int(WD_LIMIT_NOT_ROOT): throw ChargeError.notRoot
        case Int(WD_LIMIT_NOT_SAVED), Int(WD_LIMIT_OUT_OF_RANGE): throw ChargeError.notSaved
        default: throw ChargeError.noAnswer
        }
    }
}
