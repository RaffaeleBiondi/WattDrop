import Foundation

/// The list of what the Mac's power goes to, by app.
///
/// The rows always add up to the Mac's load exactly. Apps too small or too many
/// to be listed are in the remainder, which says how much they are. As in
/// `HardwareBreakdown`, readings from slightly different moments can add up to
/// more than the load, and are then all scaled down by the same factor.
public struct DrawRows: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case app(pid: Int32, name: String)
        /// Processes of other accounts, measured.
        case systemProcesses
        /// What is left once apps and system processes are taken out.
        case otherHardware
        /// What is left when system processes could not be measured.
        case systemAndDisplay
    }

    public struct Row: Equatable, Sendable, Identifiable {
        public let kind: Kind
        public let watts: Double

        /// The app's pid, or a negative number no process has.
        public var id: Int32 {
            switch kind {
            case .app(let pid, _): return pid
            case .systemAndDisplay: return -1
            case .systemProcesses: return -2
            case .otherHardware: return -3
            }
        }
    }

    /// Below this a row says nothing useful and just looks broken.
    public static let smallestApp = 0.05

    /// Heaviest app first, the remainder last. Empty when there is no load.
    public let rows: [Row]
    /// The part of the remainder that is apps without a row.
    public let unlistedApps: Double
    public let isScaled: Bool

    /// - Parameters:
    ///   - apps: every app measured, in any order.
    ///   - limit: how many of them may have a row.
    ///   - systemProcesses: `PowerReport.systemProcesses` in watts, or nil
    ///     without one, which leaves a single row for the rest.
    ///   - macLoad: `PowerSnapshot.macLoad`.
    public init(apps: [AppPower], limit: Int, systemProcesses: Double?, macLoad: Double) {
        guard macLoad.isFinite, macLoad > 0 else {
            rows = []
            unlistedApps = 0
            isScaled = false
            return
        }
        let apps = apps.filter { $0.watts.isFinite && $0.watts > 0 }
            .sorted { ($0.watts, $1.name) > ($1.watts, $0.name) }
        let system = systemProcesses.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }

        let total = apps.reduce(0) { $0 + $1.watts } + (system ?? 0)
        let scale = total > macLoad ? macLoad / total : 1
        let listed = apps.filter { $0.watts >= Self.smallestApp }.prefix(max(0, limit))

        var rows = listed.map { Row(kind: .app(pid: $0.pid, name: $0.name), watts: $0.watts * scale) }
        if let system { rows.append(Row(kind: .systemProcesses, watts: system * scale)) }
        let shown = rows.reduce(0) { $0 + $1.watts }
        rows.append(Row(kind: system == nil ? .systemAndDisplay : .otherHardware,
                        watts: max(0, macLoad - shown)))

        self.rows = rows
        isScaled = scale < 1
        let everyApp = apps.reduce(0) { $0 + $1.watts }
        unlistedApps = max(0, everyApp - listed.reduce(0) { $0 + $1.watts }) * scale
    }
}
