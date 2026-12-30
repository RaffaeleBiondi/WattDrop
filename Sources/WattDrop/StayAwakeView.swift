import AppKit
import UniformTypeIdentifiers
import WattDropKit
import SwiftUI

/// Lengths one press away.
private enum Presets {
    static let all: [StayAwakeLength] = [.minutes(30), .minutes(60), .minutes(120), .minutes(300), .untilStopped]
    /// For the menu of the menu-bar item, which has room for words.
    static func title(_ length: StayAwakeLength) -> String {
        switch length {
        case .untilStopped: "Until You Stop It"
        case .minutes(let m) where m < 60: "For \(m) Minutes"
        case .minutes(60): "For 1 Hour"
        case .minutes(let m): "For \(m / 60) Hours"
        }
    }
}

/// The section in the panel.
struct StayAwakeRow: View {
    @ObservedObject var model: StayAwakeModel
    let s: Scale
    var isLive = true
    /// Without it the lid cannot be chosen here, and the page says why.
    var hasHelper = true
    var onOpenPage: () -> Void = {}

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: s(8)) {
            HStack(spacing: s(14)) {
                StayAwakeDialView(model: model, size: s(116), isLive: isLive)
                StayAwakeControls(model: model, s: s)
            }
            Grid(horizontalSpacing: s(6), verticalSpacing: s(6)) {
                GridRow {
                    OptionPill(symbol: "display", title: "Display on", isOn: model.rules.keepsDisplayOn, s: s) {
                        model.rules.keepsDisplayOn.toggle()
                    }
                    .help("Whether the display stays on too, or goes dark while the Mac works on")
                    OptionPill(symbol: "laptopcomputer", title: "Lid closed",
                               isOn: hasHelper && model.rules.worksWithLidClosed, s: s) {
                        if hasHelper { model.rules.worksWithLidClosed.toggle() } else { onOpenPage() }
                    }
                    .help("Whether the Mac works on with the lid closed. The display goes dark")
                }
                GridRow {
                    OptionPill(symbol: "battery.25percent", title: floorTitle,
                               isOn: model.rules.batteryFloor != nil, s: s) {
                        model.rules.batteryFloor = model.rules.batteryFloor == nil ? 20 : nil
                    }
                    .help("Lets the Mac sleep when the battery runs low")
                    OptionPill(symbol: "wand.and.stars", title: "Conditions", isOn: hasConditions, s: s, action: onOpenPage)
                        .help("Stay awake by itself while an app is open, plugged in, or with a display")
                }
            }
        }
        .padding(s(Ref.rowInset))
        .frame(width: s(Ref.contentWidth))
    }

    private var floorTitle: String { model.rules.batteryFloor.map { "Stop at \($0)%" } ?? "Any charge" }

    private var hasConditions: Bool {
        model.rules.whilePluggedIn || model.rules.withExternalDisplay || !model.rules.apps.isEmpty
    }
}

/// What is going on, the usual lengths, and the way to start and stop.
struct StayAwakeControls: View {
    @ObservedObject var model: StayAwakeModel
    let s: Scale

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme)
        VStack(alignment: .leading, spacing: s(9)) {
            VStack(alignment: .leading, spacing: s(1)) {
                Text(title)
                    .font(.system(size: s(Ref.runtimeFontSize), weight: .semibold))
                    .foregroundStyle(palette.label)
                Text(caption)
                    .font(.system(size: s(Ref.runtimeCaptionSize)))
                    .foregroundStyle(palette.muted)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            HStack(spacing: s(4)) {
                ForEach(Presets.all, id: \.short) { length in
                    PresetChip(title: length.short, isOn: isChosen(length), s: s) { model.choose(length) }
                        .accessibilityLabel(Presets.title(length))
                }
            }
            HStack(spacing: s(5)) {
                StepButton(symbol: "minus", name: "5 minutes less", s: s) { model.add(minutes: -5) }
                StartButton(isOn: model.isOn, isDisabled: model.state.isBatteryLow, s: s, action: model.toggle)
                StepButton(symbol: "plus", name: "5 minutes more", s: s) { model.add(minutes: 5) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func isChosen(_ length: StayAwakeLength) -> Bool {
        switch model.state.hold {
        case nil: return model.length == length
        case .condition: return false
        case .session(let session):
            return session.end.map { $0.timeIntervalSince(session.start) } == length.seconds
        }
    }

    private var title: String {
        if model.state.isBatteryLow { return "Battery is low" }
        return model.isOn ? "Staying awake" : "The Mac can sleep"
    }

    private var caption: String {
        if model.hasFailed { return "macOS refused. Try again." }
        if model.state.isBatteryLow { return "Plug in to stay awake" }
        if let note = StayAwakeText.note(model.state.hold) { return note }
        return "Turn the ring, then start"
    }
}

private struct PresetChip: View {
    let title: String
    let isOn: Bool
    let s: Scale
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        let palette = Palette(scheme)
        let shape = RoundedRectangle(cornerRadius: s(6), style: .continuous)
        Button(action: action) {
            Text(title)
                .font(.system(size: s(Ref.runtimeCaptionSize), weight: isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? palette.text(.awake) : palette.label)
                .frame(maxWidth: .infinity)
                .frame(height: s(22))
                .background(isOn ? palette.surface(.awake) : palette.bar(hovered: isHovered), in: shape)
                .contentShape(shape)
        }
        .buttonStyle(SpringyButtonStyle())
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct StepButton: View {
    let symbol: String
    let name: String
    let s: Scale
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        let palette = Palette(scheme)
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: s(10), weight: .semibold))
                .foregroundStyle(palette.label)
                .frame(width: s(26), height: s(26))
                .background(palette.bar(hovered: isHovered), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(SpringyButtonStyle())
        .buttonRepeatBehavior(.enabled)
        .onHover { isHovered = $0 }
        .help(name)
        .accessibilityLabel(name)
    }
}

private struct StartButton: View {
    let isOn: Bool
    let isDisabled: Bool
    let s: Scale
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        let palette = Palette(scheme)
        let shape = RoundedRectangle(cornerRadius: s(13), style: .circular)
        Button(action: action) {
            Text(isOn ? "Stop" : "Start")
                .font(.system(size: s(Ref.rowFontSize), weight: .semibold))
                .foregroundStyle(isOn ? palette.label : .white)
                .frame(maxWidth: .infinity)
                .frame(height: s(26))
                .background(isOn ? palette.bar(hovered: isHovered) : Color(Tone.awake.pillBase), in: shape)
                .overlay(shape.strokeBorder(isOn ? palette.barEdge : .white.opacity(isHovered ? 0.35 : 0), lineWidth: 1))
                .contentShape(shape)
        }
        .buttonStyle(SpringyButtonStyle())
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.5 : 1)
        .onHover { isHovered = $0 }
    }
}

private struct OptionPill: View {
    let symbol: String
    let title: String
    let isOn: Bool
    let s: Scale
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        let palette = Palette(scheme)
        let shape = RoundedRectangle(cornerRadius: s(Ref.rowRadius), style: .continuous)
        Button(action: action) {
            HStack(spacing: s(4)) {
                Image(systemName: symbol).font(.system(size: s(10)))
                Text(title).font(.system(size: s(Ref.nodeCaption), weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(isOn ? palette.text(.awake) : palette.muted)
            .frame(maxWidth: .infinity)
            .frame(height: s(24))
            .background(isOn ? palette.surface(.awake) : palette.bar(hovered: isHovered), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(SpringyButtonStyle())
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - page

/// The page in the window: the same dial, the exact time, and what keeps the
/// Mac awake without being asked each time.
struct StayAwakePage: View {
    @ObservedObject var model: StayAwakeModel
    @ObservedObject var helper: HelperModel
    /// Everything that prevents sleep now, WattDrop included.
    let awake: [AwakeRow]
    let width: CGFloat

    @Environment(\.colorScheme) private var scheme
    @State private var until = Date(timeIntervalSinceNow: 3600)

    var body: some View {
        VStack(alignment: .leading, spacing: PageStyle.sectionGap) {
            HStack(spacing: 26) {
                StayAwakeDialView(model: model, size: 190, isLive: model.isPageVisible)
                StayAwakeControls(model: model, s: Scale(panelWidth: Ref.width * 1.15))
                    .frame(maxWidth: 270)
            }
            .padding(.vertical, 4)
            PageSection(title: "Length") { length }
            PageSection(title: "Meanwhile") {
                options
                HelperNeededRow(helper: helper, task: "Working with the lid closed",
                                caption: "macOS lets no app ask for it, only an administrator")
            }
            PageSection(title: "Stay awake by itself") { conditions }
            PageSection(title: "Keeping the Mac awake now") {
                PageCard { AwakeView(rows: awake, s: Scale(panelWidth: Ref.width),
                              width: min(Self.maximumWidth, width) - PageStyle.cardInset * 2)
                        .padding(.vertical, 4) }
            }
        }
        .frame(maxWidth: Self.maximumWidth, alignment: .leading)
    }

    private static let maximumWidth: CGFloat = 560

    private var minutes: Int {
        if case .minutes(let minutes) = model.length { return minutes }
        return 0
    }

    private var length: some View {
        PageCard {
            PageRow(title: "Exactly", caption: model.length == .untilStopped ? "Until you stop it" : nil) {
                HStack(spacing: 12) {
                    Stepper("\(minutes / 60) h", value: part(60), in: 0...24).monospacedDigit()
                    Stepper("\(minutes % 60) min", value: part(1), in: 0...59).monospacedDigit()
                }
                .fixedSize()
            }
            PageDivider()
            PageRow(title: "Until a time", caption: "The next time the clock shows it") {
                HStack(spacing: 8) {
                    DatePicker("Until", selection: $until, displayedComponents: .hourAndMinute).labelsHidden()
                    Button(model.session == nil ? "Start" : "Change") {
                        if let end = Self.next(until) { model.start(until: end) }
                    }
                    .disabled(model.state.isBatteryLow)
                }
            }
        }
    }

    /// The hours or the minutes of the length, by what one of them is worth.
    private func part(_ unit: Int) -> Binding<Int> {
        Binding(get: { unit == 60 ? minutes / 60 : minutes % 60 }, set: { new in
            let total = unit == 60 ? new * 60 + minutes % 60 : minutes / 60 * 60 + new
            let range = StayAwakeLength.range
            model.choose(.minutes(min(range.upperBound, max(range.lowerBound, total))))
        })
    }

    static func next(_ time: Date, after now: Date = Date()) -> Date? {
        let calendar = Calendar.current
        return calendar.nextDate(after: now, matching: calendar.dateComponents([.hour, .minute], from: time),
                                 matchingPolicy: .nextTime)
    }

    private var options: some View {
        PageCard {
            PageRow(title: "Keep the display on", caption: "Off, it goes dark as usual and the Mac works on behind it") {
                Toggle("Keep the display on", isOn: $model.rules.keepsDisplayOn).switchStyle()
            }
            PageDivider()
            PageRow(title: StayAwakeText.lidTitle,
                    caption: StayAwakeText.lid(model.state, isHeld: helper.isLidHeld, problem: helper.lidProblem)) {
                Toggle(StayAwakeText.lidTitle, isOn: $model.rules.worksWithLidClosed).switchStyle()
                    .disabled(!helper.isReady)
            }
            PageDivider()
            PageRow(title: "Stop when the battery is low", caption: "Only while the cable is out") {
                Picker("Stop when the battery is low", selection: $model.rules.batteryFloor) {
                    ForEach(Self.floors, id: \.self) { Text(Self.title($0)).tag($0) }
                }
                .labelsHidden()
                .frame(minWidth: Self.floorWidth)
                .fixedSize()
            }
        }
    }

    private static let floors: [Int?] = [nil] + StayAwakeRules.floors
    private static let floorWidth = PageStyle.popUpWidth(floors.map(title))
    private static func title(_ floor: Int?) -> String { floor.map { "At \($0)%" } ?? "Never" }

    private var conditions: some View {
        PageCard {
            PageRow(title: "While plugged in") {
                Toggle("While plugged in", isOn: $model.rules.whilePluggedIn).switchStyle()
            }
            PageDivider()
            PageRow(title: "While an external display is connected") {
                Toggle("While an external display is connected", isOn: $model.rules.withExternalDisplay).switchStyle()
            }
            PageDivider()
            PageRow(title: "While an app is open",
                    caption: model.rules.apps.isEmpty ? "Such as a render, a download or a backup" : nil) {
                AddAppMenu(chosen: model.rules.apps) { model.rules.apps.append($0) }
            }
            ForEach(model.rules.apps) { app in
                AppRow(app: app, isOpen: model.state.situation.runningApps.contains(app.id)) {
                    model.rules.apps.removeAll { $0.id == app.id }
                }
            }
        }
    }
}

private struct AppRow: View {
    let app: StayAwakeApp
    let isOpen: Bool
    let remove: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme)
        HStack(spacing: 8) {
            Group {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.id) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
                } else {
                    Image(systemName: "app.dashed").foregroundStyle(palette.muted)
                }
            }
            .frame(width: 18, height: 18)
            Text(app.name).font(.system(size: PageStyle.body)).foregroundStyle(palette.label)
            if isOpen {
                Text("open").font(.system(size: PageStyle.caption)).foregroundStyle(palette.muted)
            }
            Spacer(minLength: 0)
            Button(action: remove) { Image(systemName: "minus.circle.fill").foregroundStyle(palette.muted) }
                .buttonStyle(.plain)
                .help("Remove \(app.name)")
                .accessibilityLabel("Remove \(app.name)")
        }
        .padding(.bottom, 9)
    }
}

/// The apps that are open, or any other from the disk.
private struct AddAppMenu: View {
    let chosen: [StayAwakeApp]
    let add: (StayAwakeApp) -> Void

    var body: some View {
        Menu("Add") {
            ForEach(open) { app in Button(app.name) { add(app) } }
            Divider()
            Button("Other\u{2026}", action: pick)
        }
        .fixedSize()
    }

    private var open: [StayAwakeApp] {
        var seen = Set(chosen.map(\.id))
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }
            .compactMap { app in
                guard let id = app.bundleIdentifier, seen.insert(id).inserted else { return nil }
                return StayAwakeApp(id: id, name: app.localizedName ?? id)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier,
              !chosen.contains(where: { $0.id == id }) else { return }
        add(StayAwakeApp(id: id, name: FileManager.default.displayName(atPath: url.path)
            .replacingOccurrences(of: ".app", with: "")))
    }
}

// MARK: - menu

/// The same from a right click on the menu-bar item.
@MainActor
final class StayAwakeMenu: NSObject {
    private let model: StayAwakeModel

    init(model: StayAwakeModel) { self.model = model }

    func item() -> NSMenuItem {
        if model.isOn {
            let note = StayAwakeText.note(model.state.hold).map { " (\($0))" } ?? ""
            let stop = NSMenuItem(title: "Stop Staying Awake" + note, action: #selector(stop), keyEquivalent: "")
            stop.target = self
            return stop
        }
        let holder = NSMenuItem(title: "Stay Awake", action: nil, keyEquivalent: "")
        let menu = NSMenu()
        for (index, length) in Presets.all.enumerated() {
            let item = NSMenuItem(title: Presets.title(length), action: #selector(start(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            menu.addItem(item)
        }
        holder.submenu = menu
        holder.isEnabled = !model.state.isBatteryLow
        return holder
    }

    @objc private func start(_ item: NSMenuItem) { model.start(Presets.all[item.tag]) }
    @objc private func stop() { model.stop() }
}
