import WattDropKit
import SwiftUI

/// A drop's worth of time: a ring to turn, around a vessel that is full when a
/// session starts and runs dry as it ends.
///
/// The ring always shows the time from now, on the scale of `StayAwakeDial`.
/// Pressing the vessel starts and stops.
struct StayAwakeDialView: View {
    @ObservedObject var model: StayAwakeModel
    /// Of the whole dial, handle included.
    let size: CGFloat
    /// Whether it is on screen. Off it, and in renders, everything stands still.
    var isLive = true
    /// Felt in the trackpad at every new length. Tests leave it out, or the
    /// real one would shake.
    var click: () -> Void = {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// While the ring is being turned.
    @State private var turning: Double?
    /// Falls back by itself, also when a turn is cut short and never ends.
    @GestureState private var isTurning = false
    @State private var isHovered = false

    private var ring: CGFloat { size * 0.062 }
    private var handle: CGFloat { size * 0.125 }
    private var vessel: CGFloat { size - handle * 2 - size * 0.05 }

    var body: some View {
        // One view, whether or not there is an end to count down to: a turn of
        // the ring changes that, and does not outlive the view it began in.
        TimelineView(Countdown(isCounting: isLive && model.session?.end != nil)) { _ in
            dial(at: Date())
        }
        .onChange(of: isTurning) { if !isTurning { turning = nil } }
    }

    private func dial(at now: Date) -> some View {
        let turn = turning ?? shownTurn(at: now)
        return ZStack {
            ripple
            track
            arc(turn)
            Button(action: model.toggle) { drop(at: now) }
                .buttonStyle(PressedVessel())
                .disabled(model.state.isBatteryLow)
                .onHover { isHovered = $0 }
                .help(model.isOn ? "Let the Mac sleep" : "Keep the Mac awake")
                .accessibilityLabel(model.isOn ? "Stop" : "Start")
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(turnGesture(from: turn))
        .animation(reduceMotion ? nil : .spring(duration: 0.55, bounce: 0.28), value: model.isOn)
        // Not for every second that passes: gliding through each would mean
        // drawing without pause.
        .animation(reduceMotion || turning != nil ? nil : .smooth(duration: 0.4), value: model.length)
        .animation(reduceMotion || turning != nil ? nil : .smooth(duration: 0.4), value: model.session?.end)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("How long to stay awake")
        .accessibilityValue(spoken(at: now))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: model.add(minutes: 15)
            case .decrement: model.add(minutes: -15)
            @unknown default: break
            }
        }
    }

    // MARK: - ring

    private func shownTurn(at now: Date) -> Double {
        guard let session = model.session else { return model.isOn ? 1 : StayAwakeDial.turn(for: model.length) }
        return session.remaining(at: now).map(StayAwakeDial.turn(forSeconds:)) ?? 1
    }

    private var track: some View {
        let palette = Palette(scheme)
        return ZStack {
            Circle().stroke(palette.track, lineWidth: ring)
            // An hour, three, eight, and no end at the top.
            ForEach(0..<4) { quarter in
                Circle().fill(palette.muted.opacity(0.7))
                    .frame(width: ring * 0.36, height: ring * 0.36)
                    .offset(y: -(size - handle) / 2)
                    .rotationEffect(.degrees(Double(quarter) * 90))
            }
        }
        .frame(width: size - handle, height: size - handle)
    }

    private func arc(_ turn: Double) -> some View {
        let palette = Palette(scheme)
        let isOn = model.isOn
        let tint = isOn ? palette.base(.awake) : palette.base(.neutral)
        return ZStack {
            Circle()
                .trim(from: 0, to: turn)
                .stroke(tint, style: StrokeStyle(lineWidth: ring, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: size - handle, height: size - handle)
            Circle()
                .fill(.white)
                .overlay(Circle().strokeBorder(tint, lineWidth: handle * 0.24))
                .frame(width: handle, height: handle)
                .shadow(color: .black.opacity(0.22), radius: 1.5, y: 0.5)
                .scaleEffect(turning == nil ? 1 : 1.2)
                .offset(y: -(size - handle) / 2)
                .rotationEffect(.degrees(turn * 360))
                .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: turning == nil)
        }
    }

    private func turnGesture(from shown: Double) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .updating($isTurning) { _, isTurning, _ in isTurning = true }
            .onChanged { drag in
                let middle = size / 2
                // Near the middle the smallest move is half a turn.
                let x = drag.location.x - middle, y = drag.location.y - middle
                guard hypot(x, y) > size * 0.12 else { return }
                let angle = atan2(x, -y) / (2 * .pi)
                let new = StayAwakeDial.dragged(from: turning ?? shown, to: angle < 0 ? angle + 1 : angle)
                turning = new
                let length = StayAwakeDial.length(at: new)
                guard length != model.length else { return }
                model.choose(length)
                click()
            }
            .onEnded { _ in
                model.choose(StayAwakeDial.length(at: turning ?? shown))
                turning = nil
            }
    }

    // MARK: - vessel

    private func drop(at now: Date) -> some View {
        let palette = Palette(scheme)
        let isOn = model.isOn
        return ZStack {
            Circle().fill(palette.surface(.neutral))
            WaterView(level: isOn ? (model.session?.level(at: now) ?? 1) : 0,
                      isLive: isLive, drifts: isOn && !reduceMotion)
            VStack(spacing: size * 0.012) {
                Image(systemName: isOn ? "sun.max.fill" : "moon.zzz.fill")
                    .font(.system(size: size * 0.125))
                    .foregroundStyle(isOn ? palette.text(.awake) : palette.muted)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(height: size * 0.15)
                Text(figure(at: now))
                    .font(.system(size: size * 0.145, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(palette.label)
                    .contentTransition(.numericText(countsDown: true))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .frame(width: vessel * 0.84)
            }
        }
        .frame(width: vessel, height: vessel)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(isHovered ? palette.base(isOn ? .awake : .neutral) : palette.barEdge,
                                       lineWidth: 1))
        .contentShape(Circle())
    }

    private func figure(at now: Date) -> String {
        if let session = model.session {
            return session.remaining(at: now).map(StayAwakeText.countdown) ?? StayAwakeLength.untilStopped.short
        }
        return model.isOn ? "Auto" : model.length.short
    }

    private func spoken(at now: Date) -> String {
        model.isOn ? "Awake \(StayAwakeText.note(model.state.hold) ?? "")"
            : model.length == .untilStopped ? "until stopped" : model.length.short
    }

    /// One ring that spreads from the vessel when the Mac starts being kept awake.
    private var ripple: some View {
        Circle()
            .stroke(Palette(scheme).base(.awake), lineWidth: 2)
            .frame(width: vessel, height: vessel)
            .keyframeAnimator(initialValue: Ripple(), trigger: model.isOn) { [shows = model.isOn && !reduceMotion] view, value in
                view.scaleEffect(value.scale).opacity(shows ? value.opacity : 0)
            } keyframes: { _ in
                KeyframeTrack(\.scale) {
                    LinearKeyframe(1, duration: 0.01)
                    CubicKeyframe(1.36, duration: 0.8)
                }
                KeyframeTrack(\.opacity) {
                    LinearKeyframe(0.8, duration: 0.01)
                    CubicKeyframe(0, duration: 0.8)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private struct Ripple {
        var scale = 1.0
        var opacity = 0.0
    }
}

/// Every second while there is something to count, and otherwise just once.
struct Countdown: TimelineSchedule {
    let isCounting: Bool

    func entries(from start: Date, mode: Mode) -> AnyIterator<Date> {
        var next: Date? = start
        return AnyIterator {
            defer { next = isCounting ? next?.addingTimeInterval(1) : nil }
            return next
        }
    }
}

private struct PressedVessel: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

/// Two waves that drift past each other.
///
/// Core Animation moves them, outside the app: drawn frame by frame in SwiftUI
/// they took a tenth of a core for as long as the panel was open.
private struct WaterView: View {
    let level: Double
    let isLive: Bool
    let drifts: Bool

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme)
        let front = palette.surface(.awake), back = palette.base(.awake).opacity(0.29)
        Group {
            if isLive {
                DriftingWater(level: level, drifts: drifts, front: front, back: back)
            } else {
                ZStack {
                    Wave(level: level, phase: 0.6).fill(back)
                    Wave(level: level, phase: 0).fill(front)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct DriftingWater: NSViewRepresentable {
    let level: Double
    let drifts: Bool
    let front: Color
    let back: Color

    func makeNSView(context: Context) -> WaterSurface { WaterSurface() }

    func updateNSView(_ view: WaterSurface, context: Context) {
        view.show(level: level, drifts: drifts, front: NSColor(front).cgColor, back: NSColor(back).cgColor)
    }
}

final class WaterSurface: NSView {
    private let water = CALayer(), front = CAShapeLayer(), back = CAShapeLayer()
    /// Nil until first shown, which happens without a splash.
    private var level: Double?
    private var drifts = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(water)
        water.addSublayer(back)
        water.addSublayer(front)
    }

    required init?(coder: NSCoder) { nil }

    /// Clicks belong to the button it lies in.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(level: Double, drifts: Bool, front: CGColor, back: CGColor) {
        let old = self.level
        self.level = level
        self.drifts = drifts
        still {
            self.front.fillColor = front
            self.back.fillColor = back
            place()
        }
        // A second's worth is too little to see, a start or a stop is not.
        if drifts || level == 0, let old, abs(old - level) > 0.01,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let rise = CASpringAnimation(keyPath: "position.y")
            rise.fromValue = water.presentation()?.position.y ?? height(old)
            rise.damping = 14
            rise.stiffness = 60
            rise.duration = rise.settlingDuration
            water.add(rise, forKey: "level")
        }
        drift()
    }

    override func layout() {
        super.layout()
        still {
            front.path = path(shift: 0)
            back.path = path(shift: 0.6)
            place()
        }
        front.removeAllAnimations()
        back.removeAllAnimations()
        drift()
    }

    /// Layers forget their animations when they leave a window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        drift()
    }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    private var swell: CGFloat { bounds.height * 0.045 }

    /// Of the surface. Empty means below the bottom, waves and all.
    private func height(_ level: Double) -> CGFloat {
        level <= 0 ? -swell * 2 : bounds.height * 0.93 * level
    }

    private func place() { water.position = CGPoint(x: 0, y: height(level ?? 0)) }

    /// Two waves side by side, so that moving by one ends where it began. It
    /// reaches far down, for when the spring overshoots.
    private func path(shift: Double) -> CGPath {
        let width = bounds.width, path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: -bounds.height * 2))
        for step in 0...64 {
            let x = Double(step) / 32
            path.addLine(to: CGPoint(x: width * x, y: swell * sin((x + shift) * 2 * .pi)))
        }
        path.addLine(to: CGPoint(x: width * 2, y: -bounds.height * 2))
        path.closeSubpath()
        return path
    }

    private func drift() {
        guard drifts, window != nil, bounds.width > 0 else {
            front.removeAnimation(forKey: "drift")
            back.removeAnimation(forKey: "drift")
            return
        }
        for (wave, seconds, isForward) in [(front, 3.7, true), (back, 5.3, false)]
        where wave.animation(forKey: "drift") == nil {
            let move = CABasicAnimation(keyPath: "transform.translation.x")
            move.fromValue = isForward ? 0 : -bounds.width
            move.toValue = isForward ? -bounds.width : 0
            move.duration = seconds
            move.repeatCount = .infinity
            // Slow water needs few frames, and every one costs energy.
            move.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            wave.add(move, forKey: "drift")
        }
    }
}

/// The same standing still, for pictures and for the preview of the panel.
struct Wave: Shape {
    var level: Double
    /// In whole waves.
    let phase: Double

    func path(in rect: CGRect) -> Path {
        guard level > 0.001 else { return Path() }
        // Flat when full or empty, where there is no room for a wave.
        let height = rect.height * 0.045 * min(1, 5 * level, max(0.35, 5 * (1 - level)))
        let surface = rect.maxY - rect.height * min(1, level) * 0.93
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        for step in 0...32 {
            let x = Double(step) / 32
            path.addLine(to: CGPoint(x: rect.minX + rect.width * x,
                                     y: surface + height * sin((x + phase) * 2 * .pi)))
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
