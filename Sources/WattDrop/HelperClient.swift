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

    func install() async throws {
        defer { link.reset() }
        try await HelperInstaller.install()
    }

    /// The helper is asked to put everything back first. If it cannot, it is
    /// removed all the same: being stopped makes it give the fan back too, and
    /// keeping it would leave no way out. But it is said.
    func uninstall() async throws {
        let restored: Bool = (try? await link.send(within: Self.slow) { helper, finish in
            helper.prepareForRemoval { finish(.success($0)) }
        }) ?? false
        defer { link.reset() }
        do { try await HelperInstaller.uninstall() } catch HelperInstaller.Failure.cancelled where restored {
            throw HelperInstaller.Failure.removalCancelled
        }
        if !restored { throw NotRestored() }
    }

    private struct NotRestored: LocalizedError {
        var errorDescription: String? {
            "The helper was removed, but it did not confirm that the charge limit is back to what it was. "
                + "Check it in System Settings, under Battery."
        }
    }
}
