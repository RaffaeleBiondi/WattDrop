import Foundation
import IOKit
import WattDropKit

public protocol SleepSwitching: AnyObject {
    /// False on a macOS without the switch.
    var isThere: Bool { get }
    /// Nil when macOS does not say.
    var isDisabled: Bool? { get }
    /// True once macOS has confirmed it.
    func disable(_ on: Bool) -> Bool
}

/// Remembers, beyond the end of the helper, that it was the one who turned sleep off.
public protocol LidMarking: AnyObject {
    var isSet: Bool { get }
    func set() throws
    /// True when there is no mark left.
    func remove() -> Bool
}

enum LidError: LocalizedError {
    case refused, noMark, ending

    var errorDescription: String? {
        switch self {
        case .refused: return "macOS did not let the Mac stay awake with the lid closed."
        case .noMark: return "The helper could not write down what to undo, so it left the lid alone."
        case .ending: return "The helper is about to end."
        }
    }
}

/// Keeps the Mac awake with the lid closed.
///
/// No app can ask for that, and the only switch there is turns off all sleep, for
/// everyone, and stays so through a restart. So the helper writes down that it
/// was the one to turn it, before it does, and turns it back when it is asked to,
/// when nobody renews the request, when it ends, and when it starts and finds the
/// mark of a helper that did not get to it.
///
/// Sleep that someone else has turned off is left as it is.
public final class LidController {
    private let sleep: SleepSwitching
    private let mark: LidMarking

    public init(sleep: SleepSwitching = SystemSleepSwitch(), mark: LidMarking = LidMark()) {
        self.sleep = sleep
        self.mark = mark
    }

    func hold() throws -> LidStatus {
        if sleep.isDisabled == true { return LidStatus(isHeld: true) }
        // Before the mark, which could never be taken away again.
        guard sleep.isThere else { throw LidError.refused }
        do { try mark.set() } catch { throw LidError.noMark }
        guard sleep.disable(true) else {
            _ = release()
            throw LidError.refused
        }
        return LidStatus(isHeld: true)
    }

    /// False if macOS did not confirm it. The mark stays then, for the next try.
    func release() -> Bool {
        guard mark.isSet else { return true }
        guard sleep.disable(false) else { return false }
        return mark.remove()
    }
}

/// The setting behind `pmset disablesleep`.
public final class SystemSleepSwitch: SleepSwitching {
    private typealias Set = @convention(c) (CFString, CFTypeRef) -> IOReturn
    /// How long macOS may take to act on it.
    private static let patience: TimeInterval = 2

    /// Looked up by name: linked, a macOS without it would not start the helper
    /// at all, and the fan needs it.
    private let change: Set? = {
        let library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
        return dlsym(library, "IOPMSetSystemPowerSetting").map { unsafeBitCast($0, to: Set.self) }
    }()

    public init() {}

    public var isThere: Bool { change != nil }
    public var isDisabled: Bool? { MacLid.isSleepDisabled() }

    public func disable(_ on: Bool) -> Bool {
        guard let change, change("SleepDisabled" as CFString, on ? kCFBooleanTrue : kCFBooleanFalse) == kIOReturnSuccess
        else { return false }
        let deadline = Date().addingTimeInterval(Self.patience)
        while isDisabled != on {
            guard Date() < deadline else { return false }
            usleep(50_000)
        }
        return true
    }
}

/// An empty file in the helper's folder.
public final class LidMark: LidMarking {
    static let name = HelperInstallation.lidMark
    private let folder: String

    public init(folder: String = ChargeStore.folder) { self.folder = folder }

    /// Also true when it cannot be told: sleep turned back on once too often does
    /// less harm than sleep left off.
    public var isSet: Bool {
        guard let directory = ChargeStore.openFolder(folder, creating: false) else {
            return access(folder, F_OK) == 0 || errno != ENOENT
        }
        defer { close(directory) }
        return faccessat(directory, Self.name, F_OK, AT_SYMLINK_NOFOLLOW) == 0 || errno != ENOENT
    }

    public func set() throws {
        guard let directory = ChargeStore.openFolder(folder, creating: true) else { throw LidError.noMark }
        defer { close(directory) }
        let file = openat(directory, Self.name, O_WRONLY | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw LidError.noMark }
        defer { close(file) }
        // It has to be there after a power cut, too.
        guard fsync(file) == 0, fsync(directory) == 0 else { throw LidError.noMark }
    }

    public func remove() -> Bool {
        guard let directory = ChargeStore.openFolder(folder, creating: false) else { return !isSet }
        defer { close(directory) }
        return unlinkat(directory, Self.name, 0) == 0 || errno == ENOENT
    }
}
