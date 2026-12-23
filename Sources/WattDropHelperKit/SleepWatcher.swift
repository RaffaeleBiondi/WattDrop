import Foundation
import IOKit
import IOKit.pwr_mgt

public enum MacPower {
    /// False during the short wakes that macOS makes for itself, with the display
    /// off, after which it goes straight back to sleep. True when in doubt.
    public static func isFullyAwake() -> Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return true }
        defer { IOObjectRelease(root) }
        let value = IORegistryEntryCreateCFProperty(root, "System Capabilities" as CFString, nil, 0)
        guard let bits = value?.takeRetainedValue() as? Int else { return true }
        return bits & 2 != 0        // kIOPMSystemCapabilityGraphics
    }
}

/// Tells when the Mac is about to sleep and when it is back.
final class SleepWatcher {
    // These are macros in IOMessage.h, which Swift does not import.
    private static let canSleep: UInt32 = 0xE000_0270
    private static let willSleep: UInt32 = 0xE000_0280
    private static let willNotSleep: UInt32 = 0xE000_0290
    private static let hasPoweredOn: UInt32 = 0xE000_0300

    private let onSleep: () -> Void
    private let onWake: () -> Void
    private var root: io_connect_t = 0
    private var port: IONotificationPortRef?
    private var notifier: io_object_t = 0

    /// `onSleep` holds up the whole Mac until it returns, so it has to be quick.
    /// Lives as long as the helper does.
    init?(queue: DispatchQueue, onSleep: @escaping () -> Void, onWake: @escaping () -> Void) {
        self.onSleep = onSleep
        self.onWake = onWake
        root = IORegisterForSystemPower(
            Unmanaged.passUnretained(self).toOpaque(), &port,
            { context, _, message, argument in
                guard let context else { return }
                Unmanaged<SleepWatcher>.fromOpaque(context).takeUnretainedValue()
                    .received(message, Int(bitPattern: argument))
            }, &notifier)
        guard root != 0, let port else { return nil }
        IONotificationPortSetDispatchQueue(port, queue)
    }

    deinit {
        if notifier != 0 { IODeregisterForSystemPower(&notifier) }
        if root != 0 { IOServiceClose(root) }
        if let port { IONotificationPortDestroy(port) }
    }

    private func received(_ message: UInt32, _ argument: Int) {
        switch message {
        case Self.canSleep:
            IOAllowPowerChange(root, argument)
        case Self.willSleep:
            onSleep()
            IOAllowPowerChange(root, argument)
        case Self.willNotSleep, Self.hasPoweredOn:
            onWake()
        default:
            break
        }
    }
}
