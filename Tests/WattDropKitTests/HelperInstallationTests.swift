import CryptoKit
import XCTest
@testable import WattDropKit

/// The scripts are run for real here, but in a temporary folder, as this user,
/// and with a stand-in for launchctl. Nothing outside that folder is touched.
final class HelperInstallationTests: XCTestCase {
    private var folder: URL!
    private var installation: HelperInstallation!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("wattdrop-\(UUID().uuidString)")
        for name in ["tools", "daemons"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        // Writes down what it is asked, and knows of no running service.
        let launchctl = folder.appendingPathComponent("launchctl")
        try """
        #!/bin/sh
        echo "$@" >> '\(folder.path)/log'
        [ "$1" != print ] && [ "$1" != bootout ]
        """.write(to: launchctl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launchctl.path)
        installation = HelperInstallation(
            tools: folder.path + "/tools", daemons: folder.path + "/daemons", support: folder.path + "/support",
            launchctl: launchctl.path, owner: "\(getuid()):\(getgid())")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func sh(_ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func contents(_ name: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent(name).path).sorted()
    }

    private func mode(_ path: String) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
    }

    /// An app can be in a folder with any name at all.
    private let awkward = [
        "Plain.app", "With space.app", "It's.app", #"Say "hi".app"#, "$(touch pwned).app", "`touch pwned`.app",
        "; touch pwned;.app", "$HOME.app", #"back\slash.app"#, "new\nline.app", "-rf.app", "*.app", "è 🔋.app",
        "'; touch pwned; '.app",
    ]

    func testInstallsFromAnyPath() throws {
        for name in awkward {
            let bundle = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            let source = bundle.appendingPathComponent("WattDropHelper")
            try name.write(to: source, atomically: true, encoding: .utf8)

            XCTAssertEqual(try sh(["-c", installation.installScript(from: source.path, sha256: sha256(name))]), 0, name)
            XCTAssertEqual(try String(contentsOfFile: installation.tool, encoding: .utf8), name)
            XCTAssertEqual(try mode(installation.tool), 0o755)
            XCTAssertEqual(try String(contentsOfFile: installation.plistPath, encoding: .utf8), try installation.plist())
            XCTAssertEqual(try mode(installation.plistPath), 0o644)
            XCTAssertEqual(try contents("tools"), [HelperContract.label], "no temporary file is left")
            XCTAssertEqual(try contents("daemons"), [HelperContract.label + ".plist"])
        }
        XCTAssertFalse(try contents("").contains("pwned"))
    }

    func testTheOldHelperIsStoppedBeforeTheNewOneStarts() throws {
        let source = folder.appendingPathComponent("WattDropHelper")
        try "x".write(to: source, atomically: true, encoding: .utf8)
        XCTAssertEqual(try sh(["-c", installation.installScript(from: source.path, sha256: sha256("x"))]), 0)
        let log = try String(contentsOf: folder.appendingPathComponent("log"), encoding: .utf8)
        let service = "system/" + HelperContract.label
        XCTAssertEqual(log.split(separator: "\n").map(String.init), [
            "bootout \(service)", "print \(service)", "enable \(service)", "bootstrap system \(installation.plistPath)",
        ])
    }

    /// What is there keeps working if what should replace it cannot be copied.
    func testAFailedCopyLeavesTheOldHelperAlone() throws {
        try "old".write(toFile: installation.tool, atomically: true, encoding: .utf8)
        XCTAssertNotEqual(try sh(["-c", installation.installScript(from: folder.path + "/absent", sha256: sha256(""))]), 0)
        XCTAssertEqual(try String(contentsOfFile: installation.tool, encoding: .utf8), "old")
        XCTAssertEqual(try contents("tools"), [HelperContract.label])
        XCTAssertFalse(try contents("").contains("log"), "launchctl was never called")
    }

    /// Swapped while the password window was open, or for a link to a file that
    /// only root can read.
    func testAnotherHelperIsNotInstalled() throws {
        try "old".write(toFile: installation.tool, atomically: true, encoding: .utf8)
        let source = folder.appendingPathComponent("WattDropHelper")
        try "swapped".write(to: source, atomically: true, encoding: .utf8)
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        for path in [source.path, link.path] {
            XCTAssertNotEqual(try sh(["-c", installation.installScript(from: path, sha256: sha256("built"))]), 0)
            XCTAssertEqual(try String(contentsOfFile: installation.tool, encoding: .utf8), "old")
            XCTAssertEqual(try contents("tools"), [HelperContract.label], "no copy is left behind")
        }
        XCTAssertFalse(try contents("").contains("log"), "launchctl was never called")
    }

    func testRemovalForgetsTheChargeLimit() throws {
        let support = folder.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try "{}".write(to: support.appendingPathComponent("charge.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(try sh(["-c", installation.uninstallScript()]), 0)
        XCTAssertFalse(try contents("").contains("support"))

        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try "x".write(to: support.appendingPathComponent("other"), atomically: true, encoding: .utf8)
        XCTAssertEqual(try sh(["-c", installation.uninstallScript()]), 0)
        XCTAssertEqual(try contents("support"), ["other"], "nothing that is not ours")
    }

    func testRemovesItsTwoFilesAndNothingElse() throws {
        let bystanders = ["tools/other", "tools/" + HelperContract.label + ".old", "daemons/other.plist"]
        for path in bystanders + ["tools/" + HelperContract.label, "daemons/" + HelperContract.label + ".plist"] {
            try "x".write(to: folder.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(try sh(["-c", installation.uninstallScript()]), 0)
        XCTAssertEqual(try contents("tools"), [HelperContract.label + ".old", "other"])
        XCTAssertEqual(try contents("daemons"), ["other.plist"])
        XCTAssertEqual(try sh(["-c", installation.uninstallScript()]), 0, "a second time is no error")
    }

    func testTheRealPaths() throws {
        let system = HelperInstallation.system
        XCTAssertEqual(system.tool, "/Library/PrivilegedHelperTools/io.github.raffaelebiondi.wattdrop.helper")
        XCTAssertEqual(system.plistPath, "/Library/LaunchDaemons/io.github.raffaelebiondi.wattdrop.helper.plist")
        let install = try system.installScript(
            from: "/Applications/WattDrop.app/Contents/Library/WattDropHelper", sha256: sha256(""))
        XCTAssertTrue(install.contains("chown root:wheel \"$new_tool\""))
        XCTAssertTrue(install.contains("chown root:wheel \"$new_plist\""))
        // Checks the syntax without running anything.
        XCTAssertEqual(try sh(["-n", "-c", install]), 0)
        XCTAssertEqual(try sh(["-n", "-c", system.uninstallScript()]), 0)
        XCTAssertFalse(system.uninstallScript().contains("*"))
        XCTAssertTrue(system.uninstallScript().contains(
            "if [ -e '/Library/Application Support/WattDrop/lid' ]; then pmset -a disablesleep 0"))
    }

    func testThePlist() throws {
        let data = Data(try HelperInstallation.system.plist().utf8)
        let plist = try XCTUnwrap(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["Label"] as? String, HelperContract.label)
        XCTAssertEqual(plist["ProgramArguments"] as? [String], [HelperInstallation.system.tool])
        XCTAssertEqual(plist["MachServices"] as? [String: Bool], [HelperContract.label: true])
        XCTAssertEqual(plist["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(plist["KeepAlive"] as? [String: Bool], ["SuccessfulExit": false])
    }

    func testTheScriptIsNotPartOfTheAppleScript() {
        let arguments = HelperInstallation.arguments(script: "S\"cript", prompt: "P\"rompt")
        XCTAssertEqual(arguments.suffix(2), ["S\"cript", "P\"rompt"])
        XCTAssertFalse(arguments.dropLast(2).joined().contains("S\""))
        XCTAssertEqual(arguments.filter { $0.contains("administrator privileges") }.count, 1)
    }

    func testClosingThePasswordWindowIsNotAFailure() {
        XCTAssertNil(HelperInstallation.failure(from: "0:91: execution error: User canceled. (-128)\n"))
        XCTAssertNil(HelperInstallation.failure(from: "0:91: execution error: Annullato dall\u{2019}utente. (-128)\n"))
        XCTAssertNotNil(HelperInstallation.failure(from: "0:91: execution error: cp: no such file (1)\n"))
        XCTAssertNotNil(HelperInstallation.failure(from: ""))
    }

    /// Otherwise it would start with the Mac some day, without the app knowing.
    func testAHelperThatDoesNotStartIsTakenAwayAgain() throws {
        let launchctl = folder.appendingPathComponent("launchctl")
        try "#!/bin/sh\n[ \"$1\" = enable ]\n".write(to: launchctl, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launchctl.path)
        let source = folder.appendingPathComponent("WattDropHelper")
        try "x".write(to: source, atomically: true, encoding: .utf8)
        XCTAssertNotEqual(try sh(["-c", installation.installScript(from: source.path, sha256: sha256("x"))]), 0)
        XCTAssertEqual(try contents("tools"), [])
        XCTAssertEqual(try contents("daemons"), [])
    }
}
