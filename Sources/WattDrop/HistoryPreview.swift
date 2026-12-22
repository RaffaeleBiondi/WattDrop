import AppKit
import WattDropKit
import SwiftUI

/// Renders the history chart offscreen from a made-up day, so its look can be
/// checked without waiting for a real one.
///
///     --render-history out.png [--appearance light|dark] [--window 10m|1h|24h] [--empty] [--hide-input]
@MainActor
enum HistoryPreview {
    /// False when the arguments ask for something else.
    static func run(_ args: [String]) -> Bool {
        guard let path = value(of: "--render-history", in: args) else { return false }
        let isDark = value(of: "--appearance", in: args) != "light"
        let window: PowerHistory.Window = switch value(of: "--window", in: args) {
        case "10m": .tenMinutes
        case "1h": .oneHour
        default: .day
        }
        let history = args.contains("--empty") ? PowerHistory() : sampleDay()

        let view = HistoryView(
            points: history.series(for: window), totals: history.totals(for: window),
            current: HistoryWatts(.chargingWithPhone),
            window: .constant(window),
            hidden: .constant(args.contains("--hide-input") ? [.input] : [])
        )
        .padding(13.5)
        .frame(width: 340)
        .background(isDark ? Color(red: 44 / 255, green: 45 / 255, blue: 53 / 255)
                           : Color(red: 246 / 255, green: 246 / 255, blue: 248 / 255))
        .environment(\.colorScheme, isDark ? .dark : .light)

        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        let began = ProcessInfo.processInfo.systemUptime
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
              (try? png.write(to: URL(fileURLWithPath: path))) != nil
        else {
            FileHandle.standardError.write(Data("render failed\n".utf8))
            exit(1)
        }
        let took = (ProcessInfo.processInfo.systemUptime - began) * 1000
        print("wrote \(path) (\(image.width) x \(image.height), \(Int(took)) ms)")
        return true
    }

    private static func value(of name: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// Unplugged in the evening, asleep overnight, then charging with a phone
    /// attached: every colour, a crossing of zero and gaps in all three windows.
    static func sampleDay() -> PowerHistory {
        var history = PowerHistory()
        let end = Calendar.current.date(
            from: DateComponents(year: 2026, month: 6, day: 16, hour: 15, minute: 42))!
        var ago = 86_400.0
        while ago >= 0 {
            let asleep = (24_000...50_000).contains(ago) || (1500...1900).contains(ago)
                || (200...260).contains(ago)
            if asleep {
                history.interrupt()
            } else {
                history.add(reading(secondsAgo: ago), at: 100_000 - ago, wallClock: end - ago)
            }
            // The cadences the app really uses.
            ago -= ago > 7200 ? 15 : ago > 600 ? 3 : 1
        }
        return history
    }

    private static func reading(secondsAgo ago: Double) -> PowerSnapshot {
        let mac = 24 + 9 * sin(ago / 5200) + 6 * sin(ago / 700) + 3 * sin(ago / 47) + 2 * sin(ago / 9)
        let phone = ago < 2700 ? 12 * min(1, (2700 - ago) / 120) : 0
        let load = mac + phone
        let plugged = !(62_000...80_000).contains(ago) && !(12_000...20_000).contains(ago)
            && !(2900...3300).contains(ago) && !(380...470).contains(ago)
        // The pack fills after each stretch without a cable, tapering off.
        let charge = max(0, ago > 80_000 ? 8 : ago > 50_000 ? 34 - (62_000 - ago) / 300
                            : ago > 20_000 ? 0 : ago > 3300 ? 28 - (12_000 - ago) / 300
                            : 14 - (2900 - ago) / 400)
        return PowerSnapshot(
            externalConnected: plugged,
            adapterPower: plugged ? load + charge : 0,
            batteryPower: plugged ? charge : -load,
            systemLoad: load,
            devices: phone > 0
                ? [DevicePower(id: "Port-USB-C@1", name: "iPhone", kind: .phone,
                               port: "USB-C port 1", watts: phone)] : [])
    }
}
