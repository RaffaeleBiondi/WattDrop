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
    @ObservedObject var stayAwake: StayAwakeModel
    let openWindow: (WindowPage?) -> Void
    /// For a limit below the present charge, which drains the battery and
    /// deserves a word first.
    let propose: (ChargeSettings) -> Void
    @ObservedObject var settings = Settings.shared

    /// Set once the panel has been measured.
    @State private var height: CGFloat = 0
    @State private var stage = Stage.closed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        .environment(\.stage, stage)
        .onChange(of: stayAwake.isPanelOpen, initial: true) { _, isOpen in
            stage = isOpen ? .open(Date()) : .closed
        }
    }

    /// Where the handle stands: at the limit chosen here, or at macOS's own.
    private var limit: Int? {
        guard helper.isReady, let charge = helper.charge else { return nil }
        return dragged?.limit ?? charge.limit
    }

    /// What dragging starts from. Without a limit yet it turns one on, as it was
    /// last or with the standard range.
    private var draggable: ChargeSettings {
        var draft = ChargeDraft(helper.charge?.settings, last: BatteryPage.last)
        draft.isLimited = true
        return dragged ?? draft.settings
    }

    /// Full speed and Apple's control, which are all the panel offers.
    private func setFan(atFullSpeed on: Bool) {
        guard let limits = helper.fan?.limits else { return }
        let next = settings.fan.atFullSpeed(on, for: limits)
        settings.fan = next
        guard let command = next.command(for: limits) else { return }
        Task { await helper.setFan(command) }
    }

    private var panel: some View {
        let s = Scale(panelWidth: Settings.panelWidth)
        return PanelView(
            snapshot: monitor.panelSnapshot,
            limit: limit.map { Double($0) / 100 },
            floor: limit == nil ? nil : (dragged ?? helper.charge?.settings)?.resumeBelow.map { Double($0) / 100 },
            panelWidth: Settings.panelWidth,
            rows: monitor.panelRows,
            runtimeText: monitor.panelRuntime,
            charge: monitor.panelCharge,
            session: monitor.panelSession,
            awake: monitor.panelAwake,
            sections: PanelLayout.cleaned(settings.panelSections),
            open: settings.openSections,
            onToggle: { section in
                withAnimation(reduceMotion ? nil : Bounce.section) {
                    settings.openSections.formSymmetricDifference(section)
                }
            },
            history: monitor.panelHistory,
            hardware: monitor.panelHardware,
            hottest: monitor.panelHottest,
            fanRPM: monitor.panelFanRPM,
            temperatures: monitor.panelTemperatures.isEmpty ? nil
                : AnyView(TemperatureRows(readings: monitor.panelTemperatures, s: s)),
            fan: monitor.panelFanRPM == nil ? nil
                : AnyView(FanRow(rpm: monitor.panelFanRPM, speeds: monitor.panelFanSpeeds, hottest: monitor.panelHottest, status: helper.fan, s: s,
                                 onChoose: helper.isReady ? { setFan(atFullSpeed: $0) } : nil)),
            stayAwake: AnyView(StayAwakeRow(model: stayAwake, s: s, isLive: stayAwake.isPanelOpen,
                                            hasHelper: helper.isReady,
                                            onOpenPage: { openWindow(.stayAwake) })),
            stayAwakeNote: StayAwakeText.note(stayAwake.state.hold),
            historyWindow: Binding(get: { settings.historyWindow }, set: {
                settings.historyWindow = $0
                monitor.historyWindow = $0
            }),
            hiddenSeries: $settings.hiddenSeries,
            hasBattery: monitor.hasBattery,
            onLimitChange: { drag(draggable.with(limit: Int(($0 * 100).rounded()))) },
            onFloorChange: { drag(draggable.with(resumeBelow: Int(($0 * 100).rounded()))) },
            onOpenWindow: { openWindow(nil) }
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
            if ChargeDraft(new).startsDraining(from: monitor.snapshot.percent, status: helper.charge) {
                propose(new)
            } else {
                await helper.setCharge(new)
                if helper.charge?.settings == new { BatteryPage.last = new }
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
    /// Whether WattDrop has told macOS to stop charging somewhere.
    var limitsCharge: Bool { isReady && charge?.settings != nil && (charge?.limit ?? 100) < 100 }
}

/// Wraps the window's pages in the same way.
struct WindowRoot: View {
    @ObservedObject var monitor: PowerMonitor
    @ObservedObject var helper: HelperModel
    @ObservedObject var proposal: ChargeProposal
    @ObservedObject var stayAwake: StayAwakeModel
    let navigation: WindowNavigation
    @ObservedObject var settings = Settings.shared

    var body: some View {
        MainWindow(
            navigation: navigation, settings: settings, helper: helper,
            data: WindowData(monitor, hottest: monitor.panelHottest, fanRPM: monitor.panelFanRPM,
                             stayAwake: stayAwake),
            onHistoryWindow: { monitor.historyWindow = $0 }
        ) {
            PageScaffold(title: "Battery") { _ in
                BatteryPage(helper: helper, snapshot: monitor.panelSnapshot, diary: monitor.panelDiary,
                            proposed: proposal.settings)
                    .id(proposal.count)
            }
        } fan: {
            PageScaffold(title: "Fan") { _ in
                FanPage(helper: helper, rpm: monitor.panelFanRPM, speeds: monitor.panelFanSpeeds, hottest: monitor.panelHottest,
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
              isCalibrating || snapshot.percent > Double(helper.charge?.limit ?? 100) + 1
        else { return }
        askedAt = now
        Task { await helper.refreshCharge() }
    }
}
