import AppKit
import SwiftUI

/// The bounce of things that are touched, opened or arrive. Never of anything
/// drawn to scale: a ribbon that springs past its wattage shows a reading the
/// Mac never had, which is why `Motion.flow` does not bounce.
enum Bounce {
    static let press = Animation.spring(duration: 0.28, bounce: 0.45)
    static let hover = Animation.spring(duration: 0.32, bounce: 0.35)
    static let section = Animation.spring(duration: 0.48, bounce: 0.34)

    static func arrival(_ order: Double) -> Animation {
        .spring(duration: 0.52, bounce: 0.36).delay(0.03 + 0.045 * order)
    }
}

/// Whether the panel is on its way in.
enum Stage: Equatable {
    /// Always there, as in a picture or in the window.
    case still
    case closed
    case open(Date)

    /// Something built later, because a section was opened, is not arriving.
    var isArriving: Bool {
        if case .open(let date) = self { return Date().timeIntervalSince(date) < 0.3 }
        return false
    }
}

private struct StageKey: EnvironmentKey { static let defaultValue = Stage.still }
private struct FlowsKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var stage: Stage {
        get { self[StageKey.self] }
        set { self[StageKey.self] = newValue }
    }
    /// Whether the current runs along the ribbons. Only where someone can see it,
    /// and never in a picture, which cannot draw it.
    var showsCurrent: Bool {
        get { self[FlowsKey.self] }
        set { self[FlowsKey.self] = newValue }
    }
}

/// Follows the stage: `isIn` goes from false to true, with a bounce, each time
/// the panel opens.
private struct Arriving<Effect: ViewModifier>: ViewModifier {
    let animation: Animation
    let effect: (Bool) -> Effect

    @Environment(\.stage) private var stage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isIn: Bool?

    func body(content: Content) -> some View {
        content
            .modifier(effect(isIn ?? !(stage == .closed || stage.isArriving)))
            .onChange(of: stage, initial: true) { _, stage in
                switch stage {
                case .still: isIn = nil
                case .closed: isIn = false
                case .open:
                    guard stage.isArriving, !reduceMotion else {
                        isIn = true
                        return
                    }
                    withAnimation(animation) { isIn = true }
                }
            }
    }
}

private struct Pop: ViewModifier {
    let isIn: Bool
    let scale: CGFloat
    let rising: CGFloat

    func body(content: Content) -> some View {
        content
            .scaleEffect(isIn ? 1 : scale)
            .offset(y: isIn ? 0 : rising)
            .opacity(isIn ? 1 : 0)
    }
}

/// Shows everything left of `x`.
private struct Reach: ViewModifier, Animatable {
    var x: CGFloat
    var animatableData: CGFloat {
        get { x }
        set { x = newValue }
    }

    func body(content: Content) -> some View {
        content.mask(alignment: .leading) { Rectangle().frame(width: max(0, x)) }
    }
}

extension View {
    /// Pops into place when the panel opens, a little after what comes before it.
    func arrives(_ order: Double, from scale: CGFloat = 0.93, rising: CGFloat = 10) -> some View {
        modifier(Arriving(animation: Bounce.arrival(order)) { Pop(isIn: $0, scale: scale, rising: rising) })
    }

    /// Runs out from the left between two places, once the cards are there.
    func runsOut(from x0: CGFloat, to x1: CGFloat) -> some View {
        modifier(Arriving(animation: .smooth(duration: 0.55).delay(0.16)) { Reach(x: $0 ? x1 : x0) })
    }
}

/// Gives way under the pointer and springs back.
struct SpringyButtonStyle: ButtonStyle {
    var depth: CGFloat = 0.96
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? depth : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(Bounce.press, value: configuration.isPressed)
    }
}

// MARK: - current

/// Pulses of light that run to the right, faster the more power there is. The
/// ribbon cuts them to its shape.
///
/// Core Animation moves them: SwiftUI would draw the whole panel anew for every
/// frame.
struct Current: NSViewRepresentable {
    let color: NSColor
    let watts: Double
    /// From one pulse to the next.
    let spacing: CGFloat

    func makeNSView(context: Context) -> CurrentView { CurrentView() }
    func updateNSView(_ view: CurrentView, context: Context) {
        view.show(color, speed: Self.speed(watts), spacing: spacing)
    }

    /// In spacings per second. In steps, so that noise does not change it.
    static func speed(_ watts: Double) -> Double {
        let step = (min(100, max(0, watts)) / 5).rounded() * 5
        return 0.38 + 0.9 * (step / 100).squareRoot()
    }
}

final class CurrentView: NSView {
    private let pulses = CAGradientLayer()
    private var color = NSColor.clear
    private var speed = 0.0
    private var spacing: CGFloat = 1
    private var observer: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(pulses)
        pulses.anchorPoint = .zero
        pulses.startPoint = CGPoint(x: 0, y: 0.5)
        pulses.endPoint = CGPoint(x: 1, y: 0.5)
        observer = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.run() } }
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ color: NSColor, speed: Double, spacing: CGFloat) {
        if color != self.color || spacing != self.spacing {
            self.color = color
            self.spacing = spacing
            draw()
        }
        guard speed != self.speed else { return }
        self.speed = speed
        // From where the pulses are now, or they would jump.
        let now = CACurrentMediaTime()
        let local = pulses.convertTime(now, from: nil)
        pulses.speed = Float(speed)
        pulses.timeOffset = local
        pulses.beginTime = pulses.superlayer?.convertTime(now, from: nil) ?? now
        run()
    }

    override func layout() {
        super.layout()
        if pulses.bounds.height != bounds.height || pulses.bounds.width < bounds.width + spacing { draw() }
    }

    /// Layers forget their animations when they leave a window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        run()
    }

    /// One spacing wider than the view, so that moving by one ends where it began.
    private func draw() {
        guard bounds.width > 0, spacing > 0 else { return }
        let count = Int((bounds.width / spacing).rounded(.up)) + 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pulses.bounds = CGRect(x: 0, y: 0, width: CGFloat(count) * spacing, height: bounds.height)
        pulses.position = CGPoint(x: -spacing, y: 0)
        // A long tail and a short front, which tells the direction.
        let pulse: [(Double, CGFloat)] = [(0, 0), (0.45, 0.12), (0.78, 0.5), (0.86, 0.5), (0.97, 0)]
        pulses.colors = Array(repeating: pulse.map { color.withAlphaComponent($0.1).cgColor }, count: count).reduce([], +)
        var places: [NSNumber] = []
        for index in 0..<count { places += pulse.map { NSNumber(value: (Double(index) + $0.0) / Double(count)) } }
        pulses.locations = places
        CATransaction.commit()
        pulses.removeAnimation(forKey: "run")
        run()
    }

    private func run() {
        // An app that counts watts does not spend them on looks when they are short.
        let runs = window != nil && !ProcessInfo.processInfo.isLowPowerModeEnabled
        pulses.isHidden = !runs
        guard runs, bounds.width > 0 else { return pulses.removeAnimation(forKey: "run") }
        guard pulses.animation(forKey: "run") == nil else { return }
        let move = CABasicAnimation(keyPath: "transform.translation.x")
        move.fromValue = 0
        move.toValue = spacing
        move.duration = 1       // the layer's own speed does the rest
        move.repeatCount = .infinity
        move.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
        pulses.add(move, forKey: "run")
    }
}
