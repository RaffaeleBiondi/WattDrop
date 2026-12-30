import Foundation
import WattDropKit

/// Sends a shut Mac to sleep once WattDrop no longer keeps it awake. macOS does
/// not catch up on the sleep it skipped, and a Mac in a bag must not stay awake.
///
/// That works only after sleep has been turned back on, which the helper may not
/// manage at once, or may do by itself later. So what counts is what macOS says,
/// not the helper's answer, and for a while it is looked up again and again.
/// Nothing runs while nothing is owed.
@MainActor
final class SleepDebt {
    static let checkEvery: TimeInterval = 3
    /// For how long the helper is asked again. After a failure it tries by itself
    /// one lease later, counted anew each time it is asked, so asking has to stop
    /// early enough for that try to be seen.
    static let retries: TimeInterval = 15
    static let patience = retries + HelperContract.lidLease + 15

    private let isSleepDisabled: () -> Bool?
    private let owesSleep: () -> Bool
    private let release: () async -> Bool
    private let sleepNow: () -> Void
    private let now: () -> TimeInterval
    private let pause: (TimeInterval) async -> Void

    /// Whether staying awake has been asked for, and not yet ended.
    private var isHolding = false
    /// Whether the helper said that the Mac stays awake.
    private var wasHeld = false
    /// Whether sleep was still on when WattDrop asked. Otherwise someone else had
    /// turned it off, and it is not WattDrop that keeps the Mac awake.
    private var isOurs = false
    private(set) var task: Task<Void, Never>?

    /// `release` asks the helper to let the Mac sleep, and is true if it did.
    init(isSleepDisabled: @escaping () -> Bool?, owesSleep: @escaping () -> Bool,
         release: @escaping () async -> Bool, sleepNow: @escaping () -> Void,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         pause: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.isSleepDisabled = isSleepDisabled
        self.owesSleep = owesSleep
        self.release = release
        self.sleepNow = sleepNow
        self.now = now
        self.pause = pause
    }

    /// Before the helper is asked to keep the Mac awake.
    func hold() {
        drop()
        if isSleepDisabled() != true {
            isOurs = true
            if !isHolding { wasHeld = false }
        }
        isHolding = true
    }

    /// The helper said that it does.
    func held() { wasHeld = true }

    /// Staying awake is over: lets go, and sees to the sleep that is owed.
    func settle() {
        guard isHolding else { return }
        isHolding = false
        task = Task { await letGoAndSleep() }
    }

    /// Nothing is owed any more: someone is using the Mac, or it has slept.
    func drop() { task?.cancel() }

    private func letGoAndSleep() async {
        let start = now()
        let wasDisabled = isSleepDisabled() == true
        // Also with the lid open, when nothing is owed.
        var isReleased = await release()
        guard !Task.isCancelled else { return }
        // The helper only turns back on what it turned off, be it for an app that
        // crashed and is back.
        if wasDisabled, isReleased, isSleepDisabled() != true { isOurs = true }
        let isOwed = wasHeld && isOurs

        while !Task.isCancelled {
            let canSleep = isSleepDisabled() != true
            if canSleep { isOurs = false }
            guard isOwed, owesSleep() else { return }
            if canSleep { return sleepNow() }
            // Still off after the helper let go: that is someone else's doing.
            guard !isReleased, now() - start < Self.patience else { return }
            await pause(Self.checkEvery)
            if !Task.isCancelled, owesSleep(), isSleepDisabled() == true, now() - start < Self.retries {
                isReleased = await release()
            }
        }
    }
}
