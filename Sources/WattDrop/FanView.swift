import WattDropKit
import SwiftUI

/// The words for everything the fan can be doing.
enum FanText {
    static func speed(_ rpm: Double?) -> String {
        rpm.map(HardwareFormat.fan(rpm:)) ?? "\u{2013}"
    }

    static func temperature(_ celsius: Double?) -> String {
        celsius.map(degrees) ?? "\u{2013}"
    }

    static func degrees(_ celsius: Double) -> String { String(format: "%.0f\u{00B0}C", celsius) }

    static func mode(_ mode: FanPreferences.Mode) -> String {
        switch mode {
        case .automatic: "Auto"
        case .fixed: "Fixed"
        case .curve: "Curve"
        }
    }

    static func note(_ note: FanStatus.Note) -> String {
        switch note {
        case .protecting: "The Mac is hot, so WattDrop is running the fan faster than you asked."
        case .belowCurve: "The Mac is cooler than the first point of your curve, so macOS decides for now."
        case .sensorsUnreadable: "The temperature sensors cannot be read, so WattDrop leaves the fan to macOS."
        case .takenByAnotherProgram: "Another program changed the fan, so WattDrop let go of it."
        case .writeFailed: "The Mac refused the last command. The fan may not be doing what you chose."
        }
    }
}

/// Another program that would fight over the fan. Two at once undo each
/// other's commands.
enum OtherFanProgram {
    static var isInstalled: Bool {
        FileManager.default.fileExists(
            atPath: "/Library/LaunchDaemons/com.crystalidea.macsfancontrol.smcwrite.plist")
    }
}

/// The fan's page in the window. Reads without the helper, commands with it.
///
/// `rpm`, `hottest` and `limits` are read by the app itself. What is in force
/// is only ever what the helper reports.
struct FanPage: View {
    @ObservedObject var helper: HelperModel
    let rpm: Double?
    /// Every fan's, where there are two. The first is the one above.
    var speeds: [Double] = []
    let hottest: Double?
    let limits: FanLimits?
    @Binding var saved: FanPreferences
    var hasOtherProgram = OtherFanProgram.isInstalled
    /// For renders, which cannot click one.
    var selectedPoint: Int?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.isRenderedOffscreen) private var isRenderedOffscreen
    /// Commands not answered yet. Until they are, what is in force is old news.
    @State private var unanswered = 0
    @State private var isOfferingHelper = false
    /// Once is enough for each visit to the page. The notice stays.
    @State private var hasOfferedHelper = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            figures
            if let limits {
                FanModePicker(mode: saved.mode, choose: choose)
                notices
                settings(limits)
            } else {
                FanNotice(symbol: "questionmark.circle",
                          text: "This Mac reports no fan that WattDrop can read. It may not have one.")
            }
            if limits != nil || helper.problem != nil { footer }
        }
        .frame(maxWidth: 560, alignment: .leading)
        .task { await helper.refreshFan() }
        .alert("Controlling the fan needs the helper", isPresented: $isOfferingHelper) {
            Button(helper.state == .outdated ? "Update\u{2026}" : "Install\u{2026}", action: install)
            Button("Not Now", role: .cancel) {}
        } message: {
            Text((helper.state == .outdated
                    ? "The one installed belongs to another version of WattDrop. "
                    : "It is a small program with administrator rights. ")
                + "macOS asks for your password. Until then your choice is kept, but macOS controls the fan.")
        }
    }

    // MARK: - what the fan is doing

    private var figures: some View {
        let shown = speeds.isEmpty ? [rpm].compactMap { $0 } : speeds
        return VStack(spacing: 10) {
            if !shown.isEmpty {
                HStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { index, speed in
                        VStack(spacing: 4) {
                            FanDial(rpm: speed, limits: limits, size: 128, isLive: !isRenderedOffscreen)
                            Text(speed < 1 ? "Standing still" : FanText.speed(speed))
                                .font(.system(size: 17, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(Palette(scheme).label)
                            Text(shown.count > 1 ? "Fan \(index + 1)" : "fan speed now")
                                .font(.system(size: 11))
                                .foregroundStyle(Palette(scheme).muted)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.vertical, 14)
                .background(RoundedRectangle(cornerRadius: Ref.cardRadius, style: .continuous)
                    .fill(Palette(scheme).surface(.neutral)))
            }
            HStack(spacing: 10) {
                FanFigure(value: FanText.temperature(hottest), caption: "hottest CPU or GPU sensor")
                FanFigure(value: inForce.value, caption: inForce.caption)
            }
        }
    }

    private var inForce: (value: String, caption: String) {
        switch helper.state {
        case .missing: return ("Read only", "until the helper is installed")
        case .outdated: return ("Read only", "until the helper is updated")
        case .silent: return ("Read only", "the helper does not answer")
        case .unknown, .working: return ("\u{2013}", "in force")
        case .ready:
            guard let fan = helper.fan else { return ("\u{2013}", "in force") }
            let target = fan.target.map { ", asking for \(FanText.speed($0))" } ?? ""
            return (FanText.mode(fan.command.mode), "in force" + (fan.command == .automatic ? "" : target))
        }
    }

    /// The choice on the page is not what the fan is doing.
    private var isNotInForce: Bool {
        guard helper.isReady, unanswered == 0, let fan = helper.fan else { return false }
        return fan.command.mode != saved.mode
    }

    @ViewBuilder private var notices: some View {
        switch helper.state {
        case .ready:
            if let note = helper.fan?.note {
                FanNotice(symbol: symbol(note), text: FanText.note(note), tone: note == .belowCurve ? nil : .device,
                          button: remedy(note)) { send(saved) }
            } else if isNotInForce {
                FanNotice(symbol: "exclamationmark.triangle", text: "Your choice is not in force.", tone: .device,
                          button: "Apply") { send(saved) }
            }
        case .missing:
            FanNotice(symbol: "lock",
                      text: "Controlling the fan takes a small helper with administrator rights, installed once "
                          + "with your password. What you set here is kept, but not used until then.",
                      button: "Install Helper\u{2026}", action: install)
        case .outdated:
            FanNotice(symbol: "arrow.triangle.2.circlepath",
                      text: "The installed helper belongs to another version of WattDrop. "
                          + "What you set here is kept, but not used until it is updated.",
                      button: "Update Helper\u{2026}", action: install)
        case .silent:
            FanNotice(symbol: "exclamationmark.triangle",
                      text: "The helper is installed but does not answer, so macOS controls the fan. "
                          + "WattDrop keeps trying. If it stays like this, install it again.",
                      tone: .device, button: "Install Again\u{2026}", action: install)
        case .working:
            FanNotice(symbol: "hourglass", text: "The helper is being installed or removed. macOS may be asking for your password.")
        case .unknown:
            FanNotice(symbol: "hourglass", text: "Looking for the helper\u{2026}")
        }
    }

    /// Having let go, WattDrop does not ask for the fan again by itself.
    private func remedy(_ note: FanStatus.Note) -> String? {
        if note == .takenByAnotherProgram { return saved.mode == .automatic ? nil : "Take It Back" }
        return isNotInForce ? "Try Again" : nil
    }

    private func symbol(_ note: FanStatus.Note) -> String {
        switch note {
        case .protecting: "thermometer.high"
        case .belowCurve: "info.circle"
        case .sensorsUnreadable, .takenByAnotherProgram, .writeFailed: "exclamationmark.triangle"
        }
    }

    // MARK: - each mode's settings

    private func settings(_ limits: FanLimits) -> some View {
        Group {
            switch saved.mode {
            case .automatic:
                HStack(spacing: 10) {
                    Image(systemName: "fanblades").foregroundStyle(Palette(scheme).muted)
                    Text("Controlled by macOS").foregroundStyle(Palette(scheme).label)
                }
                .font(.system(size: 13))
                .accessibilityElement(children: .combine)
            case .fixed:
                FanSpeedControl(speed: saved.speed(for: limits), limits: limits, rpm: rpm, hottest: hottest) { speed in
                    change { $0.fixedRPM = speed }
                }
            case .curve:
                FanCurveEditor(curve: saved.curve(for: limits), limits: limits, rpm: rpm, hottest: hottest,
                               selected: selectedPoint) { curve in
                    change { $0.curve = curve == .standard(limits) ? nil : curve }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Ref.cardRadius, style: .continuous)
            .fill(Palette(scheme).surface(.neutral)))
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 5) {
            if saved.mode != .automatic {
                Text("Above \(FanText.degrees(FanSafety.begins)) WattDrop raises the speed by itself, "
                    + "up to full speed at \(FanText.degrees(FanSafety.full)).")
            }
            Text("When WattDrop quits, the fan goes back to macOS.")
            if hasOtherProgram {
                Text("Macs Fan Control is installed too. Do not control the fan with both at once.")
            }
            if let problem = helper.problem {
                Text("The helper reported a problem: \(problem)").foregroundStyle(Palette(scheme).label)
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(Palette(scheme).muted)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - commands

    private func choose(_ mode: FanPreferences.Mode) {
        change { next in
            next.mode = mode
            if mode == .fixed, next.fixedRPM == nil, let limits { next.fixedRPM = next.speed(for: limits, now: rpm) }
        }
        if mode != .automatic, helper.state == .missing || helper.state == .outdated, !hasOfferedHelper {
            hasOfferedHelper = true
            isOfferingHelper = true
        }
    }

    private func change(_ edit: (inout FanPreferences) -> Void) {
        var next = saved
        edit(&next)
        saved = next
        send(next)
    }

    private func send(_ preferences: FanPreferences) {
        guard helper.isReady, let command = preferences.command(for: limits) else { return }
        unanswered += 1
        Task {
            await helper.setFan(command)
            unanswered -= 1
        }
    }

    private func install() {
        Task {
            await helper.install()
            send(saved)
        }
    }
}

// MARK: - parts of the page

private struct FanFigure: View {
    let value: String
    let caption: String

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme)
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 17, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(palette.label)
            Text(caption)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(palette.muted)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Ref.cardRadius, style: .continuous).fill(palette.surface(.neutral)))
        .accessibilityElement(children: .combine)
    }
}

/// A line that explains something, and may offer to do something about it.
private struct FanNotice: View {
    let symbol: String
    let text: String
    /// Coloured only when it needs attention.
    var tone: Tone?
    var button: String?
    var action: () -> Void = {}

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme)
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tone.map(palette.text) ?? palette.muted)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(tone.map(palette.text) ?? palette.label)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let button { Button(button, action: action).fixedSize() }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Ref.cardRadius, style: .continuous)
            .fill(palette.surface(tone ?? .neutral)))
    }
}

/// Drawn by hand, like the history's, because the system's segmented control
/// is an AppKit view that offscreen rendering cannot show.
private struct FanModePicker: View {
    let mode: FanPreferences.Mode
    let choose: (FanPreferences.Mode) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(FanPreferences.Mode.allCases, id: \.self) { item in
                let isSelected = item == mode
                Button { if !isSelected { choose(item) } } label: {
                    Text(FanText.mode(item))
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background(Capsule().fill(.primary.opacity(isSelected ? 0.14 : 0)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(.primary.opacity(0.07)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Fan control")
    }
}

/// One speed whatever the temperature.
private struct FanSpeedControl: View {
    let speed: Double
    let limits: FanLimits
    let rpm: Double?
    let hottest: Double?
    let commit: (Double) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var draft: Double?
    @State private var isSliding = false
    @State private var settling = Settling()
    /// How fast the fan was before it was told to do this. Without it the
    /// warning would go away as soon as the fan had obeyed.
    @State private var before: Double?

    var body: some View {
        let shown = draft ?? speed
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(spacing: 2) {
                    Slider(value: Binding(get: { shown }, set: slide), in: limits.minimum...limits.maximum) {
                        Text("Fan speed")
                    } onEditingChanged: { editing in
                        isSliding = editing
                        if !editing, let draft { settle(draft) }
                    }
                    .labelsHidden()
                    .accessibilityValue("\(String(format: "%.0f", shown)) revolutions per minute")
                    HStack {
                        Text(FanText.speed(limits.minimum))
                        Spacer()
                        Text(FanText.speed(limits.maximum))
                    }
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(Palette(scheme).muted)
                    .accessibilityHidden(true)
                }
                NumberField(value: shown, unit: "rpm", label: "Exact fan speed", width: 56) { settle(limits.clamp($0)) }
                Button("Max") { settle(limits.maximum) }
                    .accessibilityLabel("Maximum speed")
                    .disabled(shown == limits.maximum)
            }
            if let fastest, let hottest, FanAdvice.slowsHotMac(chosen: shown, rpm: fastest, hottest: hottest) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                    Text("Slower than the \(FanText.speed(fastest)) the fan was at, while the hottest "
                        + "sensor reads \(FanText.degrees(hottest)). The Mac may get hotter and slow down.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 12))
                .foregroundStyle(Palette(scheme).text(.device))
                .accessibilityElement(children: .combine)
            }
        }
        .onAppear { before = rpm }
        .onChange(of: hottest) { if (hottest ?? 0) <= FanAdvice.hot { before = nil } }
        .onDisappear { settling.finish() }
    }

    private var fastest: Double? { [rpm, before].compactMap { $0 }.max() }

    private func slide(to value: Double) {
        let snapped = limits.snapped(value)
        draft = snapped
        // The keyboard and VoiceOver move the slider without a beginning or an end.
        if !isSliding { settling.start { settle(snapped) } }
    }

    private func settle(_ chosen: Double) {
        settling.cancel()
        draft = nil
        before = fastest
        if chosen != speed { commit(chosen) }
    }
}

// MARK: - the panel's row

/// The fan in one line of the menu-bar panel. `status` is nil without the
/// helper, and then nothing is said about who controls the fan.
struct FanRow: View {
    let rpm: Double?
    /// Every fan's, where there are two.
    var speeds: [Double] = []
    let hottest: Double?
    let status: FanStatus?
    let s: Scale
    /// Called with true for full speed and false for Apple's control. Nil where
    /// the fan can only be read.
    var onChoose: ((Bool) -> Void)?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.stage) private var stage

    /// Nil on a curve or at another speed, which are chosen in the window.
    private var isAtFullSpeed: Bool? {
        switch status?.command {
        case .automatic: return false
        case .fixed(let rpm): return rpm == status?.limits?.maximum ? true : nil
        case .curve, nil: return nil
        }
    }

    private func choice(_ title: String, _ isFull: Bool, _ onChoose: @escaping (Bool) -> Void) -> some View {
        let palette = Palette(scheme), isChosen = isAtFullSpeed == isFull
        return Button { onChoose(isFull) } label: {
            Text(title)
                .font(.system(size: s(Ref.nodeCaption), weight: isChosen ? .semibold : .regular))
                .foregroundStyle(isChosen ? palette.label : palette.muted)
                .padding(.horizontal, s(7))
                .frame(height: s(18))
                .background(isChosen ? palette.barEdge : .clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(isFull ? "Full speed until you choose Auto or quit WattDrop." : "macOS controls the fan.")
        .accessibilityLabel(isFull ? "Fan at full speed" : "Fan controlled by macOS")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private var isLive: Bool { if case .open = stage { return true } else { return false } }

    var body: some View {
        VStack(spacing: s(4)) {
            let shown = speeds.isEmpty ? [rpm].compactMap { $0 } : speeds
            if !shown.isEmpty {
                HStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, speed in
                        HStack(spacing: s(9)) {
                            FanDial(rpm: speed, limits: status?.limits, size: s(58), isLive: isLive)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(String(format: "%.0f", speed))
                                    .font(.system(size: s(16), weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(Palette(scheme).label)
                                Text("rpm").font(.system(size: s(Ref.nodeCaption))).foregroundStyle(Palette(scheme).muted)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, s(4))
                .frame(width: s(Ref.contentWidth))
                .accessibilityHidden(true)      // the line below says it
            }
            line
        }
    }

    private var line: some View {
        let palette = Palette(scheme)
        return HStack(spacing: s(Ref.rowIconGap)) {
            Image(systemName: "fanblades")
                .font(.system(size: s(Ref.rowFontSize)))
                .foregroundStyle(palette.muted)
                .frame(width: s(Ref.rowIcon), height: s(Ref.rowIcon))
                .accessibilityHidden(true)
            // The heading says it already, and the buttons need the room.
            if onChoose == nil || status == nil {
                Text("Fan")
                    .font(.system(size: s(Ref.rowFontSize)))
                    .foregroundStyle(palette.label)
            }
            if let status, onChoose == nil || isAtFullSpeed == nil {
                Text(FanText.mode(status.command.mode))
                    .font(.system(size: s(Ref.nodeCaption)))
                    .foregroundStyle(palette.muted)
            }
            if let onChoose, status != nil {
                HStack(spacing: 0) {
                    choice("Auto", false, onChoose)
                    choice("Max", true, onChoose)
                }
                .background(palette.bar(hovered: false), in: Capsule())
                .overlay(Capsule().strokeBorder(palette.barEdge, lineWidth: 1))
            }
            Spacer(minLength: 0)
            Text("CPU/GPU")
                .font(.system(size: s(Ref.nodeCaption)))
                .foregroundStyle(palette.muted)
                .accessibilityHidden(true)
            Text(FanText.temperature(hottest))
                .font(.system(size: s(Ref.rowFontSize)))
                .foregroundStyle(palette.muted)
                .accessibilityLabel("hottest CPU or GPU sensor \(FanText.temperature(hottest))")
            Text(FanText.speed(rpm))
                .font(.system(size: s(Ref.rowFontSize), weight: .semibold))
                .foregroundStyle(palette.label)
                .fixedSize()
                .frame(minWidth: s(58), alignment: .trailing)
        }
        .monospacedDigit()
        .lineLimit(1)
        .padding(.horizontal, s(Ref.rowInset))
        .frame(width: s(Ref.contentWidth), height: s(Ref.rowHeight))
        .contentShape(Rectangle())
        .help(status?.note.map(FanText.note) ?? "Fan speed, and the hottest CPU or GPU sensor.")
        .accessibilityElement(children: onChoose == nil ? .combine : .contain)
    }
}
