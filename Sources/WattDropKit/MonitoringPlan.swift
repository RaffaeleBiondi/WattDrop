import Foundation

/// The parts of the panel that open and close. The window's pages say what they
/// need in the same terms.
public struct PanelSections: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let apps = PanelSections(rawValue: 1)
    public static let history = PanelSections(rawValue: 2)
    public static let hardware = PanelSections(rawValue: 4)
    public static let battery = PanelSections(rawValue: 8)
    public static let awake = PanelSections(rawValue: 16)
    public static let temperatures = PanelSections(rawValue: 32)
    public static let fan = PanelSections(rawValue: 64)
    /// The controls that keep the Mac awake, not the list of what does. They
    /// follow announcements from macOS and need nothing measured.
    public static let stayAwake = PanelSections(rawValue: 128)
}

/// Everything the app does repeatedly, given what is on screen.
///
/// One rule for all of it, so that "a closed section costs nothing" is a fact
/// about this type rather than a habit each timer has to keep. Nil and false
/// mean the work does not happen at all, not that its result is thrown away.
public struct MonitoringPlan: Equatable, Sendable {
    /// Seconds between readings of the power flows and the ports.
    public let flows: TimeInterval?
    /// Seconds between passes over the process table, by far the heaviest read.
    public let processes: TimeInterval?
    /// Whether the component counters are open. They are read on the process
    /// pass, whose CPU figure they are shown beside.
    public let readsHardware: Bool
    /// Seconds between looks at what keeps the Mac awake.
    public let awake: TimeInterval?
    /// Seconds between readings of the temperatures and the fan.
    public let sensors: TimeInterval?
    /// Seconds between questions to the helper about the fan and the charge.
    /// Asking costs next to nothing, but nobody needs the answer unseen.
    public let helper: TimeInterval?
    /// Whether the history chart is on screen. Recording does not depend on it:
    /// that only stores readings made anyway.
    public let drawsHistory: Bool
    /// Whether to keep an earlier process reading for the next opening. Without
    /// one the list has nothing to subtract from and starts out empty.
    public let keepsProcessBaseline: Bool

    /// - Parameter panelVisible: whether someone is looking, be it at the panel
    ///   or at the window.
    public init(panelVisible: Bool, showsWatts: Bool, displayAsleep: Bool, open: PanelSections) {
        flows = SamplingCadence.interval(
            panelVisible: panelVisible, showsWatts: showsWatts, displayAsleep: displayAsleep)
        let isWatched = panelVisible && !displayAsleep
        let needsProcesses = !open.isDisjoint(with: [.apps, .hardware])
        processes = isWatched && needsProcesses ? Motion.appInterval : nil
        readsHardware = isWatched && open.contains(.hardware)
        awake = isWatched && open.contains(.awake) ? SamplingCadence.awakeInterval : nil
        sensors = isWatched && !open.isDisjoint(with: [.temperatures, .fan]) ? SamplingCadence.sensorInterval : nil
        helper = isWatched ? SamplingCadence.helperInterval : nil
        drawsHistory = isWatched && open.contains(.history)
        keepsProcessBaseline = !panelVisible && !displayAsleep && needsProcesses
    }
}
