import Foundation
import WattDropKit

/// `--ports`: what every port reads, next to the registry's slower figure and
/// what one reading costs. For checking the numbers on a new machine; no serial
/// numbers or controller identifiers are printed, so the output can be shared.
enum PortsProbe {
    static func run(ticks: Int = 10) {
        let smc = SMCReader()
        let ports = PortPowerReader()
        if smc == nil { print("no AppleSMC: registry figures only") }

        for tick in 1...ticks {
            guard let battery = SmartBatteryReader.rawProperties() else { print("no battery"); return }
            let onMains = PowerReader.readPowerSources()?.externalConnected ?? false

            // The very call the app makes, timed without the reads around it.
            let start = DispatchTime.now().uptimeNanoseconds
            let devices = ports.read(
                smc: smc, battery: battery, externalConnected: onMains,
                at: ProcessInfo.processInfo.systemUptime)
            let cost = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6

            print(String(format: "\n%2d/%d  one read %.2f ms%@  %@", tick, ticks, cost,
                         tick == 1 ? " (with discovery)" : "", onMains ? "on mains" : "on battery"))
            print("  chan  port              V       A       W   role  registry W")
            for c in ports.channelReadings(smc: smc, battery: battery) {
                let watts = c.volts.flatMap { v in c.amps.map { v * $0 } }
                print("  \(pad(c.channel, 4))  \(pad(c.port, 14))\(number(c.volts))\(number(c.amps))"
                      + "\(number(watts))   \(pad(c.role.map(String.init) ?? "-", 4))\(number(c.registryWatts))")
            }
            if devices.isEmpty { print("  no device") }
            for d in devices {
                let inside = d.children.isEmpty ? "" : "  [\(d.children.joined(separator: ", "))]"
                print(String(format: "  -> %.2f W  %@  %@  .%@  %@%@", d.watts, d.port, d.name,
                             d.kind.rawValue, d.source == .live ? "live" : "registry",
                             inside + (d.isBlocked ? "  data blocked by macOS" : "")))
            }
            if tick < ticks { Thread.sleep(forTimeInterval: 1) }
        }
    }

    private static func pad(_ text: String, _ width: Int) -> String {
        text.padding(toLength: max(width, text.count), withPad: " ", startingAt: 0)
    }

    private static func number(_ value: Double?) -> String {
        value.map { String(format: "%8.2f", $0) } ?? "       -"
    }
}
