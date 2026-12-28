import SwiftUI
import WattDropKit

/// The window's page about the battery: how far it charges, what it is doing
/// about it now, and how it is wearing.
///
/// Only the helper can set a limit. Without it the page still shows everything
/// that can be read, and offers to install it.
struct BatteryPage: View {
    static let width: CGFloat = 560
    /// Long enough for a second click on a stepper, short enough not to be noticed.
    private static let settling = Duration.milliseconds(400)
    private static let refresh = Duration.seconds(5)
    private static let lastKey = "lastChargeSettings"

    @ObservedObject var helper: HelperModel
    let snapshot: PowerSnapshot

    @State private var draft: ChargeDraft
    /// The draft would drain the battery and waits for a yes.
    @State private var isAsking = false
    /// The same for ending a full charge.
    @State private var isStopping = false
    /// Why the last request failed. Kept here because the next successful
    /// refresh clears the model's own.
    @State private var refusal: String?
    /// The status cannot say so while a full charge is paused for heat.
    @State private var askedForFull = false
    @State private var isDragging = false
    /// The controls have moved and not come to rest yet.
    @State private var pending: Task<Void, Never>?

    @Environment(\.colorScheme) private var scheme
    private var palette: Palette { Palette(scheme) }

    /// - Parameter proposed: settings waiting for a yes, for renders.
    init(helper: HelperModel, snapshot: PowerSnapshot, proposed: ChargeSettings? = nil) {
        self.helper = helper
        self.snapshot = snapshot
        _draft = State(initialValue: ChargeDraft(proposed ?? helper.charge?.settings, last: Self.last))
        _isAsking = State(initialValue: proposed != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            now
            helperRow
            limitCard
            healthCard
        }
        .frame(width: Self.width)
        .onChange(of: helper.charge?.settings) {
            // Not from under the pointer: an earlier change may only now be in.
            if !isDragging, !isAsking, pending == nil { reset() }
        }
        .onChange(of: helper.charge?.activity) { _, activity in
            if activity != .chargingToFullOnce, activity != .fullOnce, activity != .pausedForHeat { askedForFull = false }
            if !isFillingUp { isStopping = false }
        }
        .task {
            while !Task.isCancelled {
                await helper.refreshCharge()
                try? await Task.sleep(for: Self.refresh)
            }
        }
    }

    // MARK: now

    private var now: some View {
        card {
            BatteryPillView(
                snapshot: snapshot, state: flow,
                target: helper.isReady ? Double(draft.goal(helper.charge)) / 100 : nil,
                floor: helper.isReady && draft.isLimited && draft.hasRange ? Double(draft.resumeBelow) / 100 : nil,
                s: Scale(panelWidth: Ref.width * (Self.width - 28) / Ref.contentWidth))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.label)
                if let detail { caption(detail) }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.text(.device))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 3)
                }
            }
            .accessibilityElement(children: .combine)
            if helper.isReady, let charge = helper.charge, ChargeWords.isReplaced(charge) {
                Button("Set the Limit Again") { send(again: true) }
            }
        }
    }

    private var flow: DisplayFlows.BatteryState {
        if snapshot.isCharging { return .charging }
        return snapshot.batteryOutput > 0.05 ? .discharging : .holding
    }

    private var title: String {
        if helper.isReady, let charge = helper.charge {
            return ChargeWords.title(charge, isCharging: snapshot.isCharging)
        }
        if snapshot.isCharging { return "Charging" }
        return snapshot.externalConnected ? "Plugged in, not charging" : "On battery"
    }

    private var detail: String? {
        guard helper.isReady, let charge = helper.charge else { return nil }
        return ChargeWords.detail(charge)
    }

    private var problem: String? {
        if let refusal { return refusal }
        if helper.isReady, let charge = helper.charge { return charge.problem }
        // Before that it can only be about reaching or installing the helper.
        return helper.problem
    }

    // MARK: the helper

    @ViewBuilder private var helperRow: some View {
        switch helper.state {
        case .ready, .unknown: EmptyView()
        case .missing:
            offer("Setting a limit needs WattDrop's helper",
                  "A small system program for what macOS lets only an administrator do: the charge limit, the fan "
                    + "and some power readings. macOS asks for your password once. You can remove it at any time.",
                  button: "Install\u{2026}")
        case .silent:
            offer("WattDrop's helper is installed but does not answer",
                  "WattDrop keeps trying. If it stays like this, install it again. macOS asks for your password.",
                  button: "Install Again\u{2026}")
        case .outdated:
            offer("The helper is from another version of WattDrop",
                  "It has to be replaced before the limit can be changed. macOS asks for your password.",
                  button: "Update\u{2026}")
        case .working:
            card {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for macOS\u{2026}").font(.system(size: 13)).foregroundStyle(palette.label)
                }
            }
        }
    }

    private func offer(_ title: String, _ text: String, button: String) -> some View {
        card(tone: .mac) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.label)
                    Text(text).font(.system(size: 11)).foregroundStyle(palette.label.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(button) { Task { await helper.install() } }
                    .controlSize(.large)
            }
        }
    }

    // MARK: the limit

    private var limitCard: some View {
        card {
            Group {
                setting("Limit charging", limitCaption) {
                    toggle("Limit charging", isOn: $draft.isLimited)
                }
                if isAsking { question("\(draft.goal(helper.charge))%", cancel: reset, apply: apply) }
                if draft.isLimited {
                    HStack(spacing: 12) {
                        Slider(value: Binding(get: { Double(draft.limit) }, set: { draft.setLimit(Int($0)) }),
                               in: 20...100, step: 5) { Text("Charge limit") } onEditingChanged: {
                            isDragging = $0
                            // An earlier change goes along with where this ends.
                            if $0 { pending?.cancel(); pending = nil } else { send() }
                        }
                        .labelsHidden()
                        number("Charge limit", draft.limit, unit: "%") { draft.setLimit($0) }
                    }
                    Divider()
                    setting("Keep the charge inside a range",
                            "Small dips are not topped up, so the battery is spared many tiny recharges.") {
                        toggle("Keep the charge inside a range",
                               isOn: Binding(get: { draft.hasRange }, set: { draft.setRange($0) }))
                            .disabled(draft.resumeRange == nil)
                    }
                    if draft.hasRange {
                        setting("Charge again below", nil) {
                            stepped("Charge again below", draft.resumeBelow, unit: "%") { draft.setResumeBelow($0) }
                        }
                    }
                }
                Divider()
                setting("Pause when the battery is hot", "Heat wears a battery most while it charges.") {
                    toggle("Pause when the battery is hot", isOn: $draft.pausesForHeat)
                }
                if draft.pausesForHeat {
                    setting("Pause above", nil) {
                        stepped("Pause above", Int(draft.heatLimit), unit: "\u{00B0}C") { draft.setHeatLimit(Double($0)) }
                    }
                }
                Divider()
                setting("Before a long day", fullCaption) {
                    Button(isFillingUp ? "Stop" : "Charge to 100% Once") { if isFillingUp { stopFilling() } else { chargeToFull(true) } }
                        .disabled(!isFillingUp && (!snapshot.externalConnected || snapshot.percent >= 100))
                }
                if isStopping {
                    question("\(limitAfterwards)%") {
                        isStopping = false
                    } apply: {
                        isStopping = false
                        chargeToFull(false)
                    }
                }
            }
            .disabled(!helper.isReady)
            .opacity(helper.isReady ? 1 : 0.55)

            Divider()
            caption("Now and then macOS charges to 100% to recalibrate the battery, whatever the limit. "
                + "No app can prevent it. WattDrop tells you when it sees it happen.")
        }
    }

    private var limitCaption: String {
        guard helper.isReady, !draft.isLimited else {
            return "The limit stays in force while the Mac sleeps and when WattDrop is closed."
        }
        let own = draft.goal(helper.charge)
        return own < 100 ? "Off. macOS's own limit of \(own)% applies. It is set in System Settings, under Battery."
            : "Off. macOS has no limit of its own, so the battery charges to 100%."
    }

    private var fullCaption: String {
        snapshot.externalConnected ? "It stays full until you unplug, and then the limit comes back."
                                   : "Plug in the cable first."
    }

    private var isFillingUp: Bool {
        helper.charge?.activity == .chargingToFullOnce || helper.charge?.activity == .fullOnce || askedForFull
    }

    /// Asked first, because it uses up the battery with the cable in.
    private func question(_ goal: String, cancel: @escaping () -> Void, apply: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "battery.50percent").foregroundStyle(palette.text(.device)).accessibilityHidden(true)
            Text("The battery is at \(Int(snapshot.percent.rounded()))%. The Mac will run off it until it gets to "
                + "\(goal), even with the cable in.")
                .font(.system(size: 12))
                .foregroundStyle(palette.text(.device))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Cancel", action: cancel)
            Button("Apply", action: apply).keyboardShortcut(.defaultAction)
        }
        .padding(10)
        .background(palette.surface(.device), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: asking the helper

    /// Asks before draining, and otherwise applies once the controls have
    /// been still for a moment.
    private func send(again: Bool = false) {
        pending?.cancel()
        pending = nil
        guard again || draft.settings != inForce else {
            isAsking = false
            return
        }
        isAsking = draft.startsDraining(from: snapshot.percent, status: helper.charge)
        guard !isAsking else { return }
        pending = Task {
            try? await Task.sleep(for: Self.settling)
            guard !Task.isCancelled else { return }
            pending = nil
            apply()
        }
    }

    /// Nothing asked for is the same as leaving everything to macOS.
    private var inForce: ChargeSettings? { helper.charge?.settings ?? .macOSOwn() }

    private func apply() {
        isAsking = false
        let settings = draft.settings
        if draft.isLimited { Self.last = settings }
        Task {
            refusal = await helper.setCharge(settings)
            if refusal != nil { reset() }
        }
    }

    /// Where a full charge goes back to.
    private var limitAfterwards: Int { ChargeDraft(helper.charge?.settings).goal(helper.charge) }

    /// Above the limit it uses up the battery at once, so that is asked first.
    private func stopFilling() {
        if snapshot.percent.rounded() > Double(limitAfterwards) { isStopping = true } else { chargeToFull(false) }
    }

    private func chargeToFull(_ on: Bool) {
        Task {
            refusal = await helper.chargeToFullOnce(on)
            askedForFull = on && refusal == nil
        }
    }

    /// Back to what is in force.
    private func reset() {
        pending?.cancel()
        pending = nil
        isAsking = false
        draft = ChargeDraft(helper.charge?.settings, last: Self.last)
    }

    /// The limit from before it was turned off.
    static var last: ChargeSettings? {
        get {
            UserDefaults.standard.data(forKey: lastKey).flatMap { try? JSONDecoder().decode(ChargeSettings.self, from: $0) }
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: lastKey) }
    }

    // MARK: health

    private var healthCard: some View {
        card {
            Text("Battery Health").font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.label)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 7) {
                vital("Capacity left", snapshot.health.map { String(format: "%.0f%%", $0) }, capacity)
                    .help("What the pack holds when full, against what it was designed for. "
                        + "System Settings may round it differently.")
                vital("Cycles", snapshot.cycleCount.map(String.init),
                      snapshot.designCycleCount.map { "designed for \($0)" })
                vital("Temperature", snapshot.temperature.map { String(format: "%.1f\u{00B0}C", $0) }, nil)
                vital("Last recalibration", helper.charge?.lastCalibration?.formatted(date: .abbreviated, time: .omitted)
                    ?? "None seen yet", nil)
                    .help("Seen by WattDrop's helper. macOS does not say when earlier ones were.")
            }
        }
    }

    private var capacity: String? {
        guard let full = snapshot.fullWh, let health = snapshot.health, health > 0 else { return nil }
        return String(format: "%.0f of %.0f Wh", full, full / health * 100)
    }

    private func vital(_ name: String, _ value: String?, _ detail: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(name).font(.system(size: 13)).foregroundStyle(palette.label)
            if let detail { caption(detail) }
            Spacer(minLength: 0)
            Text(value ?? "Unknown")
                .font(.system(size: 13, weight: value == nil ? .regular : .semibold))
                .monospacedDigit()
                .foregroundStyle(value == nil ? palette.muted : palette.label)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: pieces

    private func card(tone: Tone? = nil, @ViewBuilder _ content: () -> some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: Ref.cardRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 11, content: content)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tone.map(palette.surface) ?? palette.bar(hovered: false), in: shape)
            .overlay(shape.strokeBorder(palette.barEdge, lineWidth: 1))
    }

    private func setting(_ title: String, _ text: String?, @ViewBuilder control: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13)).foregroundStyle(palette.label)
                if let text { caption(text) }
            }
            .accessibilityHidden(text == nil)
            Spacer(minLength: 0)
            control()
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(palette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func toggle(_ name: String, isOn: Binding<Bool>) -> some View {
        Toggle(name, isOn: Binding(get: { isOn.wrappedValue }, set: { isOn.wrappedValue = $0; send() }))
            .toggleStyle(.switch)
            .labelsHidden()
    }

    /// The exact figure, which a slider in steps of five cannot give.
    private func number(_ name: String, _ value: Int, unit: String, set: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 4) {
            TextField(name, value: Binding(get: { value }, set: { set($0); send() }), format: .number)
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 46)
            Text(unit).font(.system(size: 13)).foregroundStyle(palette.muted).frame(width: 18, alignment: .leading)
        }
    }

    private func stepped(_ name: String, _ value: Int, unit: String, set: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 4) {
            number(name, value, unit: unit, set: set)
            Stepper(name) { set(value + 1); send() } onDecrement: { set(value - 1); send() }
                .labelsHidden()
                .accessibilityValue("\(value)\(unit)")
        }
    }
}

// MARK: - renders

extension BatteryPage {
    enum Sample: String, CaseIterable { case ready, asking, missing, calibrating }

    /// Made-up contents and no helper behind them, for drawing the page offscreen.
    static func sample(_ sample: Sample) -> BatteryPage {
        var snapshot = PowerSnapshot.sample
        snapshot.designCycleCount = 1000
        snapshot.percent = 76
        snapshot.adapterPower = 22
        snapshot.batteryPower = 0
        snapshot.systemLoad = 22
        var charge = ChargeStatus(settings: ChargeDefaults.standard, activity: .holdingInRange, registeredLimit: 76)
        var proposed: ChargeSettings?
        switch sample {
        case .ready:
            break
        case .asking:
            proposed = ChargeSettings(limit: 60, resumeBelow: 50)
        case .missing:
            return BatteryPage(helper: HelperModel(state: .missing, connection: NoHelper(nil)), snapshot: snapshot)
        case .calibrating:
            snapshot.percent = 91
            snapshot.isCharging = true
            snapshot.chargingPaused = false
            snapshot.batteryPower = 14
            snapshot.adapterPower = 36
            charge = ChargeStatus(settings: ChargeSettings(limit: 80, resumeBelow: 70, heatLimit: 35),
                                  activity: .calibrating, registeredLimit: 80,
                                  lastCalibration: Date(timeIntervalSince1970: 1_781_600_000))
        }
        return BatteryPage(helper: HelperModel(state: .ready, charge: charge, connection: NoHelper(charge)),
                           snapshot: snapshot, proposed: proposed)
    }

    private final class NoHelper: HelperConnection {
        let isInstalled = false
        private let charge: ChargeStatus?
        init(_ charge: ChargeStatus?) { self.charge = charge }

        private func answer() throws -> ChargeStatus {
            guard let charge else { throw CancellationError() }
            return charge
        }
        func version() async -> Int? { nil }
        func setFan(_ command: FanCommand) async throws -> FanStatus { throw CancellationError() }
        func fanStatus() async throws -> FanStatus { throw CancellationError() }
        func setCharge(_ settings: ChargeSettings) async throws -> ChargeStatus { try answer() }
        func chargeToFullOnce(_ on: Bool) async throws -> ChargeStatus { try answer() }
        func chargeStatus() async throws -> ChargeStatus { try answer() }
        func powerReport() async throws -> PowerReport { throw CancellationError() }
        func setLid(_ staysAwake: Bool) async throws -> LidStatus { throw CancellationError() }
        func install() async throws {}
        func uninstall() async throws {}
    }
}
