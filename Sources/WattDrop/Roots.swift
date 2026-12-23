import AppKit
import WattDropKit
import SwiftUI

/// Charge settings on their way from the panel to the Battery page, which says
/// what they will do before they are applied.
@MainActor
final class ChargeProposal: ObservableObject {
    @Published private(set) var settings: ChargeSettings?
    /// The same limit can be proposed twice, and has to be asked about twice.
    private(set) var count = 0

    func make(_ new: ChargeSettings) {
        count += 1
        settings = new
    }

    func drop() { if settings != nil { settings = nil } }
}

/// Wraps the panel so it re-renders whenever the monitor publishes.
struct PanelRoot: View {
    @ObservedObject var monitor: PowerMonitor
    @ObservedObject var helper: HelperModel
    let openWindow: () -> Void
    /// For a limit below the present charge, which drains the battery and
    /// deserves a word first.
    let propose: (ChargeSettings) -> Void
    @ObservedObject var settings = Settings.shared

    /// Set once the panel has been measured.
    @State private var height: CGFloat = 0
    /// Where the handle is while it is being dragged, and until the helper has
    /// answered.
    @State private var dragged: ChargeSettings?
    @State private var sending: Task<Void, Never>?

    var body: some View {
        // With every section open the panel can outgrow a small screen.
        let room = (NSScreen.main?.visibleFrame.height ?? 800) - 24
        Group {
            if height > room {
                ScrollView(.vertical) { panel }.frame(height: room)
            } else {
                panel
            }
        }
        // When the panel's height changes there is a moment when the popover
        // still has the old one. Content that does not fit is centred by
        // default, which would jolt the whole panel; hold it by the top.
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
    }

    /// The limit in force. Nil when the handle is only a marker.
    private var limit: ChargeSettings? { helper.limitsCharge ? dragged ?? helper.charge?.settings : nil }

    private var panel: some View {
        let s = Scale(panelWidth: Settings.panelWidth)
        return PanelView(
            snapshot: monitor.panelSnapshot,
            target: limit.map { Double($0.limit) / 100 } ?? settings.chargeTarget,
            floor: limit.map { $0.resumeBelow.map { Double($0) / 100 } } ?? settings.resumeFloor,
            showsMarkers: limit != nil || settings.chargeAlerts,
            targetIsLimit: limit != nil,
            panelWidth: Settings.panelWidth,
            rows: monitor.panelRows,
            runtimeText: monitor.panelRuntime,
            charge: monitor.panelCharge,
            session: monitor.panelSession,
            awake: monitor.panelAwake,
            sections: PanelLayout.cleaned(settings.panelSections),
            open: settings.openSections,
            onToggle: { settings.openSections.formSymmetricDifference($0) },
            history: monitor.panelHistory,
            hardware: monitor.panelHardware,
            hottest: monitor.panelHottest,
            fanRPM: monitor.panelFanRPM,
            temperatures: monitor.panelTemperatures.isEmpty ? nil
                : AnyView(TemperatureRows(readings: monitor.panelTemperatures, s: s)),
            fan: monitor.panelFanRPM == nil ? nil
                : AnyView(FanRow(rpm: monitor.panelFanRPM, hottest: monitor.panelHottest, status: helper.fan, s: s)),
            historyWindow: Binding(get: { settings.historyWindow }, set: {
                settings.historyWindow = $0
                monitor.historyWindow = $0
            }),
            hiddenSeries: $settings.hiddenSeries,
            hasBattery: monitor.hasBattery,
            onTargetChange: { value in
                if let limit { drag(limit.with(limit: Int((value * 100).rounded()))) } else { settings.setTarget(value) }
            },
            onFloorChange: { value in
                if let limit { drag(limit.with(resumeBelow: Int((value * 100).rounded()))) } else { settings.setFloor(value) }
            },
            onOpenWindow: openWindow
        )
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }

    /// Every step of a drag comes through here; only where it ends counts.
    private func drag(_ new: ChargeSettings?) {
        guard let new else { return }
        dragged = new
        sending?.cancel()
        sending = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            if ChargeDraft(new).startsDraining(from: monitor.snapshot.percent,
                                               registered: helper.charge?.registeredLimit) {
                propose(new)
            } else {
                await helper.setCharge(new)
            }
            if !Task.isCancelled { dragged = nil }
        }
    }
}

extension ChargeSettings {
    /// The same with another limit. The range keeps its width as far as it can.
    func with(limit new: Int) -> ChargeSettings? {
        let new = min(Self.limits.upperBound, max(Self.limits.lowerBound, new))
        let low = resumeBelow.map { max(Self.limits.lowerBound, new - (limit - $0)) }
        return ChargeSettings(limit: new, resumeBelow: low, heatLimit: heatLimit)
            ?? ChargeSettings(limit: new, heatLimit: heatLimit)
    }

    func with(resumeBelow new: Int) -> ChargeSettings? {
        ChargeSettings(limit: limit, resumeBelow: min(limit - Self.smallestRange, max(Self.limits.lowerBound, new)),
                       heatLimit: heatLimit)
    }
}

extension HelperModel {
    /// Whether macOS has been told to stop charging somewhere.
    var limitsCharge: Bool { isReady && (charge?.settings?.limit ?? 100) < 100 }
}

/// Wraps the window's pages in the same way.
struct WindowRoot: View {
    @ObservedObject var monitor: PowerMonitor
    @ObservedObject var helper: HelperModel
    @ObservedObject var proposal: ChargeProposal
    let navigation: WindowNavigation
    @ObservedObject var settings = Settings.shared

    var body: some View {
        MainWindow(
            navigation: navigation, settings: settings, helper: helper,
            data: WindowData(monitor, hottest: monitor.panelHottest, fanRPM: monitor.panelFanRPM),
            onHistoryWindow: { monitor.historyWindow = $0 }
        ) {
            PageScaffold(title: "Battery") { _ in
                BatteryPage(helper: helper, snapshot: monitor.panelSnapshot, proposed: proposal.settings)
                    .id(proposal.count)
            }
        } fan: {
            PageScaffold(title: "Fan") { _ in
                FanPage(helper: helper, rpm: monitor.panelFanRPM, hottest: monitor.panelHottest,
                        limits: monitor.fanLimits, saved: $settings.fan)
            }
        } temperatures: {
            PageScaffold(title: "Temperatures") { _ in TemperaturePage(readings: monitor.panelTemperatures) }
        }
    }
}

/// Says so once when macOS starts recalibrating the battery, since the charge
/// then goes past the limit for no visible reason.
@MainActor
struct CalibrationNotice {
    private var askedAt: TimeInterval = 0
    private var wasCalibrating = false

    mutating func check(_ snapshot: PowerSnapshot, helper: HelperModel) {
        let isCalibrating = helper.charge?.activity == .calibrating
        if isCalibrating, !wasCalibrating {
            Notifier.post("macOS is recalibrating the battery",
                          "It charges to 100% now and then and ignores the limit until it is done.")
        }
        wasCalibrating = isCalibrating

        // Nothing else asks while the panel and the window are closed.
        let now = ProcessInfo.processInfo.systemUptime
        guard helper.limitsCharge, snapshot.externalConnected, now - askedAt >= 60,
              isCalibrating || snapshot.percent > Double(helper.charge?.settings?.limit ?? 100) + 1
        else { return }
        askedAt = now
        Task { await helper.refreshCharge() }
    }
}
