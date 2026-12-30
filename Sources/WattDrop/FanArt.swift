import AppKit
import SwiftUI
import WattDropKit

/// Curved blades around a hub, as one shape.
enum FanBlades {
    static let count = 9

    static func path(in rect: CGRect) -> CGPath {
        let path = CGMutablePath(), center = CGPoint(x: rect.midX, y: rect.midY), radius = min(rect.width, rect.height) / 2
        func point(_ distance: CGFloat, _ angle: CGFloat) -> CGPoint {
            CGPoint(x: center.x + radius * distance * cos(angle), y: center.y + radius * distance * sin(angle))
        }
        let step = 2 * CGFloat.pi / CGFloat(count)
        for i in 0..<count {
            let a = CGFloat(i) * step
            // The tip leans back, and is wider than the root.
            path.move(to: point(0.26, a))
            path.addCurve(to: point(0.97, a + step * 0.72), control1: point(0.5, a - step * 0.08), control2: point(0.8, a + step * 0.2))
            path.addQuadCurve(to: point(0.95, a + step * 1.38), control: point(1.03, a + step * 1.06))
            path.addCurve(to: point(0.26, a + step * 0.62), control1: point(0.74, a + step * 0.92), control2: point(0.5, a + step * 0.62))
            path.closeSubpath()
        }
        path.addEllipse(in: CGRect(x: center.x - radius * 0.29, y: center.y - radius * 0.29,
                                   width: radius * 0.58, height: radius * 0.58))
        return path
    }
}

private struct FanShape: Shape {
    func path(in rect: CGRect) -> Path { Path(FanBlades.path(in: rect)) }
}

/// A fan that turns with the real one, only much slower: at its true speed it
/// would be a blur, or seem to turn backwards.
struct FanRotor: View {
    let rpm: Double
    let color: Color
    /// Pictures stand still.
    let isLive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if isLive, !reduceMotion {
                Turning(turns: Self.turns(rpm), color: color)
            } else {
                FanShape().fill(color)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// A second. In steps, so that it does not start afresh with every reading.
    static func turns(_ rpm: Double) -> Double {
        let step = (min(8000, max(0, rpm)) / 200).rounded() * 200
        return step == 0 ? 0 : 0.2 + step / 8000 * 1.5
    }
}

/// Core Animation turns it, outside the app, as with the water of Stay Awake.
private struct Turning: NSViewRepresentable {
    let turns: Double
    let color: Color

    func makeNSView(context: Context) -> TurningFan { TurningFan() }
    func updateNSView(_ view: TurningFan, context: Context) { view.show(turns: turns, color: NSColor(color).cgColor) }
}

final class TurningFan: NSView {
    private let blades = CAShapeLayer()
    private var turns = 0.0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(blades)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(turns: Double, color: CGColor) {
        if blades.fillColor != color { still { blades.fillColor = color } }
        guard turns != self.turns else { return }
        self.turns = turns
        turn()
    }

    override func layout() {
        super.layout()
        guard blades.bounds.size != bounds.size else { return }
        still {
            blades.bounds = CGRect(origin: .zero, size: bounds.size)
            blades.position = CGPoint(x: bounds.midX, y: bounds.midY)
            blades.path = FanBlades.path(in: blades.bounds)
        }
    }

    /// Layers forget their animations when they leave a window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        turn()
    }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    private func turn() {
        // On from where it is, or a change of speed would show as a jump.
        let angle = (blades.presentation() ?? blades).value(forKeyPath: "transform.rotation.z") as? Double ?? 0
        still { blades.setValue(angle, forKeyPath: "transform.rotation.z") }
        blades.removeAnimation(forKey: "turn")
        guard turns > 0, window != nil else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = angle
        turn.toValue = angle - 2 * Double.pi
        turn.duration = 1 / turns
        turn.repeatCount = .infinity
        turn.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        blades.add(turn, forKey: "turn")
    }
}

/// A fan inside a gauge that runs from standing still to its highest speed.
struct FanDial: View {
    let rpm: Double
    let limits: FanLimits?
    let size: CGFloat
    let isLive: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Of the full speed, since a fan at its lowest is not at nothing.
    private var share: Double { min(1, max(0, rpm / (limits?.maximum ?? 6500))) }
    private var tone: Tone { share > 0.85 ? .discharging : share > 0.6 ? .device : .mac }

    var body: some View {
        let palette = Palette(scheme), line = size * 0.055
        // Three quarters of a turn, open at the bottom.
        ZStack {
            Circle().fill(palette.track.opacity(0.4)).padding(line * 1.7)
            FanRotor(rpm: rpm, color: palette.base(tone).opacity(0.85), isLive: isLive).padding(line * 2.5)
            Circle().fill(palette.backdrop).frame(width: size * 0.12, height: size * 0.12)
            Circle().trim(from: 0, to: 0.75)
                .stroke(palette.track, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(135)).padding(line / 2)
            Circle().trim(from: 0, to: 0.75 * share)
                .stroke(palette.base(tone).gradient, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(135)).padding(line / 2)
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : Motion.flow, value: share)
        .accessibilityHidden(true)
    }
}
