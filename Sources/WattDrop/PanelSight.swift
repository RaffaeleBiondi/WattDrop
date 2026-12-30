import Foundation

/// Whether anyone can see the panel, which is not the same as whether it is open.
///
/// A popover stays open on the desktop it was opened on. Whoever moves to another
/// one, or to an app in full screen, sees it gone, and it would go on measuring
/// and drawing there, for a sixth of a core, until it is closed. So the window
/// server has the last word, as it has for the window.
@MainActor
final class PanelSight {
    private(set) var isSeen = false

    private let isVisible: () -> Bool
    private let onChange: (Bool) -> Void
    /// By when a panel that opens is up.
    private let grace: TimeInterval
    private var check: Task<Void, Never>?

    /// `isVisible` says whether the panel is open and at least partly on screen.
    init(isVisible: @escaping () -> Bool, grace: TimeInterval = 1, onChange: @escaping (Bool) -> Void) {
        self.isVisible = isVisible
        self.grace = grace
        self.onChange = onChange
    }

    /// Believed at once, so that the panel is up to date by the time it is up.
    /// One that never gets there is noticed a little later.
    func opens() {
        set(true)
        check?.cancel()
        check = Task { [weak self, grace] in
            try? await Task.sleep(for: .seconds(grace))
            if !Task.isCancelled { self?.look() }
        }
    }

    func closes() {
        check?.cancel()
        set(false)
    }

    /// Something came between the panel and whoever looked at it, or went away.
    func look() { set(isVisible()) }

    private func set(_ isSeen: Bool) {
        guard isSeen != self.isSeen else { return }
        self.isSeen = isSeen
        onChange(isSeen)
    }
}
