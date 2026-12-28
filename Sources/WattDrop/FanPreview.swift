import AppKit
import WattDropKit
import SwiftUI

/// Draws the fan's page offscreen, so that its look can be checked without
/// opening the window or having the helper:
///
///     WattDrop --render-fan out.png --appearance light|dark
///         [--state auto|fixed|curve|missing|outdated|working|unknown|taken|unreadable|row]
///
/// The slider and the text fields are AppKit's, which `ImageRenderer` replaces
/// with a placeholder.
@MainActor
enum FanPreview {

    /// Handles the option if it is there. Returns whether it was.
    static func runIfRequested(_ args: [String]) -> Bool {
        guard let path = value(of: "--render-fan", in: args) else { return false }
        let isDark = value(of: "--appearance", in: args) != "light"
        let renderer = ImageRenderer(content: sample(value(of: "--state", in: args) ?? "curve", isDark: isDark))
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
              (try? png.write(to: URL(fileURLWithPath: path))) != nil
        else {
            FileHandle.standardError.write(Data("render failed\n".utf8))
            exit(1)
        }
        print("wrote \(path)")
        return true
    }

    private static func value(of option: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: option), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func sample(_ state: String, isDark: Bool) -> some View {
        content(state)
            .padding(20)
            .background(Palette(isDark ? .dark : .light).backdrop)
            .environment(\.colorScheme, isDark ? .dark : .light)
            .environment(\.isRenderedOffscreen, true)
    }

    @ViewBuilder private static func content(_ state: String) -> some View {
        let limits = FanLimits(minimum: 2317, maximum: 6550)!
        let curve = FanPreferences(mode: .curve)
        switch state {
        case "row":
            VStack(spacing: 0) {
                FanRow(rpm: 3120, hottest: 71, status: status(.automatic, 3120, 71), s: Scale(panelWidth: 340), onChoose: { _ in })
                FanRow(rpm: 6550, hottest: 101, status: status(.fixed(rpm: 6550), 6550, 101), s: Scale(panelWidth: 340), onChoose: { _ in })
                FanRow(rpm: 4100, hottest: 101, status: status(.curve(.standard(limits)), 4100, 101),
                       s: Scale(panelWidth: 340), onChoose: { _ in })
                FanRow(rpm: 0, hottest: 41, status: nil, s: Scale(panelWidth: 340))
                FanRow(rpm: nil, hottest: nil, status: nil, s: Scale(panelWidth: 340))
            }
        case "auto":
            page(FanPreferences(), .ready, status(.automatic, 2317, 58), 2317, 58, limits)
        case "fixed":
            page(FanPreferences(mode: .fixed, fixedRPM: 3000), .ready,
                 status(.fixed(rpm: 3000), 4480, 80, target: 3000), 4480, 80, limits)
        case "missing": page(curve, .missing, nil, 2317, 58, limits)
        case "outdated": page(curve, .outdated, nil, 2317, 58, limits)
        case "working": page(FanPreferences(), .working, nil, 2317, 58, limits)
        case "unknown": page(FanPreferences(), .unknown, nil, 2317, 58, limits)
        case "taken":
            page(curve, .ready, status(.automatic, 5200, 78, note: .takenByAnotherProgram), 5200, 78, limits)
        case "unreadable": page(FanPreferences(), .missing, nil, nil, 58, nil)
        default:
            page(curve, .ready, status(.curve(.standard(limits)), 4320, 72, target: 4330), 4320, 72, limits, point: 1)
        }
    }

    private static func status(_ command: FanCommand, _ rpm: Double, _ hottest: Double,
                               target: Double? = nil, note: FanStatus.Note? = nil) -> FanStatus {
        FanStatus(command: command, limits: FanLimits(minimum: 2317, maximum: 6550), rpm: rpm, target: target, hottest: hottest, note: note)
    }

    private static func page(_ saved: FanPreferences, _ state: HelperModel.State, _ fan: FanStatus?,
                             _ rpm: Double?, _ hottest: Double?, _ limits: FanLimits?, point: Int? = nil) -> some View {
        FanPage(helper: HelperModel(state: state, fan: fan, connection: StillHelper(fan)), rpm: rpm, hottest: hottest,
                limits: limits, saved: .constant(saved), hasOtherProgram: true, selectedPoint: point)
            .frame(width: 560)
    }
}

/// Repeats what the render was given, and obeys nothing.
@MainActor
private final class StillHelper: HelperConnection {
    let isInstalled = false
    private struct Absent: Error {}
    private let fan: FanStatus?

    init(_ fan: FanStatus?) { self.fan = fan }

    func fanStatus() async throws -> FanStatus {
        guard let fan else { throw Absent() }
        return fan
    }
    func setFan(_ command: FanCommand) async throws -> FanStatus { try await fanStatus() }
    func version() async -> Int? { nil }
    func setCharge(_ settings: ChargeSettings) async throws -> ChargeStatus { throw Absent() }
    func chargeToFullOnce(_ on: Bool) async throws -> ChargeStatus { throw Absent() }
    func chargeStatus() async throws -> ChargeStatus { throw Absent() }
    func powerReport() async throws -> PowerReport { throw Absent() }
    func setLid(_ staysAwake: Bool) async throws -> LidStatus { throw Absent() }
    func install() async throws { throw Absent() }
    func uninstall() async throws { throw Absent() }
}
