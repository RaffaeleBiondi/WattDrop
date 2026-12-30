import Foundation
import IOKit.pwr_mgt

/// What to ask of macOS.
public enum WakeRequest: Equatable, Sendable {
    /// The Mac does not fall asleep by itself. The display may go dark.
    case system
    /// Neither does.
    case systemAndDisplay
}

public protocol WakeHolding: AnyObject {
    /// Replaces the request in force. Nil withdraws it. Returns whether macOS
    /// agreed.
    @discardableResult func hold(_ request: WakeRequest?) -> Bool
}

/// The request `caffeinate` makes too. It needs no rights and is the same on
/// every Mac, and macOS withdraws it by itself if the app is gone.
///
/// It prevents only idle sleep: closing the lid, or choosing Sleep, still works.
public final class SleepAssertion: WakeHolding {
    private var system: IOPMAssertionID?
    private var display: IOPMAssertionID?

    public init() {}

    deinit { hold(nil) }

    @discardableResult public func hold(_ request: WakeRequest?) -> Bool {
        // Both, since the one for the display counts for nothing once the display
        // has been turned off by hand.
        set(&system, request != nil, kIOPMAssertPreventUserIdleSystemSleep)
        set(&display, request == .systemAndDisplay, kIOPMAssertPreventUserIdleDisplaySleep)
        return (system != nil) == (request != nil) && (display != nil) == (request == .systemAndDisplay)
    }

    private func set(_ held: inout IOPMAssertionID?, _ wanted: Bool, _ type: String) {
        if wanted, held == nil {
            var id = IOPMAssertionID(0)
            if IOPMAssertionCreateWithName(
                type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "WattDrop: Stay Awake" as CFString, &id) == kIOReturnSuccess { held = id }
        } else if !wanted, let id = held {
            IOPMAssertionRelease(id)
            held = nil
        }
    }
}
