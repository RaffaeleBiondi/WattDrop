import WattDropKit
import SwiftUI

/// The whole popover: battery pill, power-flow diagram, how long the pack would
/// last if the cable came out, and where the power is going by app.
///
/// It is as tall as its contents, and the popover follows.
struct PanelView: View {
    let snapshot: PowerSnapshot
    var target: Double = 0.80
    var floor: Double = 0.75
    var showsMarkers = false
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
    /// Which sections are open, and what to do when a heading is clicked.
    var open: PanelSections = .apps
    var onToggle: ((PanelSections) -> Void)? = nil
    /// Nil until the section has been opened.
    var history: HistoryPage?
    /// Nil until the section has been opened.
    var hardware: HardwareBreakdown?
    var historyWindow: Binding<PowerHistory.Window> = .constant(.oneHour)
    var hiddenSeries: Binding<Set<HistorySeries>> = .constant([])
    /// False renders only the pill and the diagram.
    var showsExtras = true
    /// False on a Mac with no battery, where there is no flow to draw.
    var hasBattery = true
    /// Called while the user drags the charge-target handle.
    var onTargetChange: ((Double) -> Void)? = nil
    /// Called while the user drags the dashed floor marker.
    var onFloorChange: ((Double) -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var s: Scale { Scale(panelWidth: panelWidth) }

    var body: some View {
        if hasBattery { panel } else { noBattery }
    }

    /// Desktop Macs have no pack, so the diagram would be an empty frame and
    /// the runtime meaningless. Say so instead of drawing nothing.
    private var noBattery: some View {
        let palette = Palette(scheme)
        return VStack(spacing: s(6)) {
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
        .padding(.horizontal, s(Ref.hPadding))
        .padding(.vertical, s(32))
        .frame(width: panelWidth)
    }

    private var panel: some View {
        // Rounded once and shared, so the pill and the diagram agree.
        let flows = DisplayFlows(snapshot)
        return VStack(spacing: 0) {
            BatteryPillView(
                snapshot: snapshot, state: flows.battery, target: target, floor: floor,
                showsMarkers: showsMarkers, s: s,
                onTargetChange: onTargetChange, onFloorChange: onFloorChange
            )

            SankeyView(flows: flows, devices: snapshot.devices,
                       adapterRating: snapshot.adapterRating, percent: snapshot.percent, s: s)
                .padding(.top, s(Ref.diagramGap))

            if showsExtras { sections.padding(.top, s(Ref.sectionGap)) }
        }
        .padding(.top, s(Ref.topPadding))
        .padding(.bottom, s(Ref.bottomPadding))
        .frame(width: panelWidth)
        // The diagram follows the sensors; the list moves on its own slower
        // cadence. Animating them with one curve made the rows lurch whenever a
        // reading arrived.
        .animation(reduceMotion ? nil : Motion.flow, value: snapshot)
        .animation(reduceMotion ? nil : Motion.appFlow, value: rows)
        .animation(reduceMotion ? nil : Motion.appFlow, value: runtimeText)
    }

    /// Everything below the diagram. The panel and the popover grow by
    /// themselves.
    private var sections: some View {
        VStack(alignment: .leading, spacing: s(Ref.barGap)) {
            RuntimeCard(text: runtimeText, isPluggedIn: snapshot.externalConnected,
                        charge: charge, s: s)
                .padding(.bottom, s(Ref.sectionGap - Ref.barGap))
            section("Draw by app", .apps) {
                if rows.isEmpty { measuring } else { AppDrawList(rows: rows, s: s) }
            }
            section("Power History", .history) {
                if let session { BatterySessionView(summary: session, s: s) }
                if let history {
                    HistoryView(
                        points: history.points, totals: history.totals,
                        current: HistoryWatts(snapshot),
                        window: historyWindow, hidden: hiddenSeries,
                        width: s(Ref.contentWidth))
                }
            }
            section("Hardware Power Breakdown", .hardware) {
                if let hardware {
                    HardwareView(breakdown: hardware, width: s(Ref.contentWidth))
                } else {
                    measuring
                }
            }
            section("Battery Health", .battery) { BatteryHealthView(snapshot: snapshot, s: s) }
            section("Keeping the Mac Awake", .awake) { AwakeView(rows: awake, s: s) }
        }
    }

    private func section<Content: View>(
        _ title: String, _ id: PanelSections, @ViewBuilder content: () -> Content
    ) -> some View {
        CollapsibleSection(title: title, isOpen: open.contains(id), s: s,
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
