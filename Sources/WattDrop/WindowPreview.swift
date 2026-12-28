import AppKit
import WattDropKit
import SwiftUI

/// Draws every page of the window from made-up data, light and dark:
///
///     WattDrop --render-window <dir> [--width 760] [--height 560]
///
/// `ImageRenderer` leaves out whatever AppKit draws, which here is the sidebar,
/// the lists, the switches and the scroll views. So the pages go into a window
/// that is never put on screen, and that is asked to draw itself.
@MainActor
enum WindowPreview {
    /// Handles the option if it is there. Returns whether it was.
    static func runIfRequested(_ args: [String]) -> Bool {
        guard let dir = value(of: "--render-window", in: args) else { return false }
        let size = NSSize(width: number(of: "--width", in: args) ?? WindowSize.initial.width,
                          height: number(of: "--height", in: args) ?? WindowSize.initial.height)
        // Needed for AppKit's controls, without a Dock icon or a menu.
        NSApplication.shared.setActivationPolicy(.prohibited)
        for theme in [Settings.Theme.light, .dark] {
            for page in WindowPage.allCases {
                draw(content(page), size: size, theme: theme, to: "\(dir)/\(page.rawValue)-\(theme.rawValue).png")
            }
            draw(GeneralPage(helper: helper(.missing), theme: .constant(theme),
                             showsAbout: true),
                 size: detail(size), theme: theme, to: "\(dir)/general-no-helper-\(theme.rawValue).png")
            draw(OverviewPage(data: WindowData(snapshot: .onBattery), helper: helper(.missing)),
                 size: detail(size), theme: theme, to: "\(dir)/overview-no-data-\(theme.rawValue).png")
            draw(menuBar(style: .iconAndPercent, sections: [.temperatures, .apps, .fan, .awake], open: []),
                 size: detail(size), theme: theme, to: "\(dir)/menuBar-chosen-\(theme.rawValue).png")
            draw(split(.menuBar) {
                menuBar(style: .iconAndPercent, sections: [.temperatures, .apps, .fan, .awake], open: [])
            }, size: size, theme: theme, to: "\(dir)/menuBar-window-\(theme.rawValue).png")
            draw(split(.general) {
                GeneralPage(helper: helper(.missing), theme: .constant(.system))
            }, size: size, theme: theme, to: "\(dir)/general-install-\(theme.rawValue).png")
            draw(BatteryHealthPage(snapshot: data.snapshot, diary: DiaryPreview.sample(cycles: 87), lastCalibration: nil,
                                   setUp: Date(timeIntervalSinceNow: -300 * 86_400))
                    .frame(width: BatteryPage.width).padding(PageStyle.inset),
                 size: nil, theme: theme, to: "\(dir)/battery-health-\(theme.rawValue).png")
            draw(PowerPage(data: data, helper: helper(.missing)),
                 size: detail(size), theme: theme, to: "\(dir)/power-no-helper-\(theme.rawValue).png")
            for (name, sections, open) in panels {
                draw(panel(sections, open), size: nil, theme: theme, to: "\(dir)/panel-\(name)-\(theme.rawValue).png")
            }
        }
        return true
    }

    // MARK: - what is drawn

    private static func content(_ page: WindowPage) -> some View {
        MainWindowSample(navigation: WindowNavigation(fixed: page), helper: helper(.ready), data: data)
    }

    /// The same as `MainWindow`, with settings that are not the user's.
    private struct MainWindowSample: View {
        @ObservedObject var navigation: WindowNavigation
        let helper: HelperModel
        let data: WindowData

        var body: some View {
            switch navigation.page {
            case .menuBar: split(.menuBar) { menuBar(style: .iconOnly, sections: [], open: []) }
            case .general:
                split(.general) { GeneralPage(helper: helper, theme: .constant(.system)) }
            case .history:
                split(.history) { HistoryPageView(data: data, window: .constant(.day), hidden: .constant([])) }
            default:
                MainWindow(navigation: navigation, settings: .shared, helper: helper, data: data) {
                    PageScaffold(title: "Battery") { _ in
                        BatteryPage(helper: helper, snapshot: data.snapshot, diary: DiaryPreview.sample(cycles: 87))
                    }
                } fan: {
                    PageScaffold(title: "Fan") { _ in
                        FanPage(helper: helper, rpm: fan.rpm, speeds: [fan.rpm, fan.rpm * 1.08], hottest: fan.hottest, limits: fan.limits,
                                saved: .constant(FanPreferences(mode: .curve)), hasOtherProgram: false)
                    }
                } temperatures: {
                    PageScaffold(title: "Temperatures") { _ in TemperaturePage(readings: readings) }
                }
            }
        }
    }

    fileprivate static func split(_ page: WindowPage, @ViewBuilder _ content: () -> some View) -> some View {
        NavigationSplitView {
            Sidebar(page: .constant(page)).navigationSplitViewColumnWidth(WindowSize.sidebar)
                .toolbar(removing: .sidebarToggle)
        } detail: { content() }
    }

    private static func menuBar(
        style: Settings.MenuBarStyle, sections: [PanelSections], open: PanelSections
    ) -> some View {
        MenuBarPage(data: data, sections: .constant(sections), style: .constant(style),
                    batteryIcon: .constant(false), open: open)
    }

    private static let panels: [(String, [PanelSections], PanelSections)] = [
        ("bare", [], []),
        ("chosen", [.temperatures, .apps, .fan, .awake], [.temperatures, .apps, .fan]),
        ("everything", PanelLayout.canonical, []),
    ]

    private static func panel(_ sections: [PanelSections], _ open: PanelSections) -> some View {
        PanelView(snapshot: data.snapshot, limit: 0.8, floor: 0.7,
                  rows: data.rows, runtimeText: data.runtimeText, charge: data.charge, awake: data.awake,
                  sections: sections, open: open, hottest: data.hottest, fanRPM: data.fanRPM)
    }

    // MARK: - made-up data

    static let data: WindowData = {
        var snapshot = PowerSnapshot.chargingWithPhone
        snapshot.health = 92.6
        snapshot.cycleCount = 87
        snapshot.designCycleCount = 1000
        snapshot.temperature = 31.4
        return WindowData(
            snapshot: snapshot,
            rows: Renderer.sampleRows(for: snapshot),
            runtimeText: RuntimeEstimate.format(
                RuntimeEstimate.seconds(remainingWh: snapshot.remainingWh, load: snapshot.systemLoad)),
            charge: ChargeText(ChargeEstimate(
                percent: snapshot.percent, fullWh: snapshot.fullWh, watts: snapshot.batteryInput)),
            session: BatterySession(
                start: Date(timeIntervalSinceNow: -7800), startWh: 60, end: nil, latestWh: 42,
                startedUnseen: false).summary(at: Date()),
            awake: [AwakeRow(holder: .init(pid: 1, name: "VLC", reason: .display, since: nil),
                             duration: "42m", icon: nil)],
            history: HistoryPage(HistoryPreview.sampleDay(), window: .day),
            hardware: HardwarePreview.sample("report"),
            hottest: hottest, fanRPM: fan.rpm, stayAwake: stayAwake("session"))
    }()

    /// Off, halfway through a session, without an end, held by an app, or on a
    /// low battery.
    static func stayAwake(_ state: String) -> StayAwakeModel {
        var rules = StayAwakeRules()
        var situation = StayAwakeSituation(isPluggedIn: true, charge: 62, runningApps: ["com.apple.dt.Xcode"])
        if state == "app" { rules.apps = [StayAwakeApp(id: "com.apple.dt.Xcode", name: "Xcode")] }
        if state == "low" { situation.isPluggedIn = false; situation.charge = 14 }
        var awake = StayAwake(rules: rules, situation: situation)
        if state == "session" { awake.start(.minutes(120), at: Date(timeIntervalSinceNow: -2715)) }
        if state == "endless" { awake.start(.untilStopped, at: Date()) }
        return StayAwakeModel(fixed: awake, length: state == "endless" ? .untilStopped : .minutes(120))
    }

    /// Following the standard curve.
    static let fan: FanStatus = {
        let limits = FanLimits(minimum: 2317, maximum: 6550)!, curve = FanCurve.standard(limits)
        return FanStatus(command: .curve(curve), limits: limits, rpm: curve.rpm(at: hottest) ?? 0,
                         target: curve.rpm(at: hottest), hottest: hottest)
    }()

    private static let hottest = 72.4

    /// This Mac's sensors, as nothing else knows them, with made-up figures.
    static let readings: [TemperatureReading] = {
        let sampler = TemperatureSampler()
        sampler.start()
        defer { sampler.stop() }
        var seen: [TemperatureReading.Group: Int] = [:]
        return sampler.sample().map { sensor in
            let index = seen[sensor.group, default: 0]
            seen[sensor.group] = index + 1
            let top: Double, spread: Double
            switch sensor.group {
            case .superCores: (top, spread) = (hottest, 9)
            case .efficiencyCores: (top, spread) = (61.8, 4)
            case .gpu: (top, spread) = (58.3, 5)
            case .battery: (top, spread) = (31.4, 1)
            case .other: (top, spread) = (54.6, 18)
            }
            return TemperatureReading(key: sensor.key, name: sensor.name, group: sensor.group,
                                      celsius: top - spread * Double(index * 7 % 10) / 10)
        }
    }()

    static func helper(_ state: HelperModel.State) -> HelperModel {
        let isReady = state == .ready
        let charge = ChargeStatus(settings: ChargeSettings(limit: 80, resumeBelow: 70),
                                  activity: .chargingToLimit, registeredLimit: 80)
        return HelperModel(
            state: state, fan: isReady ? fan : nil, charge: isReady ? charge : nil,
            power: isReady ? PowerReport(thermalPressure: .nominal) : nil,
            connection: StandIn(isThere: isReady, fan: fan, charge: charge))
    }

    /// Always gives the same answers, so that a render cannot reach a real helper.
    private final class StandIn: HelperConnection {
        let isInstalled = false
        private struct Absent: Error {}
        private let isThere: Bool
        private let fan: FanStatus
        private let charge: ChargeStatus

        init(isThere: Bool, fan: FanStatus, charge: ChargeStatus) {
            self.isThere = isThere
            self.fan = fan
            self.charge = charge
        }

        private func answer<T>(_ value: T) throws -> T {
            guard isThere else { throw Absent() }
            return value
        }

        func version() async -> Int? { isThere ? HelperContract.version : nil }
        func setFan(_ command: FanCommand) async throws -> FanStatus { try answer(fan) }
        func fanStatus() async throws -> FanStatus { try answer(fan) }
        func setCharge(_ settings: ChargeSettings) async throws -> ChargeStatus { try answer(charge) }
        func chargeToFullOnce(_ on: Bool) async throws -> ChargeStatus { try answer(charge) }
        func chargeStatus() async throws -> ChargeStatus { try answer(charge) }
        func powerReport() async throws -> PowerReport { try answer(PowerReport(thermalPressure: .nominal)) }
        func setLid(_ staysAwake: Bool) async throws -> LidStatus { try answer(LidStatus(isHeld: staysAwake)) }
        func install() async throws { throw Absent() }
        func uninstall() async throws { throw Absent() }
    }

    // MARK: - drawing

    private static func detail(_ size: NSSize) -> NSSize {
        NSSize(width: size.width - WindowSize.sidebar, height: size.height)
    }

    /// Without a size, as large as the view wants to be.
    private static func draw(_ view: some View, size: NSSize?, theme: Settings.Theme, to path: String) {
        let scheme: ColorScheme = theme == .dark ? .dark : .light
        let host = NSHostingView(rootView: view
            .background { Palette(scheme).backdrop.ignoresSafeArea() }
            .environment(\.isRenderedOffscreen, true))
        let size = size ?? host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = theme.appearance
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        // Lists fill themselves in on the next turns of the run loop.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]),
              (try? png.write(to: URL(fileURLWithPath: path))) != nil
        else {
            FileHandle.standardError.write(Data("render failed: \(path)\n".utf8))
            exit(1)
        }
        print("wrote \(path)")
    }

    private static func value(of option: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: option), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    private static func number(of option: String, in args: [String]) -> CGFloat? {
        value(of: option, in: args).flatMap(Double.init).map { CGFloat($0) }
    }
}
