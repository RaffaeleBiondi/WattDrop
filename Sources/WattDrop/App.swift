import AppKit
import Combine
import WattDropKit
import SwiftUI

@main
enum WattDropMain {
    static func main() {
        let args = CommandLine.arguments
        if MainActor.assumeIsolated({ HardwarePreview.runIfRequested(args) }) { return }

        // QA path: render the panel offscreen and exit, so the layout can be
        // diffed against the reference without a display session.
        if let i = args.firstIndex(of: "--render"), i + 1 < args.count {
            MainActor.assumeIsolated {
                Renderer.run(path: args[i + 1], args: args)
            }
            return
        }
        if args.contains("--ports") { PortsProbe.run(); return }
        if MainActor.assumeIsolated({ WindowPreview.runIfRequested(args) }) { return }
        if MainActor.assumeIsolated({ FanPreview.runIfRequested(args) }) { return }
        if MainActor.assumeIsolated({ HistoryPreview.run(args) }) { return }
        if args.contains("--smc") {
            guard let smc = SMCReader() else { print("no AppleSMC"); return }
            print("  PDTR(W)   B0AC(mA)  B0AV(mV)   battery(W)   derived load(W)")
            for _ in 0..<10 {
                let d = smc.double("PDTR") ?? .nan
                let a = smc.double("B0AC") ?? .nan
                let v = smc.double("B0AV") ?? .nan
                let b = v / 1000 * a / 1000
                print(String(format: "  %7.3f  %9.0f  %8.0f  %11.3f  %15.3f", d, a, v, b, d - b))
                Thread.sleep(forTimeInterval: 0.9)
            }
            return
        }
        if let i = args.firstIndex(of: "--animtest"), i + 1 < args.count {
            let dir = args[i + 1]
            let app = NSApplication.shared
            let d = AnimTestDelegate(dir: dir)
            app.delegate = d
            app.setActivationPolicy(.accessory)
            app.run()
            return
        }
        if let i = args.firstIndex(of: "--render-menubar"), i + 1 < args.count {
            let dir = args[i + 1]
            let app = NSApplication.shared
            let d = MenuBarShotDelegate(dir: dir)
            app.delegate = d
            app.setActivationPolicy(.accessory)
            app.run()
            return
        }
        if args.contains("--diagnose") {
            let app = NSApplication.shared
            let d = DiagnoseDelegate()
            app.delegate = d
            app.setActivationPolicy(.accessory)
            app.run()
            return
        }
        if args.contains("--sensorrate") {
            guard let smc = SMCReader() else { print("no SMC"); return }
            var last: Double = -1
            var changes: [TimeInterval] = []
            var lastChange = Date()
            let start = Date()
            while Date().timeIntervalSince(start) < 6 {
                if let v = smc.double("PDTR"), v != last {
                    if last >= 0 { changes.append(Date().timeIntervalSince(lastChange)) }
                    lastChange = Date()
                    last = v
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
            let avg = changes.isEmpty ? 0 : changes.reduce(0, +) / Double(changes.count)
            print(String(format: "PDTR changed %d times in 6 s", changes.count))
            print(String(format: "mean interval between changes: %.0f ms (%.1f Hz)", avg * 1000, 1 / avg))
            print(String(format: "min %.0f ms   max %.0f ms",
                         (changes.min() ?? 0) * 1000, (changes.max() ?? 0) * 1000))
            return
        }
        if args.contains("--stability") {
            let reader = PowerReader()
            var anomalies = 0
            for i in 0..<60 {
                let smc = reader.readSMC()
                let src = PowerReader.readPowerSources()
                guard let snap = reader.read() else { continue }
                let bad = (snap.externalConnected && snap.adapterPower <= 0.01)
                    || (!snap.externalConnected && snap.adapterPower > 0.01)
                    || smc == nil
                if bad {
                    anomalies += 1
                    print(String(format: "  [%02d] ANOMALY ext=%@ adapter=%.2f load=%.2f smc=%@ src=%@",
                                 i, snap.externalConnected ? "Y" : "N", snap.adapterPower, snap.systemLoad,
                                 smc == nil ? "nil" : "ok",
                                 src == nil ? "nil" : (src!.externalConnected ? "AC" : "batt")))
                }
                Thread.sleep(forTimeInterval: 0.25)
            }
            print("anomalies in 60 samples: \(anomalies)")
            return
        }
        if args.contains("--apps") {
            MainActor.assumeIsolated { Renderer.apps() }
            return
        }
        if args.contains("--probe") {
            MainActor.assumeIsolated { Renderer.probe() }
            return
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // Menu-bar only: no Dock tile, no main menu, until the window opens.
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

// MARK: - Status item + popover

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private let helper: HelperModel
    private let monitor: PowerMonitor
    private let proposal = ChargeProposal()
    private let stayAwake = StayAwakeModel(holder: SleepAssertion(), defaults: .standard)
    private lazy var stayAwakeMenu = StayAwakeMenu(model: stayAwake)
    private lazy var sleepDebt = SleepDebt(
        isSleepDisabled: MacLid.isSleepDisabled,
        owesSleep: { [stayAwake] in stayAwake.state.owesSleep },
        release: { [helper] in await helper.setLid(false) },
        sleepNow: { PowerCommand.sleep.run() })
    private lazy var panelSight = PanelSight(isVisible: { [weak self] in self?.isPanelVisible ?? false }) { [weak self] isSeen in
        self?.stayAwake.isPanelOpen = isSeen
        if isSeen { self?.monitor.panelWillOpen() } else { self?.monitor.panelDidClose() }
    }
    private var window: WindowController!
    private var subscriptions = Set<AnyCancellable>()
    private var watch = CalibrationNotice()
    private let anchor = AnchorWindow()
    private var shownLabel: StatusLabel?
    private var appearanceObserver: NSKeyValueObservation?

    override init() {
        helper = HelperModel(connection: HelperClient())
        let settings = Settings.shared
        monitor = PowerMonitor(
            helper: helper,
            panelSections: PanelLayout.visible(settings.panelSections, open: settings.openSections),
            historyWindow: settings.historyWindow)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
        }

        popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        // The panel is as tall as what it shows, and the popover follows it as
        // devices come and go.
        let panel = NSHostingController(rootView: PanelRoot(
            monitor: monitor, helper: helper, stayAwake: stayAwake,
            openWindow: { [weak self] page in self?.openWindow(on: page) },
            propose: { [weak self] settings in
                self?.proposal.make(settings)
                self?.openWindow(on: .battery)
            }))
        panel.sizingOptions = .preferredContentSize
        popover.contentViewController = panel
        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification).sink { [weak self] note in
            guard let self, let changed = note.object as? NSWindow, changed === panelWindow else { return }
            panelSight.look()
        }.store(in: &subscriptions)
        appearanceObserver = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.applyTheme() }
        }

        _ = HelperInstaller.expected    // see there
        window = WindowController { [monitor, helper, proposal, stayAwake] navigation in
            WindowRoot(monitor: monitor, helper: helper, proposal: proposal, stayAwake: stayAwake,
                       navigation: navigation)
        }
        window.onVisiblePage = { [weak self] page in self?.windowShows(page) }

        followSettings()
        monitor.onSnapshot = { [weak self] snapshot in
            guard let self else { return }
            self.stayAwake.powerChanged(snapshot)
            self.updateStatusLabel()
            self.watch.check(snapshot, helper: self.helper)
        }
        if monitor.hasBattery { stayAwake.powerChanged(monitor.snapshot) }
        stayAwake.follow()
        stayAwake.onEnding = { ending in
            guard ending == .batteryIsLow else { return }
            Notifier.post("The Mac can sleep again", "The battery is low, so WattDrop stopped keeping it awake.")
        }
        stayAwake.onShut = { PowerCommand.displayOff.run() }
        helper.onLidHeld = { [sleepDebt] in sleepDebt.held() }
        // The lid was opened, another display is there, or the Mac stays awake again.
        stayAwake.$state.map(\.owesSleep).removeDuplicates().sink { [sleepDebt] owesSleep in
            if !owesSleep { sleepDebt.drop() }
        }.store(in: &subscriptions)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.publisher(for: NSWorkspace.willSleepNotification)
            .merge(with: workspace.publisher(for: NSWorkspace.didWakeNotification))
            .sink { [sleepDebt] _ in sleepDebt.drop() }.store(in: &subscriptions)
        // Also when the helper has only just been installed.
        stayAwake.$state.map(\.keepsLidAwake).combineLatest(helper.$state.map { $0 == .ready })
            .removeDuplicates { $0 == $1 }.receive(on: DispatchQueue.main).sink { [weak self] wanted, isReady in
                self?.setLid(wanted, isReady: isReady)
            }.store(in: &subscriptions)
        // Published values arrive before they are stored.
        stayAwake.$state.map(\.hold).removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in
            self?.updateStatusLabel()
        }.store(in: &subscriptions)
        // The helper forgets the fan's setting whenever the app goes, so it is
        // asked again each time one appears.
        helper.$fan.map { $0?.limits }.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] limits in
            if let limits { self?.restoreFan(limits) }
        }.store(in: &subscriptions)
        helper.$charge.map { $0?.settings != nil }.removeDuplicates().sink { isLimited in
            if isLimited { Settings.shared.requestNotificationsOnce() }
        }.store(in: &subscriptions)
        Task { await helper.checkAfterLaunch() }

        // A full menu bar can leave the status item unreachable, so there is
        // always a keyboard way in.
        Hotkey.shared.register { [weak self] in self?.toggleFromHotkey() }

        // Goes with either of the two below, to see a session running.
        if let i = CommandLine.arguments.firstIndex(of: "--awake"), i + 1 < CommandLine.arguments.count,
           let minutes = Double(CommandLine.arguments[i + 1]) {
            stayAwake.start(until: Date(timeIntervalSinceNow: minutes * 60))
        }
        // Only from here on, so that the session above, which is a test, asks nothing.
        stayAwake.onNoticeAhead = { Settings.shared.requestNotificationsOnce() }

        // --selftest exercises the real popover: SwiftUI only builds a hosting
        // controller's view when it is actually shown, so an offscreen render
        // would not catch a failure on this path.
        if let i = CommandLine.arguments.firstIndex(of: "--filmstrip"),
           i + 1 < CommandLine.arguments.count {
            let dir = CommandLine.arguments[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, let button = self.statusItem.button else { exit(1) }
                self.togglePopover(button)
                var frame = 0
                Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { t in
                    MainActor.assumeIsolated {
                        guard let view = self.popover.contentViewController?.view else { return }
                        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                            view.cacheDisplay(in: view.bounds, to: rep)
                            if let png = rep.representation(using: .png, properties: [:]) {
                                try? png.write(to: URL(fileURLWithPath: "\(dir)/f\(String(format: "%02d", frame)).png"))
                            }
                        }
                        frame += 1
                        if frame >= 20 { t.invalidate(); exit(0) }
                    }
                }
            }
            return
        }
        if CommandLine.arguments.contains("--selftest") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, self.statusItem.button != nil else { exit(1) }
                print("status item reachable: \(self.statusItemIsReachable)")
                print("hotkey registered:     \(Hotkey.shared.isRegistered)  (option-command-P)")
                self.toggleFromHotkey()
                DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) {
                    let shown = self.popover.isShown
                    guard let view = self.popover.contentViewController?.view else { exit(2) }
                    let size = view.frame.size
                    // Draw the live view into a bitmap. SwiftUI renders into
                    // layers rather than AppKit subviews, so capturing real
                    // pixels is the only honest proof that it drew anything.
                    var painted = false
                    if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: rep)
                        painted = Self.hasContent(rep)
                        if let args = CommandLine.arguments.firstIndex(of: "--selftest"),
                           args + 1 < CommandLine.arguments.count,
                           let png = rep.representation(using: .png, properties: [:]) {
                            try? png.write(to: URL(fileURLWithPath: CommandLine.arguments[args + 1]))
                        }
                    }
                    print("popover shown: \(shown)  size \(Int(size.width))x\(Int(size.height))")
                    print("live view drew pixels: \(painted)")
                    print("snapshot:      \(String(format: "%.2f W in, %.2f W load", self.monitor.snapshot.adapterPower, self.monitor.snapshot.systemLoad))")
                    exit(shown && painted ? 0 : 2)
                }
            }
        }
    }

    private func setLid(_ staysAwake: Bool, isReady: Bool) {
        guard staysAwake else { return sleepDebt.settle() }
        sleepDebt.hold()
        if isReady { Task { await helper.setLid(true) } }
    }

    /// The helper would give the fan back by itself a few seconds after the app
    /// is gone. Asking is quicker, but quitting must not hang on the answer.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard helper.holdsFan || helper.asksForLid else { return .terminateNow }
        var hasReplied = false
        func reply() {
            guard !hasReplied else { return }
            hasReplied = true
            sender.reply(toApplicationShouldTerminate: true)
        }
        Task {
            if helper.asksForLid { await helper.setLid(false) }
            if helper.holdsFan { await helper.setFan(.automatic) }
            reply()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { reply() }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.saveHistory()
    }

    // MARK: - window and settings

    private func openWindow(on page: WindowPage? = nil) {
        if popover.isShown { popover.performClose(nil) }
        window.show(page: page)
    }

    private func windowShows(_ page: WindowPage?) {
        let settings = Settings.shared
        stayAwake.isPageVisible = page == .stayAwake
        if page.map({ $0 != .battery }) ?? !window.isOpen { proposal.drop() }
        monitor.windowSections = page.map {
            $0.measures(chosen: settings.panelSections, open: settings.openSections)
        }
        // It may have been installed or removed since the last look.
        if page != nil, !helper.isReady { Task { await helper.check() } }
    }

    /// The window changes the settings; what depends on them follows here.
    /// Published values arrive before they are stored, hence the detour through
    /// the run loop.
    private func followSettings() {
        let settings = Settings.shared
        settings.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            self?.settingsChanged()
        }.store(in: &subscriptions)
        settingsChanged()
    }

    private func settingsChanged() {
        let settings = Settings.shared
        monitor.showsWattsInMenuBar = settings.menuBarStyle == .iconAndWatts
        monitor.panelSections = PanelLayout.visible(settings.panelSections, open: settings.openSections)
        if window.visiblePage == .menuBar { windowShows(.menuBar) }
        applyTheme()
        updateStatusLabel()
    }

    private func restoreFan(_ limits: FanLimits) {
        guard helper.isReady, !helper.holdsFan,
              let command = Settings.shared.fan.command(for: limits), command != .automatic else { return }
        Task { await helper.setFan(command) }
    }

    /// True when the bitmap contains more than one distinct colour, i.e. the
    /// view actually drew rather than handing back a blank buffer.
    static func hasContent(_ rep: NSBitmapImageRep) -> Bool {
        var seen = Set<UInt32>()
        let stepX = max(1, rep.pixelsWide / 40), stepY = max(1, rep.pixelsHigh / 40)
        for y in stride(from: 0, to: rep.pixelsHigh, by: stepY) {
            for x in stride(from: 0, to: rep.pixelsWide, by: stepX) {
                guard let c = rep.colorAt(x: x, y: y) else { continue }
                let key = UInt32(c.redComponent * 255) << 16
                    | UInt32(c.greenComponent * 255) << 8
                    | UInt32(c.blueComponent * 255)
                seen.insert(key)
                if seen.count > 6 { return true }
            }
        }
        return false
    }

    /// Everything the menu-bar item displays.
    private struct StatusLabel: Equatable {
        var icon: StatusIcon
        var isAwake: Bool
        var title: String
        var toolTip: String
    }

    /// Touches the button only where something changed. Assigning an image or a
    /// title makes AppKit redraw the item and ship a new picture of it to the
    /// menu bar, even when it is identical to the one already there.
    private func updateStatusLabel() {
        guard let button = statusItem.button else { return }
        let s = monitor.snapshot
        let label = StatusLabel(
            icon: Settings.shared.showsBatteryIcon ? .battery(for: s) : .drop(pluggedIn: s.externalConnected),
            isAwake: stayAwake.isOn,
            title: Settings.shared.menuBarStyle.text(for: s), toolTip: tooltip(for: s))
        guard label != shownLabel else { return }

        if label.icon != shownLabel?.icon || label.isAwake != shownLabel?.isAwake {
            button.image = label.isAwake ? label.icon.awakeImage : label.icon.image
        }
        if label.title != shownLabel?.title { button.title = label.title }
        if label.toolTip != shownLabel?.toolTip { button.toolTip = label.toolTip }
        shownLabel = label
    }

    private func tooltip(for s: PowerSnapshot) -> String {
        var lines = [String(format: "System %.1f W", s.systemLoad)]
        if s.externalConnected {
            lines.append(String(format: "Adapter %.1f W", s.adapterPower))
        }
        if abs(s.batteryPower) > 0.01 {
            let verb = s.batteryPower > 0 ? "Charging" : "Discharging"
            lines.append(String(format: "%@ %.1f W", verb, abs(s.batteryPower)))
        }
        if let name = s.adapterName { lines.append(name) }
        if let note = StayAwakeText.note(stayAwake.state.hold) { lines.append("Staying awake \(note)") }
        return lines.joined(separator: "\n")
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp {
            showMenu()
        } else {
            togglePopover(sender)
        }
    }

    private var panelWindow: NSWindow? { popover.contentViewController?.viewIfLoaded?.window }
    private var isPanelVisible: Bool {
        popover.isShown && panelWindow?.occlusionState.contains(.visible) == true
    }

    /// One left on another desktop is brought here: closing it would look as if
    /// the click had done nothing.
    private func dropUnseenPanel() {
        guard popover.isShown, !panelSight.isSeen else { return }
        popover.animates = false
        popover.close()
    }

    private func togglePopover(_ sender: NSStatusBarButton) {
        dropUnseenPanel()
        if popover.isShown {
            popover.performClose(nil)
        } else {
            present(from: sender)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func present(from view: NSView) {
        applyTheme()
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    /// A popover takes its look from the view it hangs from, and a status item
    /// goes light or dark with the wallpaper behind the menu bar. The panel
    /// should match the rest of the system instead, or whatever was chosen.
    private func applyTheme() {
        popover.appearance = Settings.shared.theme.appearance ?? NSApp.effectiveAppearance
    }

    func popoverWillShow(_ notification: Notification) { panelSight.opens() }

    /// Reopened while still closing, the popover reports that close after the
    /// new opening. Saying so again once it is up keeps the panel live.
    func popoverDidShow(_ notification: Notification) { panelSight.opens() }

    func popoverDidClose(_ notification: Notification) { panelSight.closes() }

    /// True when the status item sits somewhere the user can actually click it.
    /// Items are laid out from the right edge leftward; once the row is full,
    /// the next one is pushed past the notch into the app-menu area, where the
    /// frontmost app's menus cover it.
    private var statusItemIsReachable: Bool {
        guard let window = statusItem.button?.window else { return false }
        guard let screen = NSScreen.main, let right = screen.auxiliaryTopRightArea else {
            return true   // no notch: nothing to be pushed behind
        }
        return window.frame.minX >= right.minX - 1
    }

    /// Opens the panel whether or not the menu-bar item can be seen.
    private func toggleFromHotkey() {
        dropUnseenPanel()
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        if statusItemIsReachable, let button = statusItem.button {
            present(from: button)
        } else {
            present(from: anchor.view())
        }
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func showMenu() {
        let menu = NSMenu()
        let open = NSMenuItem(title: "Open WattDrop", action: #selector(openFromMenu), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(stayAwakeMenu.item())
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit WattDrop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func openFromMenu() { openWindow() }

    /// Opening the app again, from the Finder or Spotlight, asks for its window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openWindow()
        return false
    }
}

// MARK: - Offscreen rendering for QA

@MainActor
enum Renderer {
    static func run(path: String, args: [String]) {
        let width = value(named: "--width", in: args) ?? 340
        let scale = value(named: "--scale", in: args) ?? (1266 / width)
        var snapshot: PowerSnapshot
        if args.contains("--live"), let live = PowerReader().read() {
            snapshot = live
        } else if let i = args.firstIndex(of: "--state"), i + 1 < args.count {
            switch args[i + 1] {
            case "charging": snapshot = .charging
            case "battery": snapshot = .onBattery
            case "full": snapshot = .full
            case "charging-phone": snapshot = .chargingWithPhone
            case "charging-three": snapshot = .chargingWithThree
            case "battery-two": snapshot = .onBatteryWithTwo
            case "assist-phone": snapshot = .assistWithPhone
            case "trickle":
                var trickle = PowerSnapshot.full
                trickle.adapterPower += 0.08
                trickle.systemLoad += 0.08
                trickle.devices = [DevicePower(id: "Port-USB-C@1", name: "iPhone", kind: .phone,
                                               port: "USB-C port 1", watts: 0.08)]
                snapshot = trickle
            default: snapshot = .sample
            }
        } else {
            snapshot = .sample
        }

        if !args.contains("--live") {
            snapshot.health = 92.6
            snapshot.cycleCount = 87
            snapshot.designCycleCount = 1000
            snapshot.temperature = 31.4
        }

        // Rows: real ones for --live (two samples a few seconds apart), a fixed
        // set otherwise so QA renders are reproducible.
        let appCount = value(named: "--apps", in: args).map { Int($0) } ?? Ref.appRowCount
        var rows: [DrawRow] = Self.sampleRows(for: snapshot, apps: appCount)
        var runtime = RuntimeEstimate.format(
            RuntimeEstimate.seconds(remainingWh: snapshot.remainingWh, load: snapshot.systemLoad)
        )
        if args.contains("--live") {
            let sampler = AppEnergySampler()
            _ = sampler.sample(appNames: RunningApps.names())
            Thread.sleep(forTimeInterval: 3.0)
            let measured = sampler.sample(appNames: RunningApps.names())
            let attributed = measured.reduce(0) { $0 + $1.watts }
            rows = measured.filter { $0.watts >= 0.05 }.prefix(Ref.appRowCount).map {
                DrawRow(id: $0.pid, name: $0.name, watts: $0.watts,
                        icon: RunningApps.icon(for: $0.pid).map(flattened), isSystem: false)
            }
            rows.append(DrawRow(id: -1, name: "System & display",
                                watts: max(0, snapshot.macLoad - attributed),
                                icon: nil, isSystem: true))
            runtime = RuntimeEstimate.format(RuntimeEstimate.seconds(
                remainingWh: snapshot.remainingWh, load: snapshot.systemLoad))
        }

        // The popover's material is not available offscreen, so the backdrop is
        // the flat colour it resolves to.
        let scheme: ColorScheme = value(after: "--appearance", in: args) == "light" ? .light : .dark
        let names: [String: PanelSections] = [
            "apps": .apps, "history": .history, "hardware": .hardware,
            "battery": .battery, "awake": .awake, "temperatures": .temperatures, "fan": .fan,
            "stayawake": .stayAwake]
        func sections(after option: String) -> [PanelSections]? {
            value(after: option, in: args).map { $0.split(separator: ",").compactMap { names[String($0)] } }
        }
        let open = sections(after: "--open").map { PanelSections($0) } ?? .apps
        let s = Scale(panelWidth: width)
        let stayAwake = WindowPreview.stayAwake(value(after: "--awake", in: args) ?? "session")
        let view = PanelView(
            snapshot: snapshot,
            limit: args.contains("--markers") ? 0.8 : nil,
            floor: args.contains("--markers") ? 0.7 : nil,
            panelWidth: width,
            rows: rows,
            runtimeText: runtime,
            charge: ChargeText(ChargeEstimate(
                percent: snapshot.percent, fullWh: snapshot.fullWh, watts: snapshot.batteryInput)),
            session: BatterySession(
                start: Date(timeIntervalSinceNow: -7800), startWh: 60, end: nil, latestWh: 42,
                startedUnseen: false).summary(at: Date()),
            awake: [
                AwakeRow(holder: .init(pid: 1, name: "VLC", reason: .display, since: nil), duration: "42m", icon: nil),
                AwakeRow(holder: .init(pid: 2, name: "caffeinate", reason: .other, since: nil), duration: "4m", icon: nil),
            ],
            sections: sections(after: "--sections") ?? PanelLayout.canonical,
            open: open,
            history: HistoryPage(HistoryPreview.sampleDay(), window: .day),
            hardware: HardwarePreview.sample("report"),
            temperatures: AnyView(TemperatureRows(readings: WindowPreview.readings, s: s)),
            fan: AnyView(FanRow(rpm: WindowPreview.fan.rpm, speeds: [WindowPreview.fan.rpm, WindowPreview.fan.rpm * 1.08],
                                hottest: WindowPreview.fan.hottest,
                                status: WindowPreview.fan, s: s, onChoose: { _ in })),
            stayAwake: AnyView(StayAwakeRow(model: stayAwake, s: s, isLive: false)),
            stayAwakeNote: StayAwakeText.note(stayAwake.state.hold),
            historyWindow: .constant(.day),
            hiddenSeries: .constant([]),
            showsExtras: !args.contains("--reference-only"),
            hasBattery: !args.contains("--no-battery")
        )
        .background(Palette(scheme).backdrop)
        .environment(\.colorScheme, scheme)

        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:])
        else {
            FileHandle.standardError.write(Data("render failed\n".utf8))
            exit(1)
        }
        try? png.write(to: URL(fileURLWithPath: path))
        print("wrote \(path) at \(Int(width * scale))px wide")
    }

    /// Stand-in rows so QA renders do not depend on what happens to be running.
    /// The apps are fixed; the remainder is computed from the state being drawn
    /// so a render never shows a 94 W system row under a 14 W load.
    static func sampleRows(for snapshot: PowerSnapshot, apps count: Int = Ref.appRowCount) -> [DrawRow] {
        let apps = [
            DrawRow(id: 1, name: "Google Chrome", watts: 6.4, icon: nil, isSystem: false),
            DrawRow(id: 2, name: "Xcode", watts: 3.1, icon: nil, isSystem: false),
            DrawRow(id: 3, name: "Slack", watts: 1.2, icon: nil, isSystem: false),
            DrawRow(id: 4, name: "Music", watts: 0.4, icon: nil, isSystem: false),
        ]
        let scale = min(1, snapshot.macLoad / 40)
        let scaled = apps.prefix(max(0, count)).map {
            DrawRow(id: $0.id, name: $0.name, watts: ($0.watts * scale * 10).rounded() / 10,
                    icon: nil, isSystem: false)
        }
        let attributed = scaled.reduce(0) { $0 + $1.watts }
        return scaled + [DrawRow(id: -1, name: "System & display",
                                 watts: max(0, snapshot.macLoad - attributed),
                                 icon: nil, isSystem: true)]
    }

    /// Some app icons carry HDR artwork, and one is enough to turn the whole
    /// picture into an HDR one that most viewers show grey.
    private static func flattened(_ icon: NSImage) -> NSImage {
        let side = 128
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return icon }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        let flat = NSImage(size: NSSize(width: side, height: side))
        flat.addRepresentation(rep)
        return flat
    }

    /// Samples per-app watts alongside the machine's total, so the two can be
    /// compared directly.
    static func apps() {
        let sampler = AppEnergySampler()
        let reader = PowerReader()
        _ = sampler.sample(appNames: RunningApps.names())
        var worst = 0.0
        for _ in 0..<5 {
            let t0 = Date()
            _ = AppEnergySampler.readAll()
            worst = max(worst, Date().timeIntervalSince(t0))
        }
        print(String(format: "process enumeration: worst of 5 = %.1f ms (%d processes)",
                     worst * 1000, AppEnergySampler.readAll().count))
        for round in 0..<3 {
            Thread.sleep(forTimeInterval: 3.0)
            let rows = sampler.sample(appNames: RunningApps.names())
            let total = reader.read()?.systemLoad ?? .nan
            let sum = rows.reduce(0) { $0 + $1.watts }
            print(String(format: "\n--- round %d   system %.2f W   apps %.2f W (%.0f%%)",
                         round + 1, total, sum, sum / total * 100))
            for r in rows.prefix(8) {
                print(String(format: "    %-30@ %6.3f W", r.name as NSString, r.watts))
            }
        }
    }

    static func probe() {
        let reader = PowerReader()
        guard let s = reader.read() else {
            print("no battery")
            return
        }
        print(String(format: "percent      %.1f%%", s.percent))
        print("external     \(s.externalConnected)")
        print("charging     \(s.isCharging)  paused \(s.chargingPaused)  full \(s.fullyCharged)")
        print(String(format: "adapter      %.2f W", s.adapterPower))
        print(String(format: "battery      %+.2f W", s.batteryPower))
        print(String(format: "system load  %.2f W", s.systemLoad))
        print(String(format: "check        adapter - battery = %.2f", s.adapterPower - s.batteryPower))
        if let w = s.adapterWatts { print("adapter rated \(w) W  \(s.adapterName ?? "")") }
        if let h = s.health { print(String(format: "health       %.1f%%", h)) }
        print("live SMC     \(reader.hasLivePower)")
        if let r = s.remainingWh, let f = s.fullWh {
            print(String(format: "pack         %.1f Wh of %.1f Wh", r, f))
        }
        for line in SmartBatteryReader.capacityKeys(in: SmartBatteryReader.rawProperties() ?? [:]) {
            print("             \(line)")
        }
        let secs = RuntimeEstimate.seconds(remainingWh: s.remainingWh, load: s.systemLoad)
        print("if unplugged \(RuntimeEstimate.format(secs) ?? "unknown") at this instant's load")
    }

    private static func value(after name: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    private static func value(named: String, in args: [String]) -> CGFloat? {
        guard let i = args.firstIndex(of: named), i + 1 < args.count,
              let v = Double(args[i + 1]) else { return nil }
        return CGFloat(v)
    }
}


/// Reports where the status item actually ends up, for when it does not appear.
@MainActor
final class DiagnoseDelegate: NSObject, NSApplicationDelegate {
    private var item: NSStatusItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = StatusIcon.drop(pluggedIn: true).image
        item.button?.title = CommandLine.arguments.contains("--wide") ? " 100%" : ""
        item.button?.imagePosition = .imageLeading

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let screen = NSScreen.main
            print("statusItem.isVisible : \(self.item.isVisible)")
            print("statusItem.length    : \(self.item.length)")
            if let b = self.item.button {
                print("button.frame         : \(b.frame)")
                print("button.window.frame  : \(String(describing: b.window?.frame))")
                print("button.image         : \(b.image == nil ? "nil" : "set")  title \"\(b.title)\"")
            } else {
                print("button               : nil")
            }
            if let s = screen {
                print("screen.frame         : \(s.frame)")
                print("menu bar height      : \(s.frame.height - s.visibleFrame.height - s.visibleFrame.origin.y)")
                if #available(macOS 12.0, *) {
                    print("safeAreaInsets(top)  : \(s.safeAreaInsets.top)   <- non-zero means a notch")
                    print("auxiliaryTopLeftArea : \(String(describing: s.auxiliaryTopLeftArea))")
                    print("auxiliaryTopRightArea: \(String(describing: s.auxiliaryTopRightArea))")
                }
            }
            exit(0)
        }
    }
}


/// Two states with the same topology - adapter and battery both feeding the
/// machine - so the ribbons change thickness instead of appearing and
/// disappearing.
enum AnimFixture {
    static let before = PowerSnapshot(
        percent: 79, externalConnected: true, chargingPaused: true,
        adapterPower: 87.77, batteryPower: -16.92, systemLoad: 104.69,
        remainingWh: 55.4, fullWh: 70.1
    )
    static let after = PowerSnapshot(
        percent: 79, externalConnected: true, chargingPaused: true,
        adapterPower: 30.0, batteryPower: -60.0, systemLoad: 90.0,
        remainingWh: 55.4, fullWh: 70.1
    )
}

/// Records the value SwiftUI hands it on every animation frame. `cacheDisplay`
/// renders the model layer rather than the presentation layer, so pixels cannot
/// show an animation in flight; the interpolated `animatableData` can.
struct FrameRecorder: ViewModifier, Animatable {
    var value: CGFloat
    static var samples: [(TimeInterval, CGFloat)] = []
    static var start = Date()

    var animatableData: CGFloat {
        get { value }
        set {
            value = newValue
            Self.samples.append((Date().timeIntervalSince(Self.start), newValue))
        }
    }

    func body(content: Content) -> some View { content }
}

/// Drives the real panel between two readings of the same shape and captures
/// frames, so the ribbons' interpolation can be measured rather than assumed.
@MainActor
final class AnimTestDelegate: NSObject, NSApplicationDelegate {
    private let dir: String
    private var window: NSWindow!
    private var model = AnimModel()

    init(dir: String) { self.dir = dir }


    final class AnimModel: ObservableObject {
        @Published var snapshot = AnimFixture.before
    }

    struct Root: View {
        @ObservedObject var model: AnimModel
        var body: some View {
            PanelView(snapshot: model.snapshot, panelWidth: 340,
                      rows: [], runtimeText: "1h 00m", showsExtras: false)
                .background(Color(red: 44 / 255, green: 45 / 255, blue: 53 / 255))
                .modifier(FrameRecorder(value: model.snapshot.adapterPower))
                .animation(Motion.flow, value: model.snapshot)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let height = Scale(panelWidth: 340).panelHeight
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: Root(model: model))
        window.orderFrontRegardless()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            FrameRecorder.samples.removeAll()
            FrameRecorder.start = Date()
            self.model.snapshot = AnimFixture.after
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            let s = FrameRecorder.samples
            print("interpolated frames: \(s.count)")
            if let first = s.first, let last = s.last {
                print(String(format: "span: %.2f s   %.2f W -> %.2f W",
                             last.0 - first.0, first.1, last.1))
            }
            let gaps = zip(s, s.dropFirst()).map { $1.0 - $0.0 }
            if !gaps.isEmpty {
                let avg = gaps.reduce(0, +) / Double(gaps.count)
                print(String(format: "mean gap: %.1f ms  (%.0f fps)   worst gap: %.1f ms",
                             avg * 1000, 1 / avg, (gaps.max() ?? 0) * 1000))
            }
            let vals = s.map { $0.1 }
            let monotonic = zip(vals, vals.dropFirst()).allSatisfy { $1 <= $0 + 0.001 }
            print("monotonic (no overshoot): \(monotonic)")
            if let first = s.first?.1, let target = s.last?.1 {
                let total = target - first
                func timeTo(_ pct: Double) -> String {
                    guard let hit = s.first(where: { abs($0.1 - first) >= abs(total) * pct })
                    else { return "n/a" }
                    return String(format: "%.0f ms", (hit.0 - s[0].0) * 1000)
                }
                print("time to 50%: \(timeTo(0.5))   90%: \(timeTo(0.9))   99%: \(timeTo(0.99))")
            }
            print("first 6:", s.prefix(6).map { String(format: "%.1f", $0.1) }.joined(separator: " "))
            exit(0)
        }
    }
}


/// Renders the real status-item button in each label style.
///
/// The menu bar itself cannot be screenshotted without Screen Recording
/// permission, and on a full menu bar the item is hidden behind the notch
/// anyway - but the button is a real view and can draw itself.
@MainActor
final class MenuBarShotDelegate: NSObject, NSApplicationDelegate {
    private let dir: String
    private var item: NSStatusItem!
    init(dir: String) { self.dir = dir }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = item.button else { exit(1) }
        // The menu bar is dark here, so template art draws light.
        button.appearance = NSAppearance(named: .darkAqua)
        button.imagePosition = .imageLeading

        let snapshot = PowerReader().read() ?? .sample
        let styles: [(String, String, StatusIcon)] = [
            ("iconOnly", "", .drop(pluggedIn: true)),
            ("onBattery", "", .drop(pluggedIn: false)),
            ("awake", "", .drop(pluggedIn: true)),
            ("iconAndPercent", " \(Int(snapshot.percent.rounded()))%", .drop(pluggedIn: true)),
            ("iconAndWatts", String(format: " %.0fW", snapshot.systemLoad), .drop(pluggedIn: true)),
        ]

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            for (name, title, icon) in styles {
                button.image = name == "awake" ? icon.awakeImage : icon.image
                button.title = title
                button.sizeToFit()
                button.layoutSubtreeIfNeeded()
                button.display()
                guard let rep = button.bitmapImageRepForCachingDisplay(in: button.bounds)
                else { continue }
                button.cacheDisplay(in: button.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: "\(self.dir)/menubar-\(name).png"))
                }
                print(String(format: "%@: %.0f x %.0f pt", name,
                             button.bounds.width, button.bounds.height))
            }
            exit(0)
        }
    }
}
