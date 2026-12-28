import Foundation
import IOKit

/// What macOS says about the lid and about sleep as a whole. Anyone may read it.
public enum MacLid {
    /// Nil on a Mac without a lid.
    public static func isClosed() -> Bool? { flag("AppleClamshellState") }

    /// Whether all sleep is turned off, which `pmset disablesleep` does too.
    /// Nil when macOS does not say.
    public static func isSleepDisabled() -> Bool? { flag("SleepDisabled") }

    private static func flag(_ name: String) -> Bool? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, name as CFString, nil, 0)?.takeRetainedValue() as? Bool
    }
}
