import Foundation
import IOKit
import IOKit.pwr_mgt

/// Calls when the lid opens or closes. macOS announces it, so nothing is polled.
final class LidWatcher {
    // A macro in IOPM.h, which Swift does not import.
    private static let lidChanged: UInt32 = 0xE003_4100

    private let onChange: () -> Void
    private var port: IONotificationPortRef?
    private var notifier: io_object_t = 0

    /// `onChange` runs on the main queue.
    init?(onChange: @escaping () -> Void) {
        self.onChange = onChange
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        let result = IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { context, _, message, _ in
            guard message == LidWatcher.lidChanged, let context else { return }
            Unmanaged<LidWatcher>.fromOpaque(context).takeUnretainedValue().onChange()
        }, Unmanaged.passUnretained(self).toOpaque(), &notifier)
        guard result == KERN_SUCCESS else { return nil }
    }

    deinit {
        if notifier != 0 { IOObjectRelease(notifier) }
        if let port { IONotificationPortDestroy(port) }
    }
}

/// What the menu and closing the lid do, asked for by the app. Needs no rights.
enum PowerCommand: String {
    case displayOff = "displaysleepnow"
    case sleep = "sleepnow"

    func run() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = [rawValue]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}
