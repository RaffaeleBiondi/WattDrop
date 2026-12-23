import Foundation

/// The SMC key that says who controls a fan. Its spelling depends on the Mac:
/// `F0md` on an M5, `F0Md` on an M1 Pro. No Mac is known to have both.
public enum FanModeKey: String, CaseIterable, Sendable {
    case lowercase = "md", capitalized = "Md"

    public func name(fan: Int) -> String { "F\(fan)" + rawValue }
}

/// What that key can say.
public enum FanMode {
    public static let automatic = 0
    public static let manual = 1
    /// Apple's control too, as an M1 Pro reports it, there with the fans at rest.
    public static let system = 3

    /// False for a mode that nobody has explained, and for one that could not be
    /// read: the fan is not known to be Apple's then.
    public static func isApples(_ mode: Int?) -> Bool {
        mode == automatic || mode == system
    }
}
