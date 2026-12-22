import AppKit
import WattDropKit
import SwiftUI

/// Draws the hardware section offscreen, so that its look can be checked
/// without opening the panel:
///
///     WattDrop --render-hardware out.png --appearance light|dark [--live | --state whole|scaled|settling]
@MainActor
enum HardwarePreview {

    /// Handles the option if it is there. Returns whether it was.
    static func runIfRequested(_ args: [String]) -> Bool {
        guard let path = value(of: "--render-hardware", in: args) else { return false }
        let isDark = value(of: "--appearance", in: args) != "light"
        let breakdown = args.contains("--live")
            ? live() : sample(value(of: "--state", in: args) ?? "partial")

        // What the popover's material comes to over an ordinary desktop.
        let backdrop = isDark
            ? Color(red: 44 / 255, green: 45 / 255, blue: 53 / 255)
            : Color(red: 236 / 255, green: 236 / 255, blue: 240 / 255)
        let view = HardwareView(breakdown: breakdown)
            .padding(13.5)
            .frame(width: 340)
            .background(backdrop)
            .environment(\.colorScheme, isDark ? .dark : .light)

        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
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

    static func sample(_ state: String) -> HardwareBreakdown {
        let processes = ProcessCPUPower(performanceWatts: 9.65, efficiencyWatts: 1.63)
        let fan = [FanReading(rpm: 2317)]
        switch state {
        case "whole":
            // An earlier macOS, where every counter works.
            return HardwareBreakdown(
                macLoad: 32.4,
                energy: EnergyReadings(cpuCounter: .working, cpu: 14.2, performanceCores: 11.9,
                                       efficiencyCores: 2.3, gpu: 3.1, neuralEngine: 0, memory: 1.4),
                processes: processes, fans: [FanReading(rpm: 2317), FanReading(rpm: 2502)])
        case "scaled":
            return HardwareBreakdown(
                macLoad: 9, energy: EnergyReadings(cpuCounter: .frozen, gpu: 0.03),
                processes: processes, fans: [FanReading(rpm: 0)])
        case "settling":
            return HardwareBreakdown(
                macLoad: 32.4, energy: nil, processes: processes, fans: fan, isSettling: true)
        default:
            return HardwareBreakdown(
                macLoad: 32.4, energy: EnergyReadings(cpuCounter: .frozen, gpu: 2.4),
                processes: processes, fans: fan)
        }
    }

    /// The sequence the panel goes through, on this Mac, printed as well.
    private static func live() -> HardwareBreakdown {
        let reader = PowerReader()
        let apps = AppEnergySampler()
        let hardware = HardwareSampler()
        hardware.start()
        defer { hardware.stop() }

        apps.rebaseline()
        var breakdown = hardware.sample(macLoad: reader.read()?.macLoad ?? 0, processes: nil)
        for _ in 0..<3 {
            Thread.sleep(forTimeInterval: 3)
            let listed = apps.sample(appNames: RunningApps.names()).reduce(0) { $0 + $1.watts }
            let load = reader.read()?.macLoad ?? 0
            breakdown = hardware.sample(macLoad: load, processes: apps.cpuPower)
            let rows = (breakdown?.rows ?? []).map {
                "\($0.component.rawValue) \(String(format: "%.3f", $0.watts)) W (\(HardwareFormat.percent($0.share)))"
            }
            print(String(format: "load %.2f W, app list %.2f W: ", load, listed) + rows.joined(separator: ", "),
                  "fans", breakdown.flatMap { HardwareFormat.fans($0.fans) } ?? "none")
        }
        return breakdown ?? HardwareBreakdown(macLoad: 0, energy: nil, processes: nil)
    }
}
