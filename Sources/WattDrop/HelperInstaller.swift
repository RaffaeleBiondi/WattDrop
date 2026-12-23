import Foundation
import WattDropKit

/// Puts the helper that comes inside the app where launchd can start it as root,
/// and takes it away again. Both ask for an administrator's password, once.
enum HelperInstaller {
    enum Failure: LocalizedError, Equatable {
        case cancelled, notInTheApp, notAnAdministrator
        /// The removal was called off after the helper had put everything back.
        case removalCancelled
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .cancelled: return "Nothing was changed, because the password was not given."
            case .removalCancelled:
                return "The helper is still installed, because the password was not given. "
                    + "The fan and the charge limit were already handed back to macOS."
            case .notInTheApp: return "This copy of WattDrop does not contain the helper."
            case .notAnAdministrator: return "The helper only works for an administrator of this Mac."
            case .failed(let reason): return "macOS could not make the change. \(reason)"
            }
        }
    }

    static func install() async throws {
        let source = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/WattDropHelper").path
        guard FileManager.default.isExecutableFile(atPath: source) else { throw Failure.notInTheApp }
        // Anyone can type an administrator's password here, but the helper would
        // then turn this user away.
        guard AdminGroup.contains(getuid()) else { throw Failure.notAnAdministrator }
        try await run(HelperInstallation.system.installScript(from: source), prompt: HelperInstallation.installPrompt)
    }

    static func uninstall() async throws {
        try await run(HelperInstallation.system.uninstallScript(), prompt: HelperInstallation.uninstallPrompt)
    }

    /// In a process of its own: the password window can stay open for minutes,
    /// and the app must go on drawing, and renewing its hold on the fan.
    private static func run(_ script: String, prompt: String) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = HelperInstallation.arguments(script: script, prompt: prompt)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors

        let (status, output) = try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<(Int32, String), Error>) in
            DispatchQueue.global().async {
                do { try process.run() } catch { return continuation.resume(throwing: error) }
                // Read to the end first: a full pipe would keep it from ending.
                let data = errors.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: (process.terminationStatus, String(decoding: data, as: UTF8.self)))
            }
        }
        guard status != 0 else { return }
        throw HelperInstallation.failure(from: output).map(Failure.failed) ?? Failure.cancelled
    }
}
