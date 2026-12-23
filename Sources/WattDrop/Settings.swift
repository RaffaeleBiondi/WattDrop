import Foundation
import WattDropKit
import ServiceManagement
import SwiftUI
import UserNotifications

/// User-adjustable state, persisted in `UserDefaults`.
///
/// A note on the two markers: on their own the handle and the dashed line are
/// *charge markers*. You set where you want the pack to sit, the panel shows
/// your charge against them, and the app tells you when they are crossed. Only
/// with the helper installed and a charge limit turned on does the handle stand
/// for something that changes how the Mac charges, and that limit is the
/// helper's: it is not kept here.
@MainActor
final class Settings: ObservableObject {
    static let shared = Settings()

    static let panelWidth: CGFloat = 340

    @Published var chargeTarget: Double {
        didSet { defaults.set(chargeTarget, forKey: "chargeTarget") }
    }
    @Published var resumeFloor: Double {
        didSet { defaults.set(resumeFloor, forKey: "resumeFloor") }
    }
    /// Whether the two markers are shown and announced. Off until asked for.
    @Published var chargeAlerts: Bool {
        didSet {
            defaults.set(chargeAlerts, forKey: "chargeAlerts")
            if chargeAlerts { requestNotificationsOnce() }
        }
    }
    /// Whether the user has been asked about notifications yet.
    private var askedForNotifications: Bool {
        get { defaults.bool(forKey: "askedForNotifications") }
        set { defaults.set(newValue, forKey: "askedForNotifications") }
    }

    /// What the menu-bar item shows. A crowded menu bar fills from the right
    /// edge leftward, and an item that does not fit is pushed past the notch
    /// into the app-menu area where it cannot be seen, so the default is the
    /// narrowest useful form.
    enum MenuBarStyle: String, CaseIterable {
        case iconOnly
        case iconAndPercent
        case iconAndWatts

        var title: String {
            switch self {
            case .iconOnly: return "Icon Only"
            case .iconAndPercent: return "Icon and Percentage"
            case .iconAndWatts: return "Icon and Watts"
            }
        }
    }

    @Published var menuBarStyle: MenuBarStyle {
        didSet { defaults.set(menuBarStyle.rawValue, forKey: "menuBarStyle") }
    }
    /// A battery with its level in place of the app's own icon.
    @Published var showsBatteryIcon: Bool {
        didSet { defaults.set(showsBatteryIcon, forKey: "showsBatteryIcon") }
    }

    /// Whether the panel follows the system between light and dark.
    enum Theme: String, CaseIterable {
        case system, light, dark

        var title: String {
            switch self {
            case .system: return "Match System"
            case .light: return "Light"
            case .dark: return "Dark"
            }
        }
    }
    @Published var theme: Theme {
        didSet { defaults.set(theme.rawValue, forKey: "theme") }
    }

    /// Sections of the panel left open, none to begin with, and how the history was last viewed.
    @Published var openSections: PanelSections {
        didSet { defaults.set(openSections.rawValue, forKey: "openSections") }
    }
    /// Which sections the menu-bar panel shows below the runtime, in order. None
    /// to begin with: everything is in the window.
    @Published var panelSections: [PanelSections] {
        didSet { defaults.set(panelSections.map(\.rawValue), forKey: "panelSections") }
    }
    @Published var historyWindow: PowerHistory.Window {
        didSet { defaults.set(historyWindow.rawValue, forKey: "historyWindow") }
    }
    @Published var hiddenSeries: Set<HistorySeries> {
        didSet { defaults.set(hiddenSeries.map(\.rawValue).sorted(), forKey: "hiddenSeries") }
    }

    /// How the fan was last set. The helper forgets it when the app quits, so the
    /// app asks again at the next launch.
    @Published var fan: FanPreferences {
        didSet { if let data = try? JSONEncoder().encode(fan) { defaults.set(data, forKey: "fan") } }
    }

    private let defaults = UserDefaults.standard

    private init() {
        let t = defaults.double(forKey: "chargeTarget")
        let f = defaults.double(forKey: "resumeFloor")
        chargeTarget = t > 0 ? t : 0.80
        // Alerts used to be always on, with a floor at 75%: far too early to
        // be worth an interruption. Turning them on starts from a useful one.
        let choseAlerts = defaults.object(forKey: "chargeAlerts") != nil
        resumeFloor = f > 0 && choseAlerts ? f : 0.20
        chargeAlerts = defaults.bool(forKey: "chargeAlerts")
        showsBatteryIcon = defaults.bool(forKey: "showsBatteryIcon")
        menuBarStyle = MenuBarStyle(rawValue: defaults.string(forKey: "menuBarStyle") ?? "")
            ?? .iconOnly
        theme = Theme(rawValue: defaults.string(forKey: "theme") ?? "") ?? .system
        openSections = PanelSections(rawValue: defaults.integer(forKey: "openSections"))
        panelSections = (defaults.array(forKey: "panelSections") as? [Int] ?? []).map(PanelSections.init(rawValue:))
        historyWindow = (defaults.object(forKey: "historyWindow") as? Int)
            .flatMap(PowerHistory.Window.init(rawValue:)) ?? .oneHour
        fan = defaults.data(forKey: "fan")
            .flatMap { try? JSONDecoder().decode(FanPreferences.self, from: $0) } ?? FanPreferences()
        hiddenSeries = Set((defaults.stringArray(forKey: "hiddenSeries") ?? [])
            .compactMap(HistorySeries.init(rawValue:)))
    }

    /// Markers are clamped so the floor always stays below the target.
    func setTarget(_ v: Double) {
        chargeTarget = min(1.0, max(0.20, v))
        if resumeFloor > chargeTarget - 0.02 { resumeFloor = max(0.05, chargeTarget - 0.02) }
        requestNotificationsOnce()
    }

    func setFloor(_ v: Double) {
        resumeFloor = min(chargeTarget - 0.02, max(0.05, v))
        requestNotificationsOnce()
    }

    /// Asked the first time a marker is moved or a charge limit is in force, so a
    /// user who never touches either is never prompted.
    func requestNotificationsOnce() {
        guard !askedForNotifications else { return }
        askedForNotifications = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    // MARK: launch at login

    var launchAtLogin: Bool {
        SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("WattDrop: could not change login item: \(error)")
        }
    }
}

/// Watches the charge level and posts a notification when it crosses a marker.
@MainActor
final class MarkerWatcher {
    private var lastPercent: Double?

    func check(_ s: PowerSnapshotLike, settings: Settings) {
        defer { lastPercent = s.percent }
        guard settings.chargeAlerts, let previous = lastPercent else { return }
        let target = settings.chargeTarget * 100
        let floor = settings.resumeFloor * 100

        if previous < target, s.percent >= target, s.externalConnected {
            Notifier.post("Charge target reached", "The battery is at \(Int(s.percent))%.")
        }
        if previous > floor, s.percent <= floor, !s.externalConnected {
            Notifier.post("Below your floor", "The battery has dropped to \(Int(s.percent))%.")
        }
    }
}

enum Notifier {
    static func post(_ title: String, _ body: String) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(
                identifier: UUID().uuidString, content: content, trigger: nil
            ))
        }
    }
}

/// Minimal surface the watcher needs, so it can be exercised without IOKit.
protocol PowerSnapshotLike {
    var percent: Double { get }
    var externalConnected: Bool { get }
}
extension PowerSnapshot: PowerSnapshotLike {}
