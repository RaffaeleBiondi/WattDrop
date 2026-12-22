import AppKit
import Combine
import Foundation
import IOKit.ps
import WattDropKit
import SwiftUI

/// Reads the sensors and hands out a smoothed snapshot.
///
/// Raw wattage readings jitter by a watt or so between samples. The diagram
/// shows two decimals, so an unfiltered feed makes the ribbons twitch
/// constantly; a light exponential filter keeps the numbers honest while the
/// geometry stays readable.
///
/// How often it reads follows what is on screen: see `SamplingCadence`.
@MainActor
final class PowerMonitor: ObservableObject {
    /// The latest reading, whether or not the panel is open.
    ///
    /// Deliberately not `@Published`: the panel observes this object, so
    /// publishing here would re-evaluate its whole view tree on every reading
    /// even with the popover closed. `onSnapshot` serves the menu-bar item.
    private(set) var snapshot = PowerSnapshot()

    /// Called after every reading.
    var onSnapshot: ((PowerSnapshot) -> Void)?

    // What the panel renders. Held still while the panel is closed: nothing is
    // published unless someone is looking at it.

    /// False on a machine with no battery, where the panel has nothing to draw.
    @Published private(set) var hasBattery = true
    @Published private(set) var panelSnapshot = PowerSnapshot()
    /// Per-app draw, heaviest first, with the system remainder appended.
    @Published private(set) var panelRows: [DrawRow] = []
    /// Runtime left at the averaged load, e.g. "2h 18m".
    @Published private(set) var panelRuntime: String?

    /// Time left to charge, while charging.
    @Published private(set) var panelCharge: ChargeText?
    /// The last stretch on battery, only while the history is on screen.
    @Published private(set) var panelSession: BatterySession.Summary?
    /// What keeps the Mac awake, only while that section is on screen.
    @Published private(set) var panelAwake: [AwakeRow] = []
    /// The chart, only while its section is on screen.
    @Published private(set) var panelHistory: HistoryPage?

    /// The components' share, only while that section is on screen.
    @Published private(set) var panelHardware: HardwareBreakdown?

    /// Which sections are open. Closing one stops the work behind it.
    var openSections: PanelSections = .apps {
        didSet { if openSections != oldValue { sectionsChanged(from: oldValue) } }
    }
    var historyWindow: PowerHistory.Window = .oneHour {
        didSet { if historyWindow != oldValue, plan.drawsHistory { publishHistory() } }
    }

    /// Whether the menu-bar item displays live watts, which need a faster feed
    /// than an icon does.
    var showsWattsInMenuBar = false {
        didSet { if showsWattsInMenuBar != oldValue { reschedule() } }
    }

    private var isPanelVisible = false
    private var isDisplayAsleep = false

    private let reader = PowerReader()
    private var sampleGuard = SampleGuard()
    private var smoother = PowerSmoother()
    /// What the guard falls back on. Nil after waking, when the last reading
    /// describes a machine that no longer exists.
    private var previous: PowerSnapshot?
    /// Runtime is quoted from an averaged load; an instantaneous reading swings
    /// the estimate between one hour and five.
    private var loadAverage = LoadAverager(window: 60)

    private let energy = AppEnergySampler()
    private let hardware = HardwareSampler()
    private var baselineAt: TimeInterval = 0
    /// Smoothed watts per pid. Raw per-sample values jitter enough to make rows
    /// trade places every few seconds, which is far more distracting than the
    /// small lag this introduces.
    private var appSmoothed: [Int32: Double] = [:]

    /// Every reading goes in here, whether or not the chart is open.
    private let historyStore = HistoryStore()
    private var history: PowerHistory
    private var historyShownAt: TimeInterval = 0
    private var batterySession: BatterySessionTracker
    private static let sessionKey = "batterySession"
    /// Charging power, averaged like the load. Nil while not charging.
    private var chargeAverage: LoadAverager?

    private var timer: Timer?
    /// Enumerating every process is far heavier than reading three sensors, so
    /// it runs on its own slower cadence, and only while something shows it.
    private var appTimer: Timer?
    private var awakeTimer: Timer?
    private var powerSource: CFRunLoopSource?

    /// Seconds that do not jump when the wall clock is corrected.
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private var plan: MonitoringPlan {
        MonitoringPlan(panelVisible: isPanelVisible, showsWatts: showsWattsInMenuBar,
                       displayAsleep: isDisplayAsleep, open: openSections)
    }

    init(openSections: PanelSections = .apps, historyWindow: PowerHistory.Window = .oneHour) {
        history = historyStore.load()
        batterySession = BatterySessionTracker(saved: UserDefaults.standard.data(forKey: Self.sessionKey)
            .flatMap { try? JSONDecoder().decode(BatterySession.self, from: $0) })
        self.openSections = openSections
        self.historyWindow = historyWindow
        if plan.keepsProcessBaseline { rebaselineApps() }
        refresh()
        reschedule()
        observePowerSource()
        observeSleep()
    }

    deinit {
        timer?.invalidate()
        appTimer?.invalidate()
        awakeTimer?.invalidate()
        if let powerSource { CFRunLoopSourceInvalidate(powerSource) }
    }

    // MARK: - panel

    /// Catches the panel up before it appears.
    ///
    /// The held values are stale by now, and gliding out of them would make the
    /// panel lurch from an old reading to the current one every time it opens,
    /// so this publish is instant and only later ones animate.
    func panelWillOpen() {
        guard !isPanelVisible else { return }
        isPanelVisible = true
        isDisplayAsleep = false     // someone is evidently looking at it
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            refresh()
            if plan.processes != nil { refreshProcesses() }
            if plan.drawsHistory { publishHistory() }
            if plan.awake != nil { refreshAwake() }
        }
        reschedule()
        lookAgainSoonIfEmpty()
    }

    /// Right after a baseline there is nothing to measure yet, so look again
    /// shortly rather than after a full interval.
    private func lookAgainSoonIfEmpty() {
        if plan.processes != nil, panelRows.isEmpty { appTimer?.fireDate = Date(timeIntervalSinceNow: 1.1) }
    }

    func panelDidClose() {
        guard isPanelVisible else { return }
        isPanelVisible = false
        appSmoothed.removeAll()
        panelHistory = nil
        panelSession = nil
        panelAwake = []
        closeHardware()
        reschedule()
    }

    private func closeHardware() {
        hardware.stop()
        panelHardware = nil
    }

    private func sectionsChanged(from old: PanelSections) {
        reschedule()
        if plan.drawsHistory {
            if panelHistory == nil { publishHistory() }
            publishSession()
        } else {
            panelHistory = nil
            panelSession = nil
        }
        if plan.awake == nil {
            if !panelAwake.isEmpty { panelAwake = [] }
        } else if !old.contains(.awake) {
            refreshAwake()
        }
        if !plan.readsHardware { closeHardware() }
        // Whatever was measured before a section closed is out of date.
        if !openSections.contains(.apps) {
            appSmoothed.removeAll()
            if !panelRows.isEmpty { panelRows = [] }
        }
        guard plan.processes != nil else { return }
        if old.isDisjoint(with: [.apps, .hardware]) { rebaselineApps() }
        if plan.readsHardware, panelHardware == nil { refreshHardware() }
        // A newly opened list has a second to wait for its first figures.
        if !openSections.subtracting(old).isDisjoint(with: [.apps, .hardware]) {
            appTimer?.fireDate = Date(timeIntervalSinceNow: 1.1)
        }
    }

    /// Writes out what the next launch should still know.
    func saveHistory() {
        historyStore.saveNow(history)
        saveSession()
    }

    private func saveSession() {
        UserDefaults.standard.set(
            batterySession.session.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.sessionKey)
    }

    // MARK: - scheduling

    private func reschedule() {
        let plan = plan
        if timer?.timeInterval != plan.flows {
            timer?.invalidate()
            timer = plan.flows.map { repeating(every: $0) { $0.refresh() } }
        }
        if appTimer?.timeInterval != plan.processes {
            appTimer?.invalidate()
            appTimer = plan.processes.map { repeating(every: $0) { $0.refreshProcesses() } }
        }
        if awakeTimer?.timeInterval != plan.awake {
            awakeTimer?.invalidate()
            awakeTimer = plan.awake.map { repeating(every: $0) { $0.refreshAwake() } }
        }
    }

    private func repeating(
        every interval: TimeInterval, _ action: @escaping @MainActor (PowerMonitor) -> Void
    ) -> Timer {
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
        t.tolerance = SamplingCadence.tolerance(for: interval, panelVisible: isPanelVisible)
        RunLoop.main.add(t, forMode: .common)
        return t
    }

    /// Cable and charge changes are announced by the system, so they show at
    /// once however slowly the sensors are being polled.
    private func observePowerSource() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.powerSourceChanged() }
        }, context)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        powerSource = source
    }

    private func powerSourceChanged() {
        let wasConnected = snapshot.externalConnected
        refresh()
        // The wattage sensors trail the cable by a second or so. Without a
        // second look a closed panel would keep the in-between figures until
        // the next slow tick.
        if snapshot.externalConnected != wasConnected, !isPanelVisible {
            timer?.fireDate = Date(timeIntervalSinceNow: 2)
        }
    }

    private func observeSleep() {
        let center = NSWorkspace.shared.notificationCenter
        func observe(_ name: Notification.Name, _ action: @escaping @MainActor (PowerMonitor) -> Void) {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            }
        }
        observe(NSWorkspace.screensDidSleepNotification) {
            $0.isDisplayAsleep = true
            $0.history.interrupt()
            $0.reschedule()
        }
        observe(NSWorkspace.screensDidWakeNotification) {
            $0.isDisplayAsleep = false
            $0.resume()
        }
        observe(NSWorkspace.willSleepNotification) {
            $0.history.interrupt()
            $0.saveHistory()
        }
        // Waking is the one moment everything is guaranteed stale: the SMC
        // connection may be dead, the readings are minutes old, and the load
        // average describes a machine that was asleep.
        observe(NSWorkspace.didWakeNotification) {
            $0.reader.handleWake()
            $0.hardware.stop()      // reopened by the next pass
            $0.resume()
        }
    }

    /// Starts afresh after a pause, forgetting everything measured before it.
    private func resume() {
        previous = nil          // do not glide out of a stale reading
        sampleGuard.reset()
        smoother.reset()
        loadAverage = LoadAverager(window: 60)
        chargeAverage = nil
        history.interrupt()
        if plan.processes != nil || plan.keepsProcessBaseline { rebaselineApps() }
        refresh()
        reschedule()
    }

    // MARK: - reading

    private func rebaselineApps() {
        energy.rebaseline()
        baselineAt = now
        appSmoothed.removeAll()
        // Rows from an earlier opening must not greet the next one.
        if !isPanelVisible, !panelRows.isEmpty { panelRows = [] }
    }

    /// One pass over the process table serves both sections that need it.
    private func refreshProcesses() {
        let measured = energy.sample(appNames: RunningApps.names())
        if !measured.isEmpty {
            baselineAt = now
            if openSections.contains(.apps) { publishApps(measured) }
        }
        if plan.readsHardware { refreshHardware() }
    }

    private func refreshHardware() {
        hardware.start()
        let breakdown = hardware.sample(macLoad: snapshot.macLoad, processes: energy.cpuPower)
        if panelHardware != breakdown { panelHardware = breakdown }
    }

    /// Rebuilds the per-app rows: the heaviest applications, then everything
    /// the kernel does not attribute to one - display, GPU, background daemons
    /// and the idle floor - so the column accounts for the Mac's own figure in
    /// the diagram. Devices on the ports have cards of their own there.
    private func publishApps(_ measured: [AppPower]) {
        var seen = Set<Int32>()
        var smoothedRows: [AppPower] = []
        for app in measured {
            seen.insert(app.pid)
            let previous = appSmoothed[app.pid] ?? app.watts
            let value = previous + (app.watts - previous) * 0.4
            appSmoothed[app.pid] = value
            smoothedRows.append(AppPower(pid: app.pid, name: app.name, watts: value))
        }
        appSmoothed = appSmoothed.filter { seen.contains($0.key) }
        smoothedRows.sort { ($0.watts, $1.name) > ($1.watts, $0.name) }

        // Below this a row says nothing useful and just looks broken.
        let top = Array(smoothedRows.filter { $0.watts >= 0.05 }.prefix(Ref.appRowCount))
        var out = top.map {
            DrawRow(id: $0.pid, name: $0.name, watts: $0.watts,
                    icon: RunningApps.icon(for: $0.pid), isSystem: false)
        }
        let attributed = smoothedRows.reduce(0) { $0 + $1.watts }
        let remainder = max(0, snapshot.macLoad - attributed)
        out.append(DrawRow(id: -1, name: "System & display", watts: remainder,
                           icon: nil, isSystem: true))
        if panelRows != out { panelRows = out }
    }

    private func refresh() {
        guard let raw = reader.read() else {
            if hasBattery { hasBattery = false }
            return
        }
        if !hasBattery { hasBattery = true }

        let time = now
        let plausible = sampleGuard.reconcile(raw, previous: previous)
        snapshot = smoother.smooth(plausible, at: time)
        previous = snapshot
        loadAverage.add(snapshot.systemLoad, at: time)
        history.add(snapshot)
        historyStore.saveIfDue(history)
        if batterySession.add(snapshot, at: Date()) { saveSession() }
        if snapshot.isCharging {
            if chargeAverage == nil { chargeAverage = LoadAverager(window: 60) }
            chargeAverage?.add(snapshot.batteryInput, at: time)
        } else {
            chargeAverage = nil
        }

        if isPanelVisible {
            publishToPanel()
        } else if plan.keepsProcessBaseline, time - baselineAt >= SamplingCadence.baselineInterval {
            rebaselineApps()
        }
        onSnapshot?(snapshot)
    }

    private func publishToPanel() {
        let runtime = RuntimeEstimate.format(RuntimeEstimate.seconds(
            remainingWh: snapshot.remainingWh,
            load: loadAverage.average ?? snapshot.systemLoad
        ))
        let charge = chargeAverage?.average.flatMap {
            ChargeText(ChargeEstimate(percent: snapshot.percent, fullWh: snapshot.fullWh, watts: $0))
        }
        // Nearly all an open panel costs is redrawing it sixty times a second or
        // more while something glides. A change nobody could see is not worth it.
        var transaction = Transaction()
        transaction.disablesAnimations = !Motion.isVisible(from: panelSnapshot, to: snapshot)
        withTransaction(transaction) {
            if panelSnapshot != snapshot { panelSnapshot = snapshot }
            if panelRuntime != runtime { panelRuntime = runtime }
            if panelCharge != charge { panelCharge = charge }
            if plan.drawsHistory { publishSession() }
        }
        // The chart gains a point once per bucket; redrawing it any sooner
        // would show the same picture.
        if plan.drawsHistory, now - historyShownAt >= historyWindow.bucketWidth { publishHistory() }
    }

    private func publishSession() {
        let summary = batterySession.session?.summary(at: Date())
        // The figures are shown to the minute and the tenth; a new second alone
        // is no reason to draw them again.
        if let summary, let shown = panelSession, summary.isOver == shown.isOver,
           summary.usedWh == shown.usedWh, abs(summary.seconds - shown.seconds) < 20 { return }
        if panelSession != summary { panelSession = summary }
    }

    private func refreshAwake() {
        let rows = AwakeHolders.read(appNames: RunningApps.names()).map { holder in
            AwakeRow(holder: holder,
                     duration: holder.since.flatMap { RuntimeEstimate.format(max(1, -$0.timeIntervalSinceNow)) },
                     icon: RunningApps.icon(for: holder.pid))
        }
        if panelAwake != rows { panelAwake = rows }
    }

    private func publishHistory() {
        historyShownAt = now
        panelHistory = HistoryPage(history, window: historyWindow)
    }
}
