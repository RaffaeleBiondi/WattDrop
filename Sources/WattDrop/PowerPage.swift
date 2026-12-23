import WattDropKit
import SwiftUI

/// Where the Mac's power goes, by app and by component, and whether heat is
/// holding it back.
struct PowerPage: View {
    let data: WindowData
    @ObservedObject var helper: HelperModel

    /// The app list comes in one width for each text size, so it keeps the
    /// panel's and the figures take what is left beside it.
    private let s = Scale(panelWidth: Ref.width)

    var body: some View {
        PageScaffold(title: "Power") { width in
            HStack(alignment: .top, spacing: 24) {
                PageSection(title: PanelSections.apps.title) {
                    if data.rows.isEmpty { MeasuringText() } else { AppDrawList(rows: data.rows, s: s) }
                }
                .frame(width: s(Ref.contentWidth), alignment: .leading)
                VStack(alignment: .leading, spacing: 16) {
                    Figure(name: "The Mac is using", value: Format.flowWatts(data.snapshot.macLoad),
                           note: data.snapshot.devices.isEmpty ? nil : "Devices on its ports not included")
                    let heat = HeatState(helper.power?.thermalPressure, ProcessInfo.processInfo.thermalState)
                    Figure(name: "Thermal state", value: heat.name, note: heat.meaning)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HelperNeededRow(helper: helper, task: "Measuring the whole CPU",
                            caption: "It also measures the Neural Engine, system processes and thermal throttling. "
                                + "macOS asks for your password.")
            PageSection(title: PanelSections.hardware.title) {
                if let hardware = data.hardware {
                    HardwareView(breakdown: hardware, width: width).padding(.top, 4)
                } else {
                    MeasuringText()
                }
            }
        }
    }
}

/// The helper measures how hard macOS is holding the chip back. Without it there
/// is only the coarser state that macOS tells every app.
struct HeatState: Equatable {
    let name: String
    let meaning: String

    init(_ pressure: ThermalPressure?, _ state: ProcessInfo.ThermalState) {
        if let pressure {
            name = pressure.rawValue
            meaning = pressure.isThrottling
                ? "macOS is slowing the chip down to cool it"
                : "Heat is not slowing the chip down"
            return
        }
        switch state {
        case .nominal: (name, meaning) = ("Nominal", "Within normal limits, says macOS")
        case .fair: (name, meaning) = ("Fair", "Slightly raised, says macOS")
        case .serious: (name, meaning) = ("Serious", "High enough to cost speed, says macOS")
        case .critical: (name, meaning) = ("Critical", "macOS asks every app to do less")
        @unknown default: (name, meaning) = ("Unknown", "macOS reports a state WattDrop does not know")
        }
    }
}

private struct Figure: View {
    let name: String
    let value: String
    let note: String?

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme)
        VStack(alignment: .leading, spacing: 2) {
            Text(name)
                .font(.system(size: PageStyle.heading, weight: .semibold))
                .foregroundStyle(palette.label)
            Text(value)
                .font(.system(size: PageStyle.title, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(palette.label)
            if let note {
                Text(note)
                    .font(.system(size: PageStyle.caption))
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct MeasuringText: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text("Measuring\u{2026}")
            .font(.system(size: PageStyle.body))
            .foregroundStyle(Palette(scheme).muted)
            .frame(height: Ref.rowHeight)
    }
}
