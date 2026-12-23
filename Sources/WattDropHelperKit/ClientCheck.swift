import Foundation
import SystemConfiguration
import WattDropKit

/// Who may give the helper orders: the person at the screen, if they are an
/// administrator.
///
/// What this cannot do: tell WattDrop from any other program that person runs.
/// The usual way is to demand a certain code signature of the caller, but
/// WattDrop is signed ad hoc, without a developer certificate, and an ad-hoc
/// signature proves nothing about who made it. So anything running as that user
/// can ask for whatever `WattDropHelperXPC` offers. That is why the interface
/// has nothing in it that names a key, a file or a command, why every value is
/// checked again on this side, and why the fan never goes below `FanSafety`,
/// whoever asks.
public enum ClientCheck {
    public static func admits(_ user: uid_t) -> Bool {
        admits(user, console: consoleUser(), isAdmin: AdminGroup.contains)
    }

    static func admits(_ user: uid_t, console: uid_t?, isAdmin: (uid_t) -> Bool) -> Bool {
        guard let console, console == user else { return false }
        return isAdmin(user)
    }

    /// Nil at the login window.
    static func consoleUser() -> uid_t? {
        var user: uid_t = 0
        guard let name = SCDynamicStoreCopyConsoleUser(nil, &user, nil) as String?,
              !name.isEmpty, name != "loginwindow"
        else { return nil }
        return user
    }
}
