import WattDropKit
import SwiftUI

/// The flows as the panel shows them, and one line from each of the other pages.
struct OverviewPage: View {
    let data: WindowData
    @ObservedObject var helper: HelperModel

    @Environment(\.openPage) private var openPage

    var body: some View {
        PageScaffold(title: "Overview") { width in
            let flows = min(430, ((width - Self.gap) * 0.66).rounded())
            HStack(alignment: .top, spacing: Self.gap) {
                FlowSummary(data: data, width: flows)
                VStack(spacing: 8) { tiles }
                    .frame(maxWidth: 260, maxHeight: .infinity)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static let gap: CGFloat = 18

    @ViewBuilder private var tiles: some View {
        tile("thermometer.medium", "Hottest sensor", hottest, .temperatures)
        tile("fanblades", "Fan", fan, .fan)
        tile("battery.75percent", "Charge limit", limit, .battery)
        tile("chart.bar.fill", "Top app", topApp, .power)
    }

    private func tile(_ symbol: String, _ name: String, _ reading: Reading, _ page: WindowPage) -> some View {
        OverviewTile(symbol: symbol, name: name, reading: reading, page: page.title) { openPage(page) }
    }

    /// What a tile says: a value, or the reason there is none.
    struct Reading {
        var value: String?
        var note: String?
    }

    private var hottest: Reading {
        data.hottest.map { Reading(value: PanelText.celsius($0)) } ?? Reading(note: "No reading")
    }

    private var fan: Reading {
        guard let rpm = data.fanRPM ?? helper.fan?.rpm else { return Reading(note: "No reading") }
        let control: String? = switch helper.fan?.command {
        case .automatic: "Auto"
        case .fixed: "Fixed"
        case .curve: "Curve"
        case nil: nil
        }
        return Reading(value: PanelText.rpm(rpm), note: control)
    }

    private var limit: Reading {
        switch helper.state {
        case .unknown, .working: return Reading(note: "Looking\u{2026}")
        case .missing: return Reading(note: "Needs the helper")
        case .outdated: return Reading(note: "Needs the helper updated")
        case .silent: return Reading(note: "The helper does not answer")
        case .ready: break
        }
        guard let limit = helper.charge?.registeredLimit ?? helper.charge?.settings?.limit else {
            return Reading(note: "No reading")
        }
        return Reading(value: limit >= 100 ? "Off" : "\(limit)%")
    }

    private var topApp: Reading {
        if data.rows.isEmpty { return Reading(note: "Measuring\u{2026}") }
        guard let top = data.rows.first(where: { !$0.isSystem }) else { return Reading(note: "None stands out") }
        return Reading(value: Format.appWatts(top.watts), note: top.name)
    }
}

/// Pill, diagram and runtime, drawn by the panel's own views at another scale.
private struct FlowSummary: View {
    let data: WindowData
    let width: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isRenderedOffscreen) private var isRenderedOffscreen

    var body: some View {
        let s = Scale(panelWidth: width / Ref.contentWidth * Ref.width)
        Group {
            if data.hasBattery {
                let flows = DisplayFlows(data.snapshot)
                VStack(spacing: 0) {
                    BatteryPillView(snapshot: data.snapshot, state: flows.battery,
                                    target: nil, floor: nil, s: s)
                    SankeyView(flows: flows, devices: data.snapshot.devices,
                               adapterRating: data.snapshot.adapterRating,
                               percent: data.snapshot.percent, s: s)
                        .environment(\.showsCurrent, !isRenderedOffscreen)
                        .padding(.top, s(Ref.diagramGap))
                    RuntimeCard(text: data.runtimeText, isPluggedIn: data.snapshot.externalConnected,
                                charge: data.charge, s: s)
                        .padding(.top, s(Ref.sectionGap))
                }
            } else {
                NoBatteryView(s: s).padding(.vertical, 40)
            }
        }
        .frame(width: width)
        .animation(reduceMotion ? nil : Motion.flow, value: data.snapshot)
    }
}

private struct OverviewTile: View {
    let symbol: String
    let name: String
    let reading: OverviewPage.Reading
    /// Title of the page it opens.
    let page: String
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        let palette = Palette(scheme)
        let shape = RoundedRectangle(cornerRadius: PageStyle.radius, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: symbol).frame(width: 15)
                    Text(name)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .opacity(isHovered ? 1 : 0.45)
                }
                .font(.system(size: PageStyle.caption))
                .foregroundStyle(palette.muted)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let value = reading.value {
                        Text(value)
                            .font(.system(size: 16, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(palette.label)
                            .layoutPriority(1)
                    }
                    if let note = reading.note {
                        Text(note)
                            .font(.system(size: reading.value == nil ? PageStyle.body : PageStyle.caption))
                            .foregroundStyle(palette.muted)
                    }
                }
                .lineLimit(1)
                .truncationMode(.tail)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(isHovered ? palette.bar(hovered: true) : palette.surface(.neutral), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(SpringyButtonStyle(depth: 0.97))
        .onHover { isHovered = $0 }
        .help("Open \(page)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue([reading.value, reading.note].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Opens \(page)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, action)
    }
}
