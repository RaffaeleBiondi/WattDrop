import Foundation
import WattDropKit

/// How the app talks to the helper. `HelperClient` does it over XPC; previews
/// and renders use a stand-in.
@MainActor
protocol HelperConnection: AnyObject {
    /// Whether its files are there, answering or not.
    var isInstalled: Bool { get }
    /// Nil when no helper answers.
    func version() async -> Int?
    func setFan(_ command: FanCommand) async throws -> FanStatus
    func fanStatus() async throws -> FanStatus
    func setCharge(_ settings: ChargeSettings) async throws -> ChargeStatus
    func chargeToFullOnce(_ on: Bool) async throws -> ChargeStatus
    func chargeStatus() async throws -> ChargeStatus
    func powerReport() async throws -> PowerReport
    func setLid(_ staysAwake: Bool) async throws -> LidStatus
    /// Both ask for the administrator's password.
    func install() async throws
    func uninstall() async throws
}

/// Everything the window shows about the helper, and everything it can ask.
@MainActor
final class HelperModel: ObservableObject {
    enum State: Equatable {
        case unknown, missing, outdated, ready, working
        /// Installed, and does not answer.
        case silent
    }

    /// What a problem is about, so that a success only clears its own.
    private enum Errand: CaseIterable { case helper, fan, charge, lid, power }

    @Published private(set) var state = State.unknown
    @Published private(set) var fan: FanStatus?
    @Published private(set) var charge: ChargeStatus?
    @Published private(set) var power: PowerReport?
    /// What went wrong with something the user asked for, and in the background.
    @Published private var asked: [Errand: String] = [:]
    @Published private var polled: [Errand: String] = [:]
    var problem: String? {
        Errand.allCases.lazy.compactMap { self.asked[$0] }.first
            ?? Errand.allCases.lazy.compactMap { self.polled[$0] }.first
    }

    var lidProblem: String? { polled[.lid] }

    var isReady: Bool { state == .ready }
    /// Whether the app is keeping the fan from Apple.
    var holdsFan: Bool { held != nil }

    private let connection: HelperConnection
    /// Kept so that it can be renewed. Nil while the fan is Apple's.
    private var held: FanCommand?
    private var renewal: Timer?
    /// Whether closing the lid leaves the Mac awake, as the helper said last.
    @Published private(set) var isLidHeld = false
    /// Whether that has been asked for, and has to be renewed.
    private(set) var asksForLid = false
    /// Called each time the helper says that it is.
    var onLidHeld: (() -> Void)?
    private var lidRenewal: Timer?
    private var again: Task<Void, Never>?
    private let retry: Duration

    init(connection: HelperConnection, retry: Duration = .seconds(5)) {
        self.connection = connection
        self.retry = retry
    }

    /// For renders and previews: fixed contents, no connection.
    init(state: State, fan: FanStatus? = nil, charge: ChargeStatus? = nil,
         power: PowerReport? = nil, connection: HelperConnection) {
        self.connection = connection
        retry = .seconds(5)
        self.state = state
        self.fan = fan
        self.charge = charge
        self.power = power
    }

    func check() async {
        guard state != .working else { return }
        let version = await connection.version()
        // The password window may have opened meanwhile.
        guard state != .working else { return }
        await found(version)
    }

    /// An app that was updated brings its helper along, so that both are renewed
    /// in one go. All it takes is the password, and that is asked for by itself
    /// only once for each version: whoever says no finds the button in the pages.
    func checkAfterLaunch(_ defaults: UserDefaults = .standard) async {
        await check()
        guard state == .outdated, defaults.integer(forKey: Self.offeredKey) != HelperContract.version else { return }
        defaults.set(HelperContract.version, forKey: Self.offeredKey)
        await install()
    }

    private static let offeredKey = "offeredHelperVersion"

    private func found(_ version: Int?) async {
        switch version {
        case nil: state = connection.isInstalled ? .silent : .missing
        case HelperContract.version: state = .ready
        default: state = .outdated
        }
        guard isReady else {
            release()
            forgetLid()
            fan = nil
            charge = nil
            power = nil
            polled = [:]
            if state == .silent { checkAgain() }
            return
        }
        await refreshFan()
        await refreshCharge()
    }

    /// It may only be starting, and the fan and the pages wait for it.
    private func checkAgain() {
        guard again == nil else { return }
        again = Task {
            try? await Task.sleep(for: retry)
            again = nil
            await check()
        }
    }

    func install() async {
        guard state != .working else { return }
        state = .working
        asked = [:]
        do { try await connection.install() } catch { asked[.helper] = error.localizedDescription }
        await found(await connection.version())
    }

    func uninstall() async {
        guard state != .working else { return }
        await refreshCharge()
        guard state != .working else { return }
        let before = charge
        release()
        forgetLid()
        state = .working
        asked = [:]
        do { try await connection.uninstall() } catch { asked[.helper] = error.localizedDescription }
        await found(await connection.version())
        // The helper undoes its limit before the password is asked for, so a
        // cancelled removal has to put it back. Not over one set elsewhere.
        if isReady, let before, !before.hasYielded, let settings = before.settings {
            await refresh(.charge) { self.charge = try await self.connection.setCharge(settings) }
        }
    }

    // MARK: fan

    func setFan(_ command: FanCommand) async {
        guard isReady else { return }
        if command == .automatic { release() } else { hold(command) }
        await act(.fan) { self.fan = try await self.connection.setFan(command) }
    }

    func refreshFan() async {
        guard isReady else { return }
        await refresh(.fan) {
            do { self.fan = try await self.connection.fanStatus() } catch HelperLink.Failure.refused(HelperContract.noFan) {
                self.fan = nil
            }
        }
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
            asked[.fan] = nil
            polled[.fan] = nil
            // The helper gave up on purpose; asking again would fight whoever
            // took the fan.
            if status.note == .takenByAnotherProgram { release() }
        } catch {
            guard held == command else { return }
            polled[.fan] = error.localizedDescription
        }
    }

    // MARK: lid

    /// Whether it is as asked now. While it is on, it is asked for again and
    /// again: an app that is gone must not leave a Mac that cannot sleep.
    @discardableResult
    func setLid(_ staysAwake: Bool) async -> Bool {
        guard isReady || !staysAwake else { return false }
        asksForLid = staysAwake
        if staysAwake {
            if lidRenewal == nil {
                let timer = Timer(timeInterval: HelperContract.lidRenewal, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.asksForLid else { return }
                        await self.sendLid(true)
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                lidRenewal = timer
            }
        } else {
            lidRenewal?.invalidate()
            lidRenewal = nil
        }
        // Without renewals the helper lets go by itself.
        guard isReady else { return false }
        return await sendLid(staysAwake)
    }

    @discardableResult
    private func sendLid(_ staysAwake: Bool) async -> Bool {
        var isDone = false
        await refresh(.lid) {
            do {
                let status = try await self.connection.setLid(staysAwake)
                // A late answer says nothing about what was asked since.
                guard self.asksForLid == staysAwake else { return }
                if self.isLidHeld != status.isHeld { self.isLidHeld = status.isHeld }
                isDone = status.isHeld == staysAwake
                if staysAwake, status.isHeld { self.onLidHeld?() }
            } catch {
                if self.asksForLid == staysAwake, staysAwake { self.isLidHeld = false }
                throw error
            }
        }
        return isDone
    }

    private func forgetLid() {
        asksForLid = false
        lidRenewal?.invalidate()
        lidRenewal = nil
        if isLidHeld { isLidHeld = false }
    }

    // MARK: charge

    /// Why it failed. Nil when it did not.
    @discardableResult
    func setCharge(_ settings: ChargeSettings) async -> String? {
        guard isReady else { return nil }
        return await act(.charge) { self.charge = try await self.connection.setCharge(settings) }
    }

    @discardableResult
    func chargeToFullOnce(_ on: Bool) async -> String? {
        guard isReady else { return nil }
        return await act(.charge) { self.charge = try await self.connection.chargeToFullOnce(on) }
    }

    func refreshCharge() async {
        guard isReady else { return }
        await refresh(.charge) { self.charge = try await self.connection.chargeStatus() }
    }

    // MARK: power

    /// Only while something shows it: the helper measures nothing otherwise.
    func refreshPower() async {
        guard isReady else { return }
        await refresh(.power) {
            do { self.power = try await self.connection.powerReport() } catch {
                self.power = nil    // an old report must not pass for a new one
                throw error
            }
        }
    }

    func forgetPower() { power = nil }

    /// Something the user asked for: starts with a clean slate.
    @discardableResult
    private func act(_ errand: Errand, _ work: () async throws -> Void) async -> String? {
        asked = [:]
        guard let error = await attempt(work) else {
            polled[errand] = nil
            return nil
        }
        asked[errand] = error
        return error
    }

    /// Something done in the background. Its success does not wipe out a
    /// message the user may not have read yet.
    private func refresh(_ errand: Errand, _ work: () async throws -> Void) async {
        let error = await attempt(work)
        if polled[errand] != error { polled[errand] = error }
    }

    private func attempt(_ work: () async throws -> Void) async -> String? {
        do {
            try await work()
            return nil
        } catch {
            // It may have been removed behind the app's back.
            if state == .ready, await connection.version() == nil, state == .ready { await found(nil) }
            return error.localizedDescription
        }
    }
}
