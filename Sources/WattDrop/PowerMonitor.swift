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

    /// Every temperature and the fan, only while something shows them.
    @Published private(set) var panelTemperatures: [TemperatureReading] = []
    @Published private(set) var panelHottest: Double?
    @Published private(set) var panelFanRPM: Double?
    @Published private(set) var fanLimits: FanLimits?
    /// Every fan, where there are two.
    @Published private(set) var panelFanSpeeds: [Double] = []
    /// What the battery went through. Published only while someone looks.
    @Published private(set) var panelDiary = BatteryDiary()

    /// Measures what only root can. The monitor asks it when it is needed.
    private let helper: HelperModel

    /// The sections of the panel whose contents show while it is open.
    var panelSections: PanelSections {
        didSet { if panelSections != oldValue { viewersChanged() } }
    }
    /// What the page of the window that can be seen needs, in the same terms.
    /// Nil while there is none.
    var windowSections: PanelSections? {
        didSet { if windowSections != oldValue { viewersChanged() } }
    }
    private var isPanelOpen = false

    /// What the panel and the window need between them. Dropping a section stops
    /// the work behind it. With neither on screen it is what the panel will want
    /// next, which is what a baseline is kept for.
    private var openSections: PanelSections {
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

    /// Whether someone is looking, at the panel or at the window.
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
    /// The same for the system's processes. Nil without the helper.
    private var systemSmoothed: Double?

    /// Every reading goes in here, whether or not the chart is open.
    private let historyStore = HistoryStore()
    private var history: PowerHistory
    private var historyShownAt: TimeInterval = 0
    private let diaryStore = BatteryDiaryStore()
    private var diary: BatteryDiary
    private var batterySession: BatterySessionTracker
    private static let sessionKey = "batterySession"
    /// Charging power, averaged like the load. Nil while not charging.
    private var chargeAverage: LoadAverager?

    private var timer: Timer?
    /// Enumerating every process is far heavier than reading three sensors, so
    /// it runs on its own slower cadence, and only while something shows it.
    private var appTimer: Timer?
    private var awakeTimer: Timer?
    private var sensorTimer: Timer?
    private var helperTimer: Timer?
    private let temperatures = TemperatureSampler()
    /// The fan is read here, not by the helper, so that it shows without one.
    private var fanReader: SMCReader?
    private var powerSource: CFRunLoopSource?

    /// Seconds that do not jump when the wall clock is corrected.
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private var plan: MonitoringPlan {
        MonitoringPlan(panelVisible: isPanelVisible, showsWatts: showsWattsInMenuBar,
                       displayAsleep: isDisplayAsleep, open: openSections)
    }

    init(helper: HelperModel, panelSections: PanelSections = [], historyWindow: PowerHistory.Window = .oneHour) {
        self.helper = helper
        history = historyStore.load()
        diary = diaryStore.load()
        batterySession = BatterySessionTracker(saved: UserDefaults.standard.data(forKey: Self.sessionKey)
            .flatMap { try? JSONDecoder().decode(BatterySession.self, from: $0) })
        self.panelSections = panelSections
        openSections = panelSections
        self.historyWindow = historyWindow
        if plan.keepsProcessBaseline { rebaselineApps() }
        refresh()
        reschedule()
        observePowerSource()
        observeSleep()
        if !diary.hasImported { importDiary() }
    }

    /// macOS remembers about a week of levels, which is better than a first
    /// chart with nothing on it. What came in meanwhile is read again anyway.
    private func importDiary() {
        Task { [weak self] in
            let readings = await Task.detached(priority: .utility) { PowerLog.read() }.value
            guard let self, !self.diary.hasImported else { return }
            var diary = BatteryDiary()
            for reading in readings { diary.add(reading) }
            diary.hasImported = true
            self.diary = diary
            self.noteBattery()
            self.diaryStore.saveNow(self.diary)
        }
    }

    private func noteBattery() {
        diary.add(.init(date: Date(), percent: snapshot.percent.rounded(), isPluggedIn: snapshot.externalConnected,
                        cycles: snapshot.cycleCount, health: snapshot.health))
        diaryStore.saveIfDue(diary)
        // Its own clock moves with every reading; the charts do not.
        if isPanelVisible, panelDiary.days != diary.days || panelDiary.charges != diary.charges
            || panelDiary.lastCompletion != diary.lastCompletion { panelDiary = diary }
    }

    deinit {
        timer?.invalidate()
        appTimer?.invalidate()
        awakeTimer?.invalidate()
        sensorTimer?.invalidate()
        helperTimer?.invalidate()
        if let powerSource { CFRunLoopSourceInvalidate(powerSource) }
    }

    // MARK: - panel

    func panelWillOpen() {
        isPanelOpen = true
        viewersChanged()
    }

    func panelDidClose() {
        isPanelOpen = false
        viewersChanged()
    }

    private func viewersChanged() {
        let isWatched = isPanelOpen || windowSections != nil
        let needed = isWatched
            ? (isPanelOpen ? panelSections : []).union(windowSections ?? []) : panelSections
        // In this order nothing is measured for a viewer who has gone, and the
        // first look already includes everything it needs.
        if !isWatched { stopShowing() }
        openSections = needed
        if isWatched { startShowing() }
    }

    /// Catches the views up before they appear.
    ///
    /// The held values are stale by now, and gliding out of them would make the
    /// panel lurch from an old reading to the current one every time it opens,
    /// so this publish is instant and only later ones animate.
    private func startShowing() {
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
        if plan.sensors != nil { refreshSensors() }
        askHelper()
        reschedule()
        lookAgainSoonIfEmpty()
    }

    /// Right after a baseline there is nothing to measure yet, so look again
    /// shortly rather than after a full interval.
    private func lookAgainSoonIfEmpty() {
        if plan.processes != nil, panelRows.isEmpty { appTimer?.fireDate = Date(timeIntervalSinceNow: 1.1) }
    }

    private func stopShowing() {
        guard isPanelVisible else { return }
        isPanelVisible = false
        appSmoothed.removeAll()
        panelHistory = nil
        panelSession = nil
        panelAwake = []
        closeHardware()
        closeSensors()
        helper.forgetPower()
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
        if plan.sensors == nil {
            closeSensors()
        } else if old.isDisjoint(with: [.temperatures, .fan]) {
            refreshSensors()
        }
        if plan.processes == nil { helper.forgetPower() }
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
        diaryStore.saveNow(diary)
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
        if sensorTimer?.timeInterval != plan.sensors {
            sensorTimer?.invalidate()
            sensorTimer = plan.sensors.map { repeating(every: $0) { $0.refreshSensors() } }
        }
        if helperTimer?.timeInterval != plan.helper {
            helperTimer?.invalidate()
            helperTimer = plan.helper.map { repeating(every: $0) { $0.askHelper() } }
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
            $0.temperatures.reconnect()
            $0.fanReader = nil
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
    ///
    /// The helper's report is asked for alongside and used at the next pass:
    /// it averages over the same few seconds, and waiting for it would hold up
    /// the figures that do not need it.
    private func refreshProcesses() {
        if helper.isReady { Task { await helper.refreshPower() } }
        let measured = energy.sample(appNames: RunningApps.names())
        if !measured.isEmpty {
            baselineAt = now
            if openSections.contains(.apps) { publishApps(measured) }
        }
        if plan.readsHardware { refreshHardware() }
    }

    private func refreshHardware() {
        hardware.start()
        let breakdown = hardware.sample(
            macLoad: snapshot.macLoad, processes: energy.cpuPower, report: helper.power)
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

        if let watts = helper.power?.systemProcesses?.watts {
            systemSmoothed = systemSmoothed.map { $0 + (watts - $0) * 0.4 } ?? watts
        } else {
            systemSmoothed = nil
        }
        let list = DrawRows(apps: smoothedRows, limit: Ref.appRowCount,
                            systemProcesses: systemSmoothed, macLoad: snapshot.macLoad)
        let out = DrawRow.rows(list) { RunningApps.icon(for: $0) }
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
        noteBattery()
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

    // MARK: - temperatures, fan and helper

    /// Reading a hundred and more sensors takes long enough to be seen in an
    /// animation, so it happens elsewhere. It may finish after everyone left.
    private func refreshSensors() {
        if fanReader == nil { fanReader = SMCReader() }
        let rpm = fanReader?.double("F0Ac").flatMap { (0..<20_000).contains($0) ? $0 : nil }
        if panelFanRPM != rpm { panelFanRPM = rpm }
        let count = min(4, max(1, Int(fanReader?.double("FNum").flatMap { $0.isFinite ? $0 : nil } ?? 1)))
        let speeds = (0..<count).compactMap { fanReader?.double("F\($0)Ac") }.filter { (0..<20_000).contains($0) }
        if panelFanSpeeds != speeds { panelFanSpeeds = speeds }
        if fanLimits == nil, let low = fanReader?.double("F0Mn"), let high = fanReader?.double("F0Mx") {
            fanLimits = FanLimits(minimum: low, maximum: high)
        }
        temperatures.start()
        Task { [weak self, temperatures] in
            let readings = await temperatures.readings()
            guard let self, self.plan.sensors != nil else { return }
            if self.panelTemperatures != readings { self.panelTemperatures = readings }
            let hottest = TemperatureSummary(readings).hottestChip?.celsius
            if self.panelHottest != hottest { self.panelHottest = hottest }
        }
    }

    private func closeSensors() {
        temperatures.stop()
        fanReader = nil
        if !panelTemperatures.isEmpty { panelTemperatures = [] }
        panelHottest = nil
        panelFanRPM = nil
        panelFanSpeeds = []
    }

    private func askHelper() {
        guard helper.isReady else { return }
        Task {
            await helper.refreshFan()
            await helper.refreshCharge()
        }
    }

    private func publishHistory() {
        historyShownAt = now
        panelHistory = HistoryPage(history, window: historyWindow)
    }
}
