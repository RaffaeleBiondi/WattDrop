import Foundation
import PowerUIShim
import WattDropKit

/// What can go wrong with a charge request, in words for the page.
public enum ChargeError: LocalizedError, Equatable {
    case unavailable, noAnswer, silent, busy, notRoot, notSaved, noBattery, noCable, noRecord

    public var errorDescription: String? {
        switch self {
        case .unavailable: return "A charge limit is not available on this macOS."
        case .noAnswer, .silent: return "macOS does not report its charge limit."
        case .busy: return "macOS has not answered about its charge limit yet."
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
    /// `ChargeError.noAnswer` means that it may still go through; after any other
    /// error it will not.
    func write(_ percent: Int) throws
}

/// The real one. Another process answers these calls, so none is waited for
/// longer than `patience`: the caller also looks after a fan.
public final class SystemChargeLimit: ChargeLimitSetting, @unchecked Sendable {
    private static let patience: DispatchTimeInterval = .seconds(3)
    private let queue = DispatchQueue(label: "WattDrop.charge-limit", qos: .utility)
    private let lock = NSLock()
    /// Since when a call has not come back. Nothing more is queued behind it.
    private var busySince: TimeInterval?

    public init() {}

    /// A call that has not come back for minutes never will, and only a new
    /// process can ask again.
    public var isStuck: Bool {
        lock.withLock { busySince.map { ProcessInfo.processInfo.systemUptime - $0 > 300 } ?? false }
    }

    public func read() throws -> Int { try check(ask { wd_charge_limit_read() }) }

    public func write(_ percent: Int) throws {
        guard ChargeSettings.limits.contains(percent) else { throw ChargeError.notSaved }
        let code = try ask { wd_charge_limit_write(Int32(percent)) }
        if code == Int32(WD_LIMIT_NOT_ASKED) { throw ChargeError.silent }
        _ = try check(code)
    }

    private final class Answer: @unchecked Sendable { var code: Int32 = 0 }

    private func ask(_ question: @escaping @Sendable () -> Int32) throws -> Int32 {
        let isFree = lock.withLock {
            guard busySince == nil else { return false }
            busySince = ProcessInfo.processInfo.systemUptime
            return true
        }
        guard isFree else { throw ChargeError.busy }
        let answer = Answer()
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in
            answer.code = question()
            lock.withLock { busySince = nil }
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
