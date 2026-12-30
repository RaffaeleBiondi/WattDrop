import Foundation

/// The text of what gets run as root to put the helper in place and to take it
/// away. Pure, so that it can be read and tested without a password.
public struct HelperInstallation {
    /// Where Apple's own tools for this put them too.
    public static let system = HelperInstallation(
        tools: "/Library/PrivilegedHelperTools", daemons: "/Library/LaunchDaemons",
        support: "/Library/Application Support/WattDrop",
        launchctl: "/bin/launchctl", owner: "root:wheel")

    /// For the app's Login Items entry, so that it goes by the app's name.
    static let appIdentifier = "io.github.raffaelebiondi.wattdrop"

    private let tools: String
    private let daemons: String
    /// Where the helper keeps what it has to remember.
    public let support: String
    private let launchctl: String
    private let owner: String

    /// Anything but `system` is for tests.
    init(tools: String, daemons: String, support: String, launchctl: String, owner: String) {
        self.tools = tools
        self.daemons = daemons
        self.support = support
        self.launchctl = launchctl
        self.owner = owner
    }

    public var tool: String { tools + "/" + HelperContract.label }
    public var plistPath: String { daemons + "/" + HelperContract.label + ".plist" }

    /// What launchd is told. It starts the helper at boot and again whenever it
    /// ends in any way but on purpose, because a new helper gives the fan back.
    public func plist() throws -> String {
        let contents: [String: Any] = [
            "Label": HelperContract.label,
            "ProgramArguments": [tool],
            "MachServices": [HelperContract.label: true],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "AssociatedBundleIdentifiers": [Self.appIdentifier],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: contents, format: .xml, options: 0)
        return String(decoding: data, as: UTF8.self)
    }

    /// Copies next to the destination and renames, so that a half-written file
    /// is never run and nobody but root can touch it on the way. Whatever fails
    /// before the old helper is stopped leaves the old one running.
    ///
    /// The app belongs to the user, so any program of theirs could swap the file
    /// inside it while the password window is open. What is compared with
    /// `sha256` is therefore root's own copy, which nobody can touch any more.
    ///
    /// A helper that launchd does not start is taken away again: the app would
    /// not know of it, and it could start with the Mac some other day.
    public func installScript(from source: String, sha256: String) throws -> String {
        """
        set -eu
        umask 022
        source=\(Self.quoted(source))
        tool=\(Self.quoted(tool))
        plist=\(Self.quoted(plistPath))
        new_tool=
        new_plist=
        trap 'rm -f -- "$new_tool" "$new_plist"' EXIT
        PATH=/usr/bin:/bin:/usr/sbin:/sbin
        export PATH

        [ -d \(Self.quoted(tools)) ] || mkdir -m 1755 \(Self.quoted(tools))
        chown \(owner) \(Self.quoted(tools))
        chmod go-w \(Self.quoted(tools))

        new_tool=$(mktemp "$tool.XXXXXX")
        cp -X -- "$source" "$new_tool"
        found=$(shasum -a 256 < "$new_tool")
        [ "${found%% *}" = \(Self.quoted(sha256)) ] || { echo \(Self.quoted(Self.wrongHelper)) >&2; exit 1; }
        chown \(owner) "$new_tool"
        chmod 0755 "$new_tool"

        new_plist=$(mktemp "$plist.XXXXXX")
        printf '%s' \(Self.quoted(try plist())) > "$new_plist"
        chown \(owner) "$new_plist"
        chmod 0644 "$new_plist"

        \(stop)
        mv -f -- "$new_tool" "$tool"
        mv -f -- "$new_plist" "$plist"
        \(launch) enable \(service)
        \(launch) bootstrap system "$plist" || {
            sleep 1
            \(launch) bootstrap system "$plist" || { rm -f -- "$tool" "$plist"; exit 1; }
        }

        """
    }

    /// There while the helper keeps the Mac from sleeping at all.
    public static let lidMark = "lid"

    static let wrongHelper = "The helper inside the app is not the one it was built with."

    /// Removes the two files that were installed, by name, and what the helper
    /// remembered: a later one must not carry on with an old limit. If it did not
    /// get to turn sleep on again, that is made up for here, as nobody else would.
    public func uninstallScript() -> String {
        """
        set -eu
        PATH=/usr/bin:/bin:/usr/sbin:/sbin
        export PATH

        \(stop)
        if [ -e \(Self.quoted(support + "/" + Self.lidMark)) ]; then pmset -a disablesleep 0 || true; fi
        rm -f -- \(Self.quoted(tool)) \(Self.quoted(plistPath)) \(Self.quoted(support + "/charge.json")) \(Self.quoted(support + "/" + Self.lidMark))
        rmdir -- \(Self.quoted(support)) 2>/dev/null || true

        """
    }

    private var service: String { "system/" + HelperContract.label }
    private var launch: String { Self.quoted(launchctl) }

    /// Asks the helper to end, which makes it give the fan back, and waits until
    /// it has: launchd can return before that.
    private var stop: String {
        """
        \(launch) bootout \(service) 2>/dev/null || true
        for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
            \(launch) print \(service) >/dev/null 2>&1 || break
            sleep 0.5
        done
        """
    }

    /// One word for the shell, whatever is in it. Between single quotes nothing
    /// is special but the single quote itself.
    static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    // MARK: - asking for the password

    /// Arguments for `osascript`. The script and the prompt travel as arguments
    /// and never become part of the AppleScript, so they need no quoting there.
    public static func arguments(script: String, prompt: String) -> [String] {
        ["-e", "on run argv",
         "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
         "-e", "end run",
         script, prompt]
    }

    public static let installPrompt = """
        WattDrop wants to install its helper, a small program that runs as administrator in the background. \
        It controls the fan and the charge limit, can keep the Mac awake with the lid closed, and measures \
        power that only administrators can see. \
        You can remove it from WattDrop at any time.
        """
    public static let updatePrompt = """
        WattDrop wants to replace its helper with the one that belongs to this version. The helper is the small \
        program that controls the fan, the charge limit and sleep with the lid closed. Your settings stay as they are.
        """
    public static let uninstallPrompt = "WattDrop wants to remove its helper, the program it installed to control the fan and the charge limit."

    /// What went wrong, from what `osascript` printed. Nil if the person simply
    /// closed the password window. The words depend on the language of the Mac,
    /// the numbers do not.
    public static func failure(from output: String) -> String? {
        if output.contains("(-128)") { return nil }
        if output.contains("(-60007)") || output.contains("(-60005)") {
            return "The administrator's name or password was not accepted."
        }
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "macOS did not say why." : text
    }
}
