import Foundation
import WattDropKit
import ServiceManagement
import SwiftUI
import UserNotifications

/// User-adjustable state, persisted in `UserDefaults`.
@MainActor
final class Settings: ObservableObject {
    static let shared = Settings()

    static let panelWidth: CGFloat = 340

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
        offerStayAwake()
    }

    /// A control is of no use where nobody finds it, so this one section starts
    /// out in the panel, once. Whoever takes it out does not get it back.
    private func offerStayAwake() {
        guard !defaults.bool(forKey: "offeredStayAwake") else { return }
        defaults.set(true, forKey: "offeredStayAwake")
        panelSections = PanelLayout.adding(.stayAwake, to: panelSections)
        openSections.insert(.stayAwake)
        // Changes made while an object is being set up are not stored by it.
        defaults.set(panelSections.map(\.rawValue), forKey: "panelSections")
        defaults.set(openSections.rawValue, forKey: "openSections")
    }

    /// Asked the first time a charge limit is in force, or a session of Stay Awake
    /// that a low battery may end, so that whoever uses neither is never prompted.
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
