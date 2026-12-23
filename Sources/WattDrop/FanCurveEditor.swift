import WattDropKit
import SwiftUI

/// Fan speed against temperature, to be drawn by hand.
///
/// `commit` is called once an edit is finished: when a drag ends, when a value
/// is entered, and a moment after the last of a run of key presses. The rules
/// of what an edit may do are in `FanCurveEditing`.
struct FanCurveEditor: View {
    let curve: FanCurve
    let limits: FanLimits
    var rpm: Double?
    var hottest: Double?
    let commit: (FanCurve) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Edits on their way to being committed.
    @State private var draft: FanCurve?
    @State private var selected: Int?
    @State private var grab: Grab?
    @State private var settling = Settling()
    @FocusState private var hasFocus: Bool

    private struct Grab {
        let start: CGPoint
        let drag: FanCurveDrag
    }

    private static let height: CGFloat = 236
    private static let inset = EdgeInsets(top: 12, leading: 40, bottom: 22, trailing: 14)
    private static let reach: CGFloat = 12

    init(curve: FanCurve, limits: FanLimits, rpm: Double? = nil, hottest: Double? = nil,
         selected: Int? = nil, commit: @escaping (FanCurve) -> Void) {
        self.curve = curve
        self.limits = limits
        self.rpm = rpm
        self.hottest = hottest
        self.commit = commit
        _selected = State(initialValue: selected)
    }

    private var shown: FanCurve { draft ?? curve }
    private var plot: FanPlot { FanPlot(limits: limits) }
    /// The curve can be replaced from outside while a point is selected.
    private var selection: Int? { selected.flatMap { shown.points.indices.contains($0) ? $0 : nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geometry in
                chart(Frame(size: geometry.size, inset: Self.inset))
            }
            .frame(height: Self.height)
            legend
            controls
        }
        .onDisappear { settling.finish() }
    }

    // MARK: - the chart

    /// Unit space to points and back. Speeds go up, screen coordinates down.
    private struct Frame {
        let area: CGRect

        init(size: CGSize, inset: EdgeInsets) {
            area = CGRect(x: inset.leading, y: inset.top,
                          width: max(1, size.width - inset.leading - inset.trailing),
                          height: max(1, size.height - inset.top - inset.bottom))
        }

        func callAsFunction(_ unit: CGPoint) -> CGPoint {
            CGPoint(x: area.minX + unit.x * area.width, y: area.maxY - unit.y * area.height)
        }

        func unit(_ point: CGPoint) -> CGPoint {
            CGPoint(x: (point.x - area.minX) / area.width, y: (area.maxY - point.y) / area.height)
        }

        func unit(_ size: CGSize) -> CGSize {
            CGSize(width: size.width / area.width, height: -size.height / area.height)
        }

        func path(_ units: [CGPoint]) -> Path {
            Path { $0.addLines(units.map(callAsFunction)) }
        }
    }

    private func chart(_ frame: Frame) -> some View {
        let palette = Palette(scheme)
        return ZStack(alignment: .topLeading) {
            Color.clear
            regions(frame)
            grid(frame)
            frame.path(plot.line(shown))
                .stroke(palette.base(.mac), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            now(frame)
            ForEach(shown.points.indices, id: \.self) { handle($0, frame) }
        }
        .contentShape(Rectangle())
        .gesture(drag(frame))
        .focusable(true, interactions: .edit)
        .focusEffectDisabled()
        .focused($hasFocus)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .escape,
                           // The Delete key types one or the other, depending on macOS.
                           .delete, "\u{7F}", .deleteForward],
                    phases: [.down, .repeat], action: press)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Fan curve")
        .accessibilityHint("Speed for each temperature. Every point can be adjusted.")
    }

    @ViewBuilder private func regions(_ frame: Frame) -> some View {
        let palette = Palette(scheme)
        let start = plot.x(shown.points[0].celsius)
        let automatic = CGRect(x: frame.area.minX, y: frame.area.minY,
                               width: start * frame.area.width, height: frame.area.height)
        Rectangle().fill(palette.track.opacity(0.55))
            .frame(width: automatic.width, height: automatic.height)
            .position(x: automatic.midX, y: automatic.midY)
        if automatic.width > 44 {
            Text("Auto")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.muted)
                .position(x: automatic.midX, y: automatic.midY)
        }
        frame.path(plot.floor).fill(palette.base(.device).opacity(0.20))
        frame.path(Array(plot.floor.prefix(3)))
            .stroke(palette.base(.device), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        Text("Safety floor")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(palette.text(.device))
            .fixedSize()
            .position(frame(CGPoint(x: 0.92, y: 0.06)))
    }

    private func grid(_ frame: Frame) -> some View {
        let palette = Palette(scheme)
        let degrees = Array(stride(from: FanCurve.temperatures.lowerBound,
                                   through: FanCurve.temperatures.upperBound, by: 10))
        return ZStack(alignment: .topLeading) {
            Path { path in
                for rpm in plot.speedTicks {
                    path.move(to: frame(CGPoint(x: 0, y: plot.y(rpm))))
                    path.addLine(to: frame(CGPoint(x: 1, y: plot.y(rpm))))
                }
                for celsius in degrees {
                    path.move(to: frame(CGPoint(x: plot.x(celsius), y: 0)))
                    path.addLine(to: frame(CGPoint(x: plot.x(celsius), y: 1)))
                }
            }
            .stroke(palette.barEdge.opacity(0.6), lineWidth: 0.5)
            // Where the arrow keys go.
            if hasFocus {
                Rectangle().stroke(palette.base(.mac).opacity(0.6), lineWidth: 1)
                    .frame(width: frame.area.width, height: frame.area.height)
                    .position(x: frame.area.midX, y: frame.area.midY)
            }
            ForEach(plot.speedTicks, id: \.self) { rpm in
                Text(String(format: "%.0f", rpm))
                    .frame(width: Self.inset.leading - 6, alignment: .trailing)
                    .position(x: (Self.inset.leading - 6) / 2, y: frame(CGPoint(x: 0, y: plot.y(rpm))).y)
            }
            ForEach(degrees, id: \.self) { celsius in
                Text(FanText.degrees(celsius))
                    .fixedSize()
                    .position(x: frame(CGPoint(x: plot.x(celsius), y: 0)).x, y: frame.area.maxY + 12)
            }
        }
        .font(.system(size: 10))
        .monospacedDigit()
        .foregroundStyle(palette.muted)
        .accessibilityHidden(true)
    }

    /// Where the Mac is at present. With no speed to show, the temperature
    /// alone still says which part of the curve counts.
    @ViewBuilder private func now(_ frame: Frame) -> some View {
        if let hottest {
            let palette = Palette(scheme)
            let x = plot.x(hottest)
            ZStack(alignment: .topLeading) {
                frame.path([CGPoint(x: x, y: 0), CGPoint(x: x, y: 1)])
                    .stroke(palette.label.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                if let rpm {
                    NowMark().position(frame(CGPoint(x: x, y: plot.y(rpm))))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.4), value: hottest)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.4), value: rpm)
            .accessibilityHidden(true)
        }
    }

    private func handle(_ index: Int, _ frame: Frame) -> some View {
        let palette = Palette(scheme)
        let point = shown.points[index]
        let isSelected = index == selection
        return Circle()
            .fill(isSelected ? palette.base(.mac) : palette.backdrop)
            .overlay(Circle().strokeBorder(palette.base(.mac), lineWidth: 2.5))
            .frame(width: 13, height: 13)
            .background(Circle().fill(palette.base(.mac).opacity(isSelected ? 0.28 : 0)).padding(-5))
            .contentShape(Circle())
            .accessibilityElement()
            .accessibilityLabel("Point \(index + 1) of \(shown.points.count)")
            .accessibilityValue("\(String(format: "%.0f", point.celsius)) degrees, "
                + "\(String(format: "%.0f", point.rpm)) revolutions per minute")
            .accessibilityHint("Adjust to change the speed. Actions change the temperature.")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAction { selected = index }
            .accessibilityAdjustableAction { direction in
                selected = index
                switch direction {
                case .increment: nudge(index, .faster)
                case .decrement: nudge(index, .slower)
                @unknown default: break
                }
            }
            .accessibilityAction(named: "Warmer") { selected = index; nudge(index, .warmer) }
            .accessibilityAction(named: "Cooler") { selected = index; nudge(index, .cooler) }
            .accessibilityAction(named: "Delete Point") { remove(index) }
            .position(frame(plot.position(point)))
    }

    // MARK: - below the chart

    private var legend: some View {
        let palette = Palette(scheme)
        return HStack(spacing: 6) {
            NowMark().opacity(hottest == nil ? 0.35 : 1)
            Text("Now \(FanText.temperature(hottest)), \(FanText.speed(rpm))")
                .monospacedDigit()
                .foregroundStyle(palette.label)
            Spacer(minLength: 8)
            Text("Click the line to add a point. Arrow keys move the selected one.")
                .foregroundStyle(palette.muted)
        }
        .font(.system(size: 11))
    }

    private var controls: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                step("chevron.left", "Previous point", by: -1)
                Text(selection.map { "Point \($0 + 1) of \(shown.points.count)" } ?? "No point")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(selection == nil ? Palette(scheme).muted : Palette(scheme).label)
                    .frame(width: 78)
                step("chevron.right", "Next point", by: 1)
            }
            if let index = selection {
                let point = shown.points[index]
                Group {
                    NumberField(value: point.celsius, unit: "\u{00B0}C", label: "Temperature of the point", width: 38) {
                        settle(shown.moving(index, to: .init(celsius: $0, rpm: point.rpm), limits: limits))
                    }
                    NumberField(value: point.rpm, unit: "rpm", label: "Speed of the point", width: 50) {
                        settle(shown.moving(index, to: .init(celsius: point.celsius, rpm: $0), limits: limits))
                    }
                }
                // Text typed for one point must never land on another.
                .id(index)
                Button { remove(index) } label: { Image(systemName: "trash") }
                    .help("Delete this point")
                    .accessibilityLabel("Delete Point")
                    .disabled(shown.points.count <= FanCurve.pointCount.lowerBound)
            }
            Spacer(minLength: 0)
            Button("Add Point") { add(shown.insertingInWidestGap()) }
                .help("Adds a point in the widest gap")
                .disabled(shown.insertingInWidestGap() == nil)
            Button("Reset") {
                selected = nil
                settle(.standard(limits))
            }
            .help("Back to the standard curve")
            .accessibilityLabel("Reset to the standard curve")
            .disabled(shown == .standard(limits))
        }
        .controlSize(.small)
        .frame(height: 24)
    }

    private func step(_ symbol: String, _ name: String, by offset: Int) -> some View {
        Button { select(by: offset) } label: {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Palette(scheme).muted)
                .frame(width: 18, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
    }

    // MARK: - edits

    private func drag(_ frame: Frame) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if let grab, grab.start != value.startLocation {
                    // The last drag was called off without ending.
                    self.grab = nil
                    draft = nil
                }
                if grab == nil { begin(value.startLocation, frame) }
                guard let grab, value.translation != .zero || draft != nil else { return }
                draft = grab.drag.curve(after: frame.unit(value.translation))
            }
            .onEnded { _ in
                grab = nil
                if let draft { settle(draft) }
            }
    }

    private func begin(_ location: CGPoint, _ frame: Frame) {
        hasFocus = true
        settling.cancel()
        // Heights change sign on the way to unit space; a distance must not.
        let reach = frame.unit(CGSize(width: Self.reach, height: -Self.reach))
        let drag = plot.grab(at: frame.unit(location), curve: shown, reach: reach)
        selected = drag?.index
        guard let drag else { return }
        grab = Grab(start: location, drag: drag)
        if drag.origin != shown { draft = drag.origin }
    }

    private func press(_ key: KeyPress) -> KeyPress.Result {
        if key.modifiers.contains(.option), key.key == .leftArrow || key.key == .rightArrow {
            select(by: key.key == .rightArrow ? 1 : -1)
            return .handled
        }
        guard let index = selection else { return .ignored }
        let far = key.modifiers.contains(.shift)
        switch key.key {
        case .leftArrow: nudge(index, .cooler, far: far)
        case .rightArrow: nudge(index, .warmer, far: far)
        case .upArrow: nudge(index, .faster, far: far)
        case .downArrow: nudge(index, .slower, far: far)
        case .escape: selected = nil
        default: remove(index)
        }
        return .handled
    }

    private func select(by offset: Int) {
        let count = shown.points.count
        selected = selection.map { ($0 + offset + count) % count } ?? (offset > 0 ? 0 : count - 1)
    }

    /// Held keys come many times a second; the fan hears of the last one.
    private func nudge(_ index: Int, _ direction: FanCurve.Direction, far: Bool = false) {
        let nudged = shown.nudging(index, direction, far: far, limits: limits)
        guard nudged != shown else { return }
        draft = nudged
        settling.start { settle(nudged) }
    }

    private func add(_ added: (curve: FanCurve, index: Int)?) {
        guard let added else { return }
        selected = added.index
        settle(added.curve)
    }

    private func remove(_ index: Int) {
        guard let less = shown.removing(index) else { return }
        selected = nil
        settle(less)
    }

    private func settle(_ edited: FanCurve) {
        settling.cancel()
        draft = nil
        if edited != curve { commit(edited) }
    }
}

/// The present temperature and speed, here and in the legend.
private struct NowMark: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme)
        Circle().fill(palette.base(.charging))
            .overlay(Circle().strokeBorder(palette.backdrop, lineWidth: 1.5))
            .frame(width: 11, height: 11)
    }
}

/// Runs the last of a quick series of actions once the series is over.
@MainActor
final class Settling {
    private var task: Task<Void, Never>?
    private var action: (() -> Void)?

    func start(_ action: @escaping () -> Void) {
        task?.cancel()
        self.action = action
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { self?.finish() }
        }
    }

    /// Does what is waiting now.
    func finish() {
        let waiting = action
        cancel()
        waiting?()
    }

    func cancel() {
        task?.cancel()
        task = nil
        action = nil
    }
}

/// A number that takes effect on Return or when the field is left, and goes
/// back to the value in force if what was typed is not a number.
struct NumberField: View {
    let value: Double
    let unit: String
    let label: String
    let width: CGFloat
    let apply: (Double) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var text = ""
    @FocusState private var isEditing: Bool

    var body: some View {
        HStack(spacing: 4) {
            TextField("", text: $text)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: width)
                .focused($isEditing)
                .onSubmit(finish)
                .accessibilityLabel(label)
                .accessibilityValue("\(text) \(unit)")
            Text(unit)
                .foregroundStyle(Palette(scheme).muted)
                .accessibilityHidden(true)
        }
        .font(.system(size: 12))
        .onAppear { text = printed }
        .onChange(of: value) { text = printed }
        .onChange(of: isEditing) { if !isEditing { finish() } }
    }

    private var printed: String { String(format: "%.0f", value) }

    private func finish() {
        guard text != printed else { return }
        let typed = Double(text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
        // Now, because a value that is clamped to the present one changes
        // nothing and would leave the field as typed.
        text = printed
        if let typed, typed.isFinite { apply(typed.rounded()) }
    }
}
