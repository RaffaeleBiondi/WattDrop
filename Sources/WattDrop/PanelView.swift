import WattDropKit
import SwiftUI

/// The whole popover: battery pill, power-flow diagram, how long the pack would
/// last if the cable came out, the sections the user chose, and the way to the
/// window.
///
/// It is as tall as its contents, and the popover follows.
struct PanelView: View {
    let snapshot: PowerSnapshot
    /// The charge limit, 0...1. Nil without the helper, which is what sets it.
    var limit: Double?
    /// Where charging starts again. Nil without a range.
    var floor: Double?
    var panelWidth: CGFloat = 340
    /// Rows for the per-app section, already including the system remainder.
    var rows: [DrawRow] = []
    /// Pre-formatted runtime, e.g. "2h 18m".
    var runtimeText: String?
    /// Nil unless the pack is charging.
    var charge: ChargeText?
    /// The last stretch on battery, shown with the history.
    var session: BatterySession.Summary?
    var awake: [AwakeRow] = []
    /// What the user chose to have here, in order.
    var sections: [PanelSections] = []
    /// Which sections are open, and what to do when a heading is clicked.
    var open: PanelSections = .apps
    var onToggle: ((PanelSections) -> Void)? = nil
    /// Nil until the section has been opened.
    var history: HistoryPage?
    /// Nil until the section has been opened.
    var hardware: HardwareBreakdown?
    /// The hottest chip sensor and the fan. Nil until measured.
    var hottest: Double?
    var fanRPM: Double?
    /// In place of the one-line readings above.
    var temperatures: AnyView?
    var fan: AnyView?
    /// The controls that keep the Mac awake, and what they are doing.
    var stayAwake: AnyView?
    var stayAwakeNote: String?
    var historyWindow: Binding<PowerHistory.Window> = .constant(.oneHour)
    var hiddenSeries: Binding<Set<HistorySeries>> = .constant([])
    /// False renders only the pill and the diagram.
    var showsExtras = true
    /// False on a Mac with no battery, where there is no flow to draw.
    var hasBattery = true
    /// Called while the user drags the charge-limit handle.
    var onLimitChange: ((Double) -> Void)? = nil
    /// Called while the user drags the dashed floor marker.
    var onFloorChange: ((Double) -> Void)? = nil
    var onOpenWindow: () -> Void = {}

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var s: Scale { Scale(panelWidth: panelWidth) }

    var body: some View {
        if hasBattery { panel } else { noBattery }
    }

    /// Desktop Macs have no pack, so the diagram would be an empty frame and
    /// the runtime meaningless. Say so instead of drawing nothing.
    private var noBattery: some View {
        VStack(spacing: 0) {
            NoBatteryView(s: s).padding(.vertical, s(32))
            if showsExtras { OpenWindowRow(s: s, action: onOpenWindow) }
        }
        .padding(.horizontal, s(Ref.hPadding))
        .padding(.bottom, showsExtras ? s(Self.lastRowPadding) : 0)
        .frame(width: panelWidth)
    }

    /// The last row has air of its own, so the panel adds less below it.
    private static let lastRowPadding: CGFloat = 8

    private var panel: some View {
        // Rounded once and shared, so the pill and the diagram agree.
        let flows = DisplayFlows(snapshot)
        return VStack(spacing: 0) {
            pill(flows.battery).arrives(0)

            SankeyView(flows: flows, devices: snapshot.devices,
                       adapterRating: snapshot.adapterRating, percent: snapshot.percent, s: s)
                .padding(.top, s(Ref.diagramGap))

            if showsExtras { extras.padding(.top, s(Ref.sectionGap)) }
        }
        .padding(.top, s(Ref.topPadding))
        .padding(.bottom, s(showsExtras ? Self.lastRowPadding : Ref.bottomPadding))
        .frame(width: panelWidth)
        // The diagram follows the sensors; the list moves on its own slower
        // cadence. Animating them with one curve made the rows lurch whenever a
        // reading arrived.
        .animation(reduceMotion ? nil : Motion.flow, value: snapshot)
        .animation(reduceMotion ? nil : Motion.appFlow, value: rows)
        .animation(reduceMotion ? nil : Motion.appFlow, value: runtimeText)
    }

    private func pill(_ battery: DisplayFlows.BatteryState) -> some View {
        BatteryPillView(
            snapshot: snapshot, state: battery, target: limit, floor: floor, s: s,
            onTargetChange: onLimitChange, onFloorChange: onFloorChange
        )
        .modifier(LimitDescription(
            percent: limit.map { Int(($0 * 100).rounded()) },
            low: floor.map { Int(($0 * 100).rounded()) }, change: { onLimitChange?($0) }))
    }

    /// Everything below the diagram. The panel and the popover grow by
    /// themselves.
    private var extras: some View {
        VStack(alignment: .leading, spacing: s(Ref.barGap)) {
            RuntimeCard(text: runtimeText, isPluggedIn: snapshot.externalConnected,
                        charge: charge, s: s)
                .arrives(4)
            let shown = PanelLayout.cleaned(sections)
            if !shown.isEmpty {
                VStack(alignment: .leading, spacing: s(Ref.barGap)) {
                    ForEach(Array(shown.enumerated()), id: \.element) { index, id in
                        section(id.title, id, note: id == .stayAwake ? stayAwakeNote : nil) { contents(of: id) }
                            .arrives(5 + Double(index))
                    }
                }
                .padding(.top, s(Ref.sectionGap - Ref.barGap))
            }
            OpenWindowRow(s: s, action: onOpenWindow)
                .arrives(5 + Double(shown.count))
        }
    }

    @ViewBuilder private func contents(of id: PanelSections) -> some View {
        switch id {
        case .apps:
            if rows.isEmpty { measuring } else { AppDrawList(rows: rows, s: s) }
        case .history:
            if let session { BatterySessionView(summary: session, s: s) }
            if let history {
                HistoryView(
                    points: history.points, totals: history.totals,
                    current: HistoryWatts(snapshot),
                    window: historyWindow, hidden: hiddenSeries,
                    width: s(Ref.contentWidth))
            }
        case .hardware:
            if let hardware {
                HardwareView(breakdown: hardware, width: s(Ref.contentWidth))
            } else {
                measuring
            }
        case .temperatures:
            if let temperatures {
                temperatures
            } else if let hottest {
                InfoRow(symbol: "thermometer.medium", name: "Hottest chip sensor", detail: nil,
                        value: PanelText.celsius(hottest), s: s)
            } else {
                measuring
            }
        case .fan:
            if let fan {
                fan
            } else if let fanRPM {
                InfoRow(symbol: "fanblades", name: "Speed", detail: nil,
                        value: PanelText.rpm(fanRPM), s: s)
            } else {
                measuring
            }
        case .battery:
            BatteryHealthView(snapshot: snapshot, s: s)
        case .stayAwake:
            stayAwake
        case .awake:
            AwakeView(rows: awake, s: s)
        default:
            EmptyView()
        }
    }

    private func section<Content: View>(
        _ title: String, _ id: PanelSections, note: String?, @ViewBuilder content: () -> Content
    ) -> some View {
        CollapsibleSection(title: title, note: note, isOpen: open.contains(id), s: s,
                           toggle: { onToggle?(id) }, content: content)
    }

    /// Two readings a second apart are needed before there is anything to list.
    private var measuring: some View {
        Text("Measuring\u{2026}")
            .font(.system(size: s(Ref.rowFontSize)))
            .foregroundStyle(Palette(scheme).muted)
            .padding(.horizontal, s(Ref.rowInset))
            .frame(height: s(Ref.rowHeight))
    }
}

/// What the charge handle stands for, for the pointer and for VoiceOver, which
/// can also move it. Says nothing while there is no handle.
private struct LimitDescription: ViewModifier {
    let percent: Int?
    let low: Int?
    let change: (Double) -> Void

    func body(content: Content) -> some View {
        if let percent {
            content
                .help("Charge limit: \(percent)%. Drag the bar to change where charging stops."
                    + (low.map { " Below the dashed line, at \($0)%, charging starts again." } ?? ""))
                .accessibilityValue("charge limit \(percent) percent")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: change(Double(min(100, percent + 5)) / 100)
                    case .decrement: change(Double(max(20, percent - 5)) / 100)
                    @unknown default: break
                    }
                }
        } else {
            content
        }
    }
}

/// The way from the panel to everything else. Quieter than the bars above it,
/// which it is not one of.
private struct OpenWindowRow: View {
    let s: Scale
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        let palette = Palette(scheme)
        let shape = RoundedRectangle(cornerRadius: s(Ref.sectionRadius), style: .continuous)
        Button(action: action) {
            HStack(spacing: s(Ref.rowIconGap)) {
                Image(systemName: "macwindow")
                    .font(.system(size: s(Ref.rowFontSize)))
                    .frame(width: s(Ref.rowIcon))
                Text("Open WattDrop")
                    .font(.system(size: s(Ref.rowFontSize)))
                Spacer(minLength: 0)
            }
            .foregroundStyle(isHovered ? palette.label : palette.muted)
            .padding(.horizontal, s(Ref.sectionInset))
            .frame(width: s(Ref.contentWidth), height: s(Ref.rowHeight + 2))
            .background(isHovered ? palette.surface(.neutral) : .clear, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(SpringyButtonStyle(depth: 0.97))
        .onHover { isHovered = $0 }
        .help("Settings, and everything WattDrop can show")
    }
}

/// What there is to say about the flows of a Mac without a battery.
struct NoBatteryView: View {
    let s: Scale

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme)
        VStack(spacing: s(6)) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: s(24)))
                .foregroundStyle(palette.base(.neutral))
                .padding(.bottom, s(4))
            Text("No battery")
                .font(.system(size: s(Ref.nodeFigure), weight: .semibold))
                .foregroundStyle(palette.label)
            Text("WattDrop needs a laptop battery to chart power flow.")
                .font(.system(size: s(Ref.runtimeCaptionSize)))
                .foregroundStyle(palette.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }
}

extension PanelSections {
    /// The name on its bar, and in the list where it is chosen.
    var title: String {
        switch self {
        case .apps: "Draw by app"
        case .history: "Power History"
        case .hardware: "Hardware Power Breakdown"
        case .temperatures: "Temperatures"
        case .fan: "Fan"
        case .battery: "Battery Health"
        case .stayAwake: "Stay Awake"
        case .awake: "Keeping the Mac Awake"
        default: ""
        }
    }
}

enum PanelText {
    static func celsius(_ degrees: Double) -> String { String(format: "%.0f\u{00B0}C", degrees) }
    static func rpm(_ speed: Double) -> String { String(format: "%.0f rpm", speed) }
}

/// What the history section draws, fetched together so the chart and its totals
/// always describe the same moment.
struct HistoryPage: Equatable {
    let points: [HistoryPoint]
    let totals: HistoryTotals

    init(_ history: PowerHistory, window: PowerHistory.Window) {
        points = history.series(for: window)
        totals = history.totals(for: window)
    }
}
