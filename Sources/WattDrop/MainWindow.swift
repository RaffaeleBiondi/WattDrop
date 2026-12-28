import AppKit
import Combine
import WattDropKit
import SwiftUI

/// What the pages show, as plain values, so that they can also be drawn from
/// made-up ones.
struct WindowData {
    var snapshot = PowerSnapshot()
    /// False on a Mac with no battery.
    var hasBattery = true
    /// Empty until measured.
    var rows: [DrawRow] = []
    var runtimeText: String?
    var charge: ChargeText?
    var session: BatterySession.Summary?
    var awake: [AwakeRow] = []
    /// Nil until measured, all of these.
    var history: HistoryPage?
    var hardware: HardwareBreakdown?
    var hottest: Double?
    var fanRPM: Double?
    var stayAwake: StayAwakeModel?
}

extension WindowData {
    /// What the monitor holds now. The two readings are the only ones that do
    /// not come from it yet.
    @MainActor
    init(_ monitor: PowerMonitor, hottest: Double?, fanRPM: Double?, stayAwake: StayAwakeModel? = nil) {
        self.init(snapshot: monitor.panelSnapshot, hasBattery: monitor.hasBattery, rows: monitor.panelRows,
                  runtimeText: monitor.panelRuntime, charge: monitor.panelCharge, session: monitor.panelSession,
                  awake: monitor.panelAwake, history: monitor.panelHistory, hardware: monitor.panelHardware,
                  hottest: hottest, fanRPM: fanRPM, stayAwake: stayAwake)
    }
}

/// Which page the window is on. Remembered between launches.
@MainActor
final class WindowNavigation: ObservableObject {
    @Published var page: WindowPage {
        didSet { if remembers { UserDefaults.standard.set(page.rawValue, forKey: Self.key) } }
    }
    private let remembers: Bool
    private static let key = "windowPage"

    init() {
        page = UserDefaults.standard.string(forKey: Self.key).flatMap(WindowPage.init(rawValue:)) ?? .overview
        remembers = true
    }

    /// For renders: starts there and leaves no trace.
    init(fixed page: WindowPage) {
        self.page = page
        remembers = false
    }
}

/// Everything in the window: the sidebar, and the page chosen in it.
struct MainWindow<Battery: View, Fan: View, Temperatures: View>: View {
    @ObservedObject var navigation: WindowNavigation
    @ObservedObject var settings: Settings
    @ObservedObject var helper: HelperModel
    let data: WindowData
    var onHistoryWindow: (PowerHistory.Window) -> Void = { _ in }
    @ViewBuilder var battery: () -> Battery
    @ViewBuilder var fan: () -> Fan
    @ViewBuilder var temperatures: () -> Temperatures

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            Sidebar(page: $navigation.page)
                .navigationSplitViewColumnWidth(
                    min: WindowSize.sidebar, ideal: WindowSize.sidebar, max: WindowSize.sidebar)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { Palette(scheme).backdrop.ignoresSafeArea() }
        }
        .environment(\.openPage) { navigation.page = $0 }
    }

    @ViewBuilder private var page: some View {
        switch navigation.page {
        case .overview: OverviewPage(data: data, helper: helper)
        case .battery: battery()
        case .fan: fan()
        case .temperatures: temperatures()
        case .power: PowerPage(data: data, helper: helper)
        case .history:
            HistoryPageView(data: data, window: Binding(get: { settings.historyWindow }, set: {
                settings.historyWindow = $0
                onHistoryWindow($0)
            }), hidden: $settings.hiddenSeries)
        case .stayAwake:
            if let model = data.stayAwake {
                PageScaffold(title: "Stay Awake") { width in
                    StayAwakePage(model: model, helper: helper, awake: data.awake, width: width)
                }
            }
        case .menuBar:
            MenuBarPage(data: data, sections: $settings.panelSections, style: $settings.menuBarStyle,
                        batteryIcon: $settings.showsBatteryIcon, open: settings.openSections,
                        hasHotkey: Hotkey.shared.isRegistered)
        case .general:
            GeneralPage(helper: helper, theme: $settings.theme,
                        launchAtLogin: { settings.launchAtLogin },
                        setLaunchAtLogin: { settings.setLaunchAtLogin($0) })
        }
    }
}

private struct RenderedOffscreenKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// A sidebar gets the colour of its icons from the window behind it, and
    /// outside of one they come out black.
    var isRenderedOffscreen: Bool {
        get { self[RenderedOffscreenKey.self] }
        set { self[RenderedOffscreenKey.self] = newValue }
    }
}

enum WindowSize {
    static let initial = NSSize(width: 760, height: 560)
    static let minimum = NSSize(width: 740, height: 440)
    static let sidebar: CGFloat = 176
}

struct Sidebar: View {
    @Binding var page: WindowPage

    var body: some View {
        // Never nil: clicking the empty part of the list keeps the page.
        List(selection: Binding(get: { page }, set: { if let new = $0 { page = new } })) {
            Section { rows(WindowPage.allCases.filter { !$0.isSettings }) }
            Section { rows(WindowPage.allCases.filter(\.isSettings)) }
        }
        .listStyle(.sidebar)
        .scrollBounceBehavior(.basedOnSize)
    }

    @Environment(\.isRenderedOffscreen) private var isRenderedOffscreen
    @Environment(\.colorScheme) private var scheme

    private func rows(_ pages: [WindowPage]) -> some View {
        ForEach(pages) { page in
            Label { Text(page.title) } icon: {
                if isRenderedOffscreen {
                    Image(systemName: page.symbol).foregroundStyle(Palette(scheme).muted)
                } else {
                    Image(systemName: page.symbol)
                }
            }
            .tag(page)
        }
    }
}

extension WindowPage {
    /// Below the gap in the sidebar.
    var isSettings: Bool { self == .menuBar || self == .general }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .battery: "Battery"
        case .fan: "Fan"
        case .temperatures: "Temperatures"
        case .power: "Power"
        case .history: "History"
        case .stayAwake: "Stay Awake"
        case .menuBar: "Menu Bar"
        case .general: "General"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "arrow.triangle.branch"
        case .battery: "battery.75percent"
        case .fan: "fanblades"
        case .temperatures: "thermometer.medium"
        case .power: "bolt"
        case .history: "chart.xyaxis.line"
        case .stayAwake: "sun.max"
        case .menuBar: "menubar.rectangle"
        case .general: "gearshape"
        }
    }
}

// MARK: - window

/// Owns the app's one window, and everything about the app that is different
/// while it is open.
///
/// The window is made when it is first asked for and thrown away when it closes,
/// so that a closed one draws nothing.
@MainActor
final class WindowController: NSObject, NSWindowDelegate {
    /// The page someone can see, or nil when the window is closed, minimised or
    /// covered. Called only when that changes.
    var onVisiblePage: ((WindowPage?) -> Void)?
    private(set) var visiblePage: WindowPage?

    var isOpen: Bool { window != nil }

    private static let frameName = "WattDropWindow"

    private let navigation = WindowNavigation()
    private let makeContent: (WindowNavigation) -> NSViewController
    private var window: NSWindow?
    private var subscriptions = Set<AnyCancellable>()

    init<Content: View>(@ViewBuilder content: @escaping (WindowNavigation) -> Content) {
        makeContent = {
            let host = NSHostingController(rootView: content($0))
            host.sizingOptions = []     // the window decides, see `WindowSize`
            return host
        }
        super.init()
        // Published values arrive before they are stored, so both are passed on
        // rather than read again.
        navigation.$page.dropFirst().sink { [weak self] page in
            self?.window?.title = page.title
            self?.report(page)
        }.store(in: &subscriptions)
        Settings.shared.$theme.dropFirst().sink { [weak self] theme in
            self?.window?.appearance = theme.appearance
        }.store(in: &subscriptions)
    }

    /// Opens the window, or brings it forward. Without a page it stays on the
    /// last one.
    func show(page: WindowPage? = nil) {
        if let page { navigation.page = page }
        let window = window ?? makeWindow()
        self.window = window
        MainMenu.install(target: self)
        NSApp.setActivationPolicy(.regular)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        // The switch to a regular app takes effect on the next turn of the run
        // loop; activating before that leaves the last app's menus showing.
        DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
        report(navigation.page)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: WindowSize.initial),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.contentViewController = makeContent(navigation)
        window.isReleasedWhenClosed = false
        window.title = navigation.page.title
        // The page carries its own title.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.tabbingMode = .disallowed
        window.collectionBehavior = .fullScreenPrimary
        window.appearance = Settings.shared.theme.appearance
        window.contentMinSize = WindowSize.minimum
        // Taking the contents in shrank the window to them.
        window.setContentSize(WindowSize.initial)
        window.center()
        window.setFrameUsingName(Self.frameName)
        window.setFrameAutosaveName(Self.frameName)
        window.delegate = self
        return window
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { report(navigation.page) }

    func windowWillClose(_ notification: Notification) {
        window?.delegate = nil
        // One name belongs to one window, and the next may come before this one
        // has gone.
        window?.setFrameAutosaveName("")
        window = nil
        report(navigation.page)
        // Once it is really gone: changing sooner makes the Dock icon flicker.
        DispatchQueue.main.async { [weak self] in
            guard self?.isOpen == false else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private func report(_ page: WindowPage) {
        let isVisible = window?.occlusionState.contains(.visible) ?? false
        let seen = isVisible ? page : nil
        guard seen != visiblePage else { return }
        visiblePage = seen
        onVisiblePage?(seen)
    }

    @objc fileprivate func openSettings(_ sender: Any?) { show(page: .general) }
    @objc fileprivate func openAbout(_ sender: Any?) { show(page: .general) }
}

extension Settings.Theme {
    /// Nil follows the system.
    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// The app has no menus until its window needs them. Without one, not even copy
/// and paste work in a text field.
@MainActor
private enum MainMenu {
    static func install(target: WindowController) {
        guard NSApp.mainMenu == nil else { return }
        let main = NSMenu()

        let app = submenu("WattDrop", of: main)
        app.addItem(item("About WattDrop", #selector(WindowController.openAbout(_:)), "", target: target))
        app.addItem(.separator())
        app.addItem(item("Settings\u{2026}", #selector(WindowController.openSettings(_:)), ",", target: target))
        app.addItem(.separator())
        app.addItem(item("Hide WattDrop", #selector(NSApplication.hide(_:)), "h"))
        let others = item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h")
        others.keyEquivalentModifierMask = [.command, .option]
        app.addItem(others)
        app.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:)), ""))
        app.addItem(.separator())
        app.addItem(item("Quit WattDrop", #selector(NSApplication.terminate(_:)), "q"))

        let file = submenu("File", of: main)
        file.addItem(item("Close Window", #selector(NSWindow.performClose(_:)), "w"))

        let edit = submenu("Edit", of: main)
        edit.addItem(item("Undo", Selector(("undo:")), "z"))
        edit.addItem(item("Redo", Selector(("redo:")), "Z"))
        edit.addItem(.separator())
        edit.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        edit.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        edit.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
        edit.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a"))

        let window = submenu("Window", of: main)
        window.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        window.addItem(item("Zoom", #selector(NSWindow.performZoom(_:)), ""))
        window.addItem(.separator())
        window.addItem(item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), ""))

        NSApp.mainMenu = main
        NSApp.windowsMenu = window
    }

    private static func submenu(_ title: String, of main: NSMenu) -> NSMenu {
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        holder.submenu = menu
        main.addItem(holder)
        return menu
    }

    /// Without a target an item goes to whatever has the keyboard.
    private static func item(_ title: String, _ action: Selector, _ key: String, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target
        return item
    }
}
