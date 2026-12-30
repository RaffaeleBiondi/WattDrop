import Foundation
import WattDropKit

/// Talks to the installed helper over XPC.
@MainActor
final class HelperClient: HelperConnection {
    /// All calls queue behind each other in the helper, so a fan command may
    /// have to wait for a charge limit, which macOS takes seconds to confirm.
    private static let quick: TimeInterval = 6
    private static let slow: TimeInterval = 12

    private let link = HelperLink {
        NSXPCConnection(machServiceName: HelperContract.label, options: .privileged)
    }

    var isInstalled: Bool { FileManager.default.fileExists(atPath: HelperInstallation.system.plistPath) }

    func version() async -> Int? {
        try? await link.send(within: 3) { helper, finish in helper.version { finish(.success($0)) } }
    }

    func setFan(_ command: FanCommand) async throws -> FanStatus {
        let data = try JSONEncoder().encode(command)
        return try await link.ask(within: Self.quick) { $0.setFan(data, reply: $1) }
    }

    func fanStatus() async throws -> FanStatus {
        try await link.ask(within: Self.quick) { $0.fanStatus(reply: $1) }
    }

    func setCharge(_ settings: ChargeSettings) async throws -> ChargeStatus {
        let data = try JSONEncoder().encode(settings)
        return try await link.ask(within: Self.slow) { $0.setCharge(data, reply: $1) }
    }

    func chargeToFullOnce(_ on: Bool) async throws -> ChargeStatus {
        try await link.ask(within: Self.slow) { $0.chargeToFullOnce(on, reply: $1) }
    }

    func chargeStatus() async throws -> ChargeStatus {
        try await link.ask(within: Self.quick) { $0.chargeStatus(reply: $1) }
    }

    func powerReport() async throws -> PowerReport {
        try await link.ask(within: Self.slow) { $0.powerReport(reply: $1) }
    }

    func setLid(_ staysAwake: Bool) async throws -> LidStatus {
        try await link.ask(within: Self.slow) { $0.setLid(staysAwake, reply: $1) }
    }

    func install() async throws {
        defer { link.reset() }
        try await HelperInstaller.install()
    }

    /// The helper is asked to put everything back first. If it cannot, it is
    /// removed all the same: being stopped makes it give the fan back too, and
    /// keeping it would leave no way out. But it is said.
    func uninstall() async throws {
        let before = try? await chargeStatus()
        let restored: Bool = (try? await link.send(within: Self.slow) { helper, finish in
            helper.prepareForRemoval { finish(.success($0)) }
        }) ?? false
        defer { link.reset() }
        do { try await HelperInstaller.uninstall() } catch HelperInstaller.Failure.cancelled where restored {
            throw HelperInstaller.Failure.removalCancelled
        }
        // Being stopped is the helper's second chance to put things back.
        if !restored, let problem = NotRestored(charge: before) { throw problem }
    }

    /// What is still not as it was. Read without the helper, which is gone.
    private struct NotRestored: LocalizedError {
        private let isFanHeld: Bool
        private let original: Int?
        private let isSleepOff = MacLid.isSleepDisabled() == true

        init?(charge: ChargeStatus?) {
            let smc = SMCReader()
            let fans = Int(smc?.double("FNum") ?? 0)
            isFanHeld = (0..<max(0, min(fans, 10))).contains { fan in
                FanModeKey.allCases.contains { smc?.double($0.name(fan: fan)) == Double(FanMode.manual) }
            }
            // With another program's limit in force there was nothing to undo.
            original = charge?.hasYielded == true ? nil : charge?.originalLimit
            if !isFanHeld, original == nil, charge != nil, !isSleepOff { return nil }
        }

        var errorDescription: String? {
            var text = "The helper was removed."
            if isFanHeld {
                text += " The fan is still not back under macOS's control. Install the helper again, which gives "
                    + "the fan back as it starts, or restart the Mac."
            }
            if isSleepOff {
                text += " The Mac still cannot sleep. Turn that off in Terminal with: sudo pmset -a disablesleep 0."
            }
            if let original {
                text += " It did not confirm that the charge limit is back to \(original)%. "
                    + "Check it in System Settings, under Battery."
            } else if !isFanHeld, !isSleepOff {
                text += " It did not confirm that the charge limit is back to what it was. "
                    + "Check it in System Settings, under Battery."
            }
            return text
        }
    }
}
