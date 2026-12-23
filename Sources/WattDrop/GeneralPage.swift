import WattDropKit
import SwiftUI

/// How the app looks and starts, the helper, and who made it.
struct GeneralPage: View {
    @ObservedObject var helper: HelperModel
    @Binding var theme: Settings.Theme
    @Binding var chargeAlerts: Bool
    /// Asks the system each time: it can be changed in System Settings too.
    private let launchAtLogin: () -> Bool
    private let setLaunchAtLogin: (Bool) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var launches = false
    /// The system did not do as asked.
    @State private var launchRefused = false
    @State private var showsAbout: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `showsAbout` is where the page starts from, for renders.
    init(helper: HelperModel, theme: Binding<Settings.Theme>, chargeAlerts: Binding<Bool>,
         launchAtLogin: @escaping () -> Bool = { false }, setLaunchAtLogin: @escaping (Bool) -> Void = { _ in },
         showsAbout: Bool = false) {
        self.helper = helper
        _theme = theme
        _chargeAlerts = chargeAlerts
        self.launchAtLogin = launchAtLogin
        self.setLaunchAtLogin = setLaunchAtLogin
        _showsAbout = State(initialValue: showsAbout)
    }

    var body: some View {
        // It is the last thing on the page, so what opens may be out of sight.
        ScrollViewReader { scroll in
            page.onChange(of: showsAbout) {
                if showsAbout { withAnimation(animation) { scroll.scrollTo(Self.aboutID, anchor: .bottom) } }
            }
        }
        .onAppear { launches = launchAtLogin() }
    }

    private static let aboutID = "about"
    private var animation: Animation? { reduceMotion ? nil : .easeOut(duration: 0.18) }

    private var page: some View {
        PageScaffold(title: "General") { _ in
            PageCard {
                PageRow(title: "Theme") {
                    Picker("Theme", selection: $theme) {
                        ForEach(Settings.Theme.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                PageDivider()
                PageRow(title: "Launch at login", caption: launchRefused
                    ? "macOS did not allow it. Look in System Settings, General, Login Items." : nil) {
                    Toggle("Launch at login", isOn: Binding(get: { launches }, set: setLaunches)).switchStyle()
                }
                PageDivider()
                PageRow(title: "Charge alerts",
                        caption: "Puts two marks on the battery bar, and tells you when the charge crosses one.") {
                    Toggle("Charge alerts", isOn: $chargeAlerts).switchStyle()
                }
            }
            PageSection(title: "Helper") { HelperCard(helper: helper) }
            aboutCard.id(Self.aboutID)
        }
    }

    private func setLaunches(_ on: Bool) {
        setLaunchAtLogin(on)
        launches = launchAtLogin()
        launchRefused = launches != on
    }

    private var aboutCard: some View {
        let palette = Palette(scheme)
        return PageCard {
            Button { withAnimation(animation) { showsAbout.toggle() } } label: {
                PageRow(title: "About") {
                    Image(systemName: "chevron.down")
                        .font(.system(size: Ref.sectionChevron, weight: .semibold))
                        .foregroundStyle(palette.muted)
                        .rotationEffect(.degrees(showsAbout ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("About")
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(showsAbout ? "expanded" : "collapsed")
            .accessibilityAction { showsAbout.toggle() }
            if showsAbout {
                PageDivider()
                about.padding(.vertical, 10)
            }
        }
    }

    private var about: some View {
        let palette = Palette(scheme)
        return VStack(alignment: .leading, spacing: 4) {
            Text("WattDrop \(Self.version)").foregroundStyle(palette.label)
            Text("Based on [PowerFlow](https://github.com/dylansantwani/powerflow) by Dylan, MIT license.")
            Text("""
                Sensor names from [Stats](https://github.com/exelban/stats) by exelban, \
                [aurora-silicon](https://github.com/aurora-silicon/linux), \
                [mac-temp-sensor-analysis](https://github.com/MiikaLaurila/mac-temp-sensor-analysis) \
                by MiikaLaurila and [pastecheck](https://github.com/Justaboringname/pastecheck) \
                by Justaboringname, MIT license.
                """)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: PageStyle.body))
        .foregroundStyle(palette.muted)
    }

    /// Missing when the binary runs outside its bundle.
    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "(development)"
    }
}

/// What the helper is, whether it is there, and the way to change that.
private struct HelperCard: View {
    @ObservedObject var helper: HelperModel

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme)
        PageCard {
            PageRow(title: status, caption: statusNote) { buttons }
            PageDivider()
            VStack(alignment: .leading, spacing: 8) {
                Text("A small program that runs as administrator, for the few things macOS allows no app to do:")
                    .foregroundStyle(palette.label)
                VStack(alignment: .leading, spacing: 5) {
                    ability("fanblades", "set the fan speed")
                    ability("battery.75percent", "hold the battery at the limit you choose")
                    ability("cpu", "measure system processes, the whole CPU and thermal throttling")
                }
                Text("Without it, WattDrop only reads and changes nothing on your Mac. Removing it gives the "
                    + "fan back to macOS and restores the charge limit you had before.")
                    .foregroundStyle(palette.muted)
            }
            .font(.system(size: PageStyle.body))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 10)
            if let problem = helper.problem {
                PageDivider()
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: PageStyle.body))
                    .foregroundStyle(palette.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 10)
            }
        }
    }

    private func ability(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(Palette(scheme).muted)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(text).foregroundStyle(Palette(scheme).label)
        }
    }

    private var status: String {
        switch helper.state {
        case .unknown: "Looking for the helper\u{2026}"
        case .missing: "Not installed"
        case .outdated: "Installed, from another version of WattDrop"
        case .silent: "Installed, but not answering"
        case .ready: "Installed and running"
        case .working: "Working\u{2026}"
        }
    }

    private var statusNote: String? {
        switch helper.state {
        case .missing: "Installing it asks for your password once."
        case .outdated: "Nothing can be controlled until it is updated, which asks for your password."
        case .silent: "WattDrop keeps trying. If it stays like this, install it again or remove it."
        case .unknown, .ready, .working: nil
        }
    }

    @ViewBuilder private var buttons: some View {
        HStack(spacing: 8) {
            switch helper.state {
            case .unknown, .working:
                ProgressView().controlSize(.small)
            case .missing:
                Button("Install\u{2026}") { Task { await helper.install() } }
            case .outdated:
                Button("Remove\u{2026}") { Task { await helper.uninstall() } }
                Button("Update\u{2026}") { Task { await helper.install() } }
            case .silent:
                Button("Remove\u{2026}") { Task { await helper.uninstall() } }
                Button("Install Again\u{2026}") { Task { await helper.install() } }
            case .ready:
                Button("Remove\u{2026}") { Task { await helper.uninstall() } }
            }
        }
    }
}
