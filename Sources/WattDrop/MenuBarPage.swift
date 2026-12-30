import WattDropKit
import SwiftUI

/// Chooses what the menu-bar item and its panel show, next to the panel itself.
struct MenuBarPage: View {
    let data: WindowData
    @Binding var sections: [PanelSections]
    @Binding var style: Settings.MenuBarStyle
    @Binding var batteryIcon: Bool
    /// Which of the panel's bars are pulled down.
    var open: PanelSections = []
    /// Whether the system granted the key combination that opens the panel.
    var hasHotkey = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var selection: PanelSections?

    private static let previewScale: CGFloat = 0.58
    private static let rowHeight: CGFloat = 34
    private static let styleWidth = PageStyle.popUpWidth(Settings.MenuBarStyle.allCases.map(\.title))

    var body: some View {
        PageScaffold(title: "Menu Bar") { _ in
            HStack(alignment: .top, spacing: 24) {
                preview
                VStack(alignment: .leading, spacing: PageStyle.sectionGap) {
                    PageSection(title: "Menu bar item") { itemSettings }
                    PageSection(title: "Sections of the panel") { sectionList }
                }
            }
        }
    }

    // MARK: - preview

    private var preview: some View {
        VStack(alignment: .trailing, spacing: 6) {
            MenuBarStrip(icon: batteryIcon ? .battery(for: data.snapshot)
                             : .drop(pluggedIn: data.snapshot.externalConnected),
                         text: style.text(for: data.snapshot))
            ScaledDown(scale: Self.previewScale) {
                PanelView(data: data, sections: sections, open: open)
                    .background(Palette(scheme).backdrop)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Palette(scheme).barEdge, lineWidth: 1))
                    .scaleEffect(Self.previewScale, anchor: .topLeading)
            }
            .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.14), radius: 10, y: 4)
        }
        .frame(width: Settings.panelWidth * Self.previewScale)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of the panel")
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 16, style: .continuous) }

    // MARK: - settings

    private var itemSettings: some View {
        PageCard {
            PageRow(title: "Shows") {
                Picker("Shows", selection: $style) {
                    ForEach(Settings.MenuBarStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(minWidth: Self.styleWidth)
                .fixedSize()
            }
            PageDivider()
            PageRow(title: "Battery icon", caption: "The charge level in place of the drop") {
                Toggle("Battery icon", isOn: $batteryIcon).switchStyle()
            }
            if hasHotkey {
                PageDivider()
                PageRow(title: "Open from the keyboard", caption: "Also when the menu bar has no room for the item") {
                    Text("\u{2325}\u{2318}P").foregroundStyle(Palette(scheme).muted)
                }
            }
        }
    }

    private var sectionList: some View {
        let listed = PanelLayout.all(sections)
        return VStack(alignment: .leading, spacing: 8) {
            List(selection: $selection) {
                ForEach(listed, id: \.self) { row($0) }
                    .onMove { source, destination in
                        guard let from = source.first else { return }
                        change { PanelLayout.moving(from: from, to: destination, in: $0) }
                    }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .environment(\.defaultMinListRowHeight, Self.rowHeight)
            .frame(height: Self.rowHeight * CGFloat(listed.count))
            .padding(.vertical, 5)
            .background(Palette(scheme).surface(.neutral),
                        in: RoundedRectangle(cornerRadius: PageStyle.radius, style: .continuous))

            HStack(spacing: 6) {
                step("Move up", "chevron.up", by: -1, key: .upArrow)
                step("Move down", "chevron.down", by: 1, key: .downArrow)
                Text("Drag, or select one and press \u{2325}\u{2318}\u{2191} or \u{2325}\u{2318}\u{2193}.")
                    .font(.system(size: PageStyle.caption))
                    .foregroundStyle(Palette(scheme).muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ section: PanelSections) -> some View {
        let isOn = sections.contains(section)
        let palette = Palette(scheme)
        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11))
                .foregroundStyle(palette.muted)
                .opacity(isOn ? 1 : 0)
                .accessibilityHidden(true)
            Text(section.title)
                .font(.system(size: PageStyle.body))
                .foregroundStyle(isOn ? palette.label : palette.muted)
                .lineLimit(1)
            Spacer(minLength: 0)
            Toggle(section.title, isOn: Binding(
                get: { isOn },
                set: { on in change { on ? PanelLayout.adding(section, to: $0) : PanelLayout.removing(section, from: $0) } }
            ))
            .switchStyle()
        }
        .frame(height: Self.rowHeight)
        .listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6))
        .listRowSeparator(.hidden)
        .moveDisabled(!isOn)
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            if canMove(section, by: -1) { Button("Move up") { move(section, by: -1) } }
            if canMove(section, by: 1) { Button("Move down") { move(section, by: 1) } }
        }
    }

    private func step(_ name: String, _ symbol: String, by places: Int, key: KeyEquivalent) -> some View {
        Button { if let selection { move(selection, by: places) } } label: {
            Image(systemName: symbol).frame(width: 14, height: 12)
        }
        .controlSize(.small)
        .keyboardShortcut(key, modifiers: [.option, .command])
        .disabled(!(selection.map { canMove($0, by: places) } ?? false))
        .help(name)
        .accessibilityLabel(name)
    }

    private func canMove(_ section: PanelSections, by places: Int) -> Bool {
        let shown = PanelLayout.cleaned(sections)
        return PanelLayout.moving(section, by: places, in: shown) != shown
    }

    private func move(_ section: PanelSections, by places: Int) {
        change { PanelLayout.moving(section, by: places, in: $0) }
    }

    private func change(_ edit: ([PanelSections]) -> [PanelSections]) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { sections = edit(sections) }
    }
}

/// The end of a menu bar, with the item in it.
private struct MenuBarStrip: View {
    let icon: StatusIcon
    let text: String

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 3) {
            if let image = icon.image { Image(nsImage: image).renderingMode(.template) }
            if !text.isEmpty { Text(text).monospacedDigit() }
        }
        .font(.system(size: 13))
        .foregroundStyle(Palette(scheme).label)
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(Palette(scheme).surface(.neutral), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// Takes up only the room its contents need once they are drawn smaller. The
/// contents bring the matching `scaleEffect`, anchored at the top left.
private struct ScaledDown: Layout {
    let scale: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: .unspecified)
    }
}

extension Settings.MenuBarStyle {
    /// What stands next to the icon.
    func text(for snapshot: PowerSnapshot) -> String {
        switch self {
        case .iconOnly: ""
        case .iconAndPercent: "\(Int(snapshot.percent.rounded()))%"
        case .iconAndWatts: String(format: "%.0fW", snapshot.systemLoad)
        }
    }
}

extension StatusIcon {
    static func battery(for snapshot: PowerSnapshot) -> StatusIcon {
        if snapshot.isCharging { return .battery("battery.100.bolt") }
        switch snapshot.percent {
        case ..<10: return .battery("battery.0")
        case ..<35: return .battery("battery.25")
        case ..<60: return .battery("battery.50")
        case ..<85: return .battery("battery.75")
        default: return .battery("battery.100")
        }
    }
}

extension Toggle {
    /// The switch every page uses. Its label is read out, not drawn.
    func switchStyle() -> some View { toggleStyle(.switch).labelsHidden().controlSize(.small) }
}

private extension PanelView {
    /// The panel as it would be now, with nothing to click.
    init(data: WindowData, sections: [PanelSections], open: PanelSections) {
        self.init(snapshot: data.snapshot, rows: data.rows, runtimeText: data.runtimeText,
                  charge: data.charge, session: data.session, awake: data.awake,
                  sections: sections, open: open, history: data.history, hardware: data.hardware,
                  hottest: data.hottest, fanRPM: data.fanRPM,
                  stayAwake: data.stayAwake.map { model in
                      AnyView(StayAwakeRow(model: model, s: Scale(panelWidth: Settings.panelWidth), isLive: false))
                  },
                  stayAwakeNote: StayAwakeText.note(data.stayAwake?.state.hold), hasBattery: data.hasBattery)
    }
}
