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

extension EnvironmentValues {
    var stage: Stage {
        get { self[StageKey.self] }
        set { self[StageKey.self] = newValue }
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
