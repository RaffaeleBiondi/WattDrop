import Foundation
import WattDropKit

/// How the app talks to the helper. `HelperClient` does it over XPC; previews
/// and renders use a stand-in.
@MainActor
protocol HelperConnection: AnyObject {
    /// Nil when no helper answers.
    func version() async -> Int?
    func setFan(_ command: FanCommand) async throws -> FanStatus
    func fanStatus() async throws -> FanStatus
    func setCharge(_ settings: ChargeSettings) async throws -> ChargeStatus
    func chargeToFullOnce(_ on: Bool) async throws -> ChargeStatus
    func chargeStatus() async throws -> ChargeStatus
    func powerReport() async throws -> PowerReport
    /// Both ask for the administrator's password.
    func install() async throws
    func uninstall() async throws
}

/// Everything the window shows about the helper, and everything it can ask.
@MainActor
final class HelperModel: ObservableObject {
    enum State: Equatable {
        case unknown, missing, outdated, ready, working
    }

    @Published private(set) var state = State.unknown
    @Published private(set) var fan: FanStatus?
    @Published private(set) var charge: ChargeStatus?
    @Published private(set) var power: PowerReport?
    /// The last thing that went wrong, for the page that caused it.
    @Published var problem: String?

    var isReady: Bool { state == .ready }
    /// Whether the app is keeping the fan from Apple.
    var holdsFan: Bool { held != nil }

    private let connection: HelperConnection
    /// Kept so that it can be renewed. Nil while the fan is Apple's.
    private var held: FanCommand?
    private var renewal: Timer?

    init(connection: HelperConnection) {
        self.connection = connection
    }

    /// For renders and previews: fixed contents, no connection.
    init(state: State, fan: FanStatus? = nil, charge: ChargeStatus? = nil,
         power: PowerReport? = nil, connection: HelperConnection) {
        self.connection = connection
        self.state = state
        self.fan = fan
        self.charge = charge
        self.power = power
    }

    func check() async {
        switch await connection.version() {
        case nil: state = .missing
        case HelperContract.version: state = .ready
        default: state = .outdated
        }
        guard isReady else { return }
        await refreshFan()
        await refreshCharge()
    }

    func install() async {
        state = .working
        problem = nil
        do { try await connection.install() } catch { problem = error.localizedDescription }
        await check()
    }

    func uninstall() async {
        let settings = charge?.settings
        release()
        state = .working
        problem = nil
        do { try await connection.uninstall() } catch { problem = error.localizedDescription }
        fan = nil
        charge = nil
        power = nil
        await check()
        // The helper undoes its limit before the password is asked for, so a
        // cancelled removal has to put it back.
        if isReady, let settings { await refresh { self.charge = try await self.connection.setCharge(settings) } }
    }

    // MARK: fan

    func setFan(_ command: FanCommand) async {
        guard isReady else { return }
        if command == .automatic { release() } else { hold(command) }
        await act { self.fan = try await self.connection.setFan(command) }
    }

    func refreshFan() async {
        guard isReady else { return }
        await refresh { self.fan = try await self.connection.fanStatus() }
    }

    private func hold(_ command: FanCommand) {
        held = command
        guard renewal == nil else { return }
        let timer = Timer(timeInterval: HelperContract.renewal, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.renew() }
        }
        RunLoop.main.add(timer, forMode: .common)
        renewal = timer
    }

    private func release() {
        held = nil
        renewal?.invalidate()
        renewal = nil
    }

    private func renew() async {
        guard let command = held else { return }
        do {
            let status = try await connection.setFan(command)
            guard held == command else { return }
            fan = status
            // The helper gave up on purpose; asking again would fight whoever
            // took the fan.
            if status.note == .takenByAnotherProgram { release() }
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: charge

    func setCharge(_ settings: ChargeSettings) async {
        guard isReady else { return }
        await act { self.charge = try await self.connection.setCharge(settings) }
    }

    func chargeToFullOnce(_ on: Bool) async {
        guard isReady else { return }
        await act { self.charge = try await self.connection.chargeToFullOnce(on) }
    }

    func refreshCharge() async {
        guard isReady else { return }
        await refresh { self.charge = try await self.connection.chargeStatus() }
    }

    // MARK: power

    /// Only while something shows it: the helper measures nothing otherwise.
    func refreshPower() async {
        guard isReady else { return }
        await refresh {
            do { self.power = try await self.connection.powerReport() } catch {
                self.power = nil    // an old report must not pass for a new one
                throw error
            }
        }
    }

    func forgetPower() { power = nil }

    /// Something the user asked for: starts with a clean slate.
    private func act(_ work: () async throws -> Void) async {
        problem = nil
        await refresh(work)
    }

    /// Something done in the background. Its success does not wipe out a
    /// message the user may not have read yet.
    private func refresh(_ work: () async throws -> Void) async {
        do {
            try await work()
        } catch {
            problem = error.localizedDescription
            // It may have been removed behind the app's back.
            guard state == .ready, await connection.version() == nil else { return }
            state = .missing
            release()
            fan = nil
            charge = nil
            power = nil
        }
    }
}
