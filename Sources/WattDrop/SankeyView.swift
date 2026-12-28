import WattDropKit
import SwiftUI

/// The power-flow diagram: what supplies power on the left, what uses it on the
/// right, and ribbons whose thickness is the wattage flowing through them.
struct SankeyView: View {
    let flows: DisplayFlows
    var devices: [DevicePower] = []
    var adapterRating: AdapterRating?
    /// Charge level, 0...100, for the battery's icon.
    var percent: Double = 100
    let s: Scale

    @Environment(\.colorScheme) private var scheme
    @Environment(\.showsCurrent) private var showsCurrent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The card under the pointer, whose ribbons stand out.
    @State private var hovered: FlowNodeID?
    @State private var clicks: [FlowNodeID: Int] = [:]
    private var palette: Palette { Palette(scheme) }
    private var joint: CardJoint {
        CardJoint(cornerRadius: s(Ref.nodeRadius), filletRadius: s(Ref.filletRadius))
    }

    var body: some View {
        let w = s(Ref.contentWidth)
        let h = SankeyLayout.preferredHeight(for: flows, config: s.sankey)
        let layout = SankeyLayout.make(
            for: flows, in: CGRect(x: 0, y: 0, width: w, height: h), config: s.sankey)

        ZStack(alignment: .topLeading) {
            ForEach(layout.links) { link in
                ribbon(link)
                    .frame(width: w, height: h)
                    .opacity(isAside(link) ? 0.4 : 1)
                    .runsOut(from: link.xRange.lowerBound - s(Ref.ribbonTuck), to: link.xRange.upperBound + s(Ref.ribbonTuck))
                    .transition(.opacity)
            }
            // The battery's card fades out on one side and in on the other when
            // it turns around; sliding across would drag it over the ribbons.
            ForEach(layout.nodes, id: \.place) { node in
                card(node)
                    .scaleEffect(hovered == node.id && !reduceMotion ? 1.035 : 1)
                    .arrives(node.isSource ? 1 : 3.5, from: 0.7, rising: 0)
                    .position(x: node.frame.midX, y: node.frame.midY)
                    .transition(.opacity)
            }
            ForEach(layout.links.filter(\.needsNumber)) { link in
                number(on: link).arrives(6, from: 0.5, rising: 0).transition(.opacity)
            }
        }
        .frame(width: w, height: h)
        .animation(reduceMotion ? nil : Bounce.hover, value: hovered)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Power flow")
    }

    private func isAside(_ link: SankeyLink) -> Bool {
        guard let hovered else { return false }
        return link.from != hovered && link.to != hovered
    }

    // MARK: - ribbons

    private func ribbon(_ link: SankeyLink) -> some View {
        let shape = RibbonShape(link, joint: joint, tuck: s(Ref.ribbonTuck))
        let (from, to) = (tone(link.from, isSource: true), tone(link.to, isSource: false))
        return ZStack(alignment: .topLeading) {
            shape.fill(LinearGradient(
                // As pale as the cards where it meets them, so that no edge shows.
                colors: [palette.surface(from), palette.stream(from, to, fade: fade(link)), palette.surface(to)],
                startPoint: UnitPoint(x: shape.x0 / s(Ref.contentWidth), y: 0),
                endPoint: UnitPoint(
                    x: (shape.x0 + (shape.x1 - shape.x0) * fade(link)) / s(Ref.contentWidth), y: 0)))
            if showsCurrent, !reduceMotion {
                Current(color: NSColor(palette.base(to)), watts: link.power, spacing: s(Ref.contentWidth) * 0.2)
                    .clipShape(shape)
                    .allowsHitTesting(false)
            }
            if link.endY.upperBound - link.endY.lowerBound >= s(Ref.chevronRoom) {
                let x = shape.x1 - s(Ref.chevronInset)
                Chevron()
                    .stroke(palette.base(to), style: StrokeStyle(
                        lineWidth: s(1.5), lineCap: .round, lineJoin: .round))
                    .frame(width: s(Ref.chevronHeight / 2), height: s(Ref.chevronHeight))
                    .position(x: x, y: shape.centre(atX: x))
            }
        }
        .accessibilityHidden(true)
    }

    /// How far along the ribbon its colour has fully turned.
    private func fade(_ link: SankeyLink) -> CGFloat {
        link.from == .adapter ? Ref.adapterFade : 1
    }

    /// Shown only for a figure that neither card carries.
    private func number(on link: SankeyLink) -> some View {
        let shape = RibbonShape(link)
        let x = (shape.x0 + shape.x1) / 2
        let (from, to) = (tone(link.from, isSource: true), tone(link.to, isSource: false))
        return Text(Format.flowWatts(link.power))
            .font(.system(size: s(Ref.ribbonFigure), weight: .medium))
            .monospacedDigit()
            .foregroundStyle(palette.label)
            .padding(.horizontal, s(Ref.ribbonBeadInset))
            .frame(height: s(Ref.ribbonBeadHeight))
            .background(Capsule().fill(palette.midway(from, to, fade: fade(link))))
            .fixedSize()
            .accessibilityLabel("\(link.power, specifier: "%.2f") watts from \(name(link.from)) to \(name(link.to))")
            .position(x: x, y: shape.centre(atX: x))
    }

    // MARK: - cards

    private func card(_ node: SankeyNode) -> some View {
        let tone = tone(node.id, isSource: node.isSource)
        // Only the corners on the ribbon's side ever have to give way.
        let round = min(s(Ref.nodeRadius), node.frame.height / 2)
        let inner = min(round, joint.corner(shoulder: node.shoulder))
        return UnevenRoundedRectangle(
            topLeadingRadius: node.isSource ? round : inner,
            bottomLeadingRadius: node.isSource ? round : inner,
            bottomTrailingRadius: node.isSource ? inner : round,
            topTrailingRadius: node.isSource ? inner : round,
            style: .circular
        )
        .fill(palette.surface(tone))
        .overlay {
            contents(node, tone: tone).padding(.horizontal, s(Ref.nodeInset))
        }
        .frame(width: node.frame.width, height: node.frame.height)
        .contentShape(Rectangle())
        .onHover { isInside in
            if isInside { hovered = node.id } else if hovered == node.id { hovered = nil }
        }
        .onTapGesture { clicks[node.id, default: 0] += 1 }
        .help(tooltip(node))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(node))
    }

    @ViewBuilder
    private func contents(_ node: SankeyNode, tone: Tone) -> some View {
        VStack(spacing: s(2)) {
            if case .device(let id) = node.id {
                HStack(spacing: s(3)) {
                    Image(systemName: device(id)?.kind.symbol ?? DeviceKind.other.symbol)
                        .font(.system(size: s(Ref.deviceIcon)))
                        .foregroundStyle(palette.base(tone))
                        .symbolEffect(.bounce, value: clicks[node.id, default: 0])
                    Text(name(node.id))
                        .font(.system(size: s(Ref.nodeCaption), weight: .medium))
                        .foregroundStyle(palette.text(tone))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            } else {
                Image(systemName: symbol(node.id))
                    .font(.system(size: s(Ref.nodeIcon)))
                    .foregroundStyle(palette.base(tone))
                    .symbolEffect(.bounce, value: clicks[node.id, default: 0])
                    .frame(height: s(Ref.nodeIcon))
            }

            figure(node, tone: tone)

            if node.id == .adapter, let adapterRating {
                Text(Format.adapterRating(adapterRating))
                    .font(.system(size: s(Ref.nodeCaption)))
                    .foregroundStyle(palette.text(tone))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func figure(_ node: SankeyNode, tone: Tone) -> some View {
        HStack(spacing: s(3)) {
            Text(Format.flowWatts(node.power))
                .font(.system(size: s(Ref.nodeFigure), weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(palette.text(tone))
                .lineLimit(1)
                .fixedSize()
            if isDated(node.id) {
                Image(systemName: "clock")
                    .font(.system(size: s(8), weight: .medium))
                    .foregroundStyle(palette.text(tone))
            }
        }
    }

    // MARK: - what each node is

    private func tone(_ id: FlowNodeID, isSource: Bool) -> Tone {
        switch id {
        case .adapter: return .adapter
        case .mac: return .mac
        case .battery: return isSource ? .discharging : .charging
        case .device: return .device
        }
    }

    private func symbol(_ id: FlowNodeID) -> String {
        switch id {
        case .adapter: return "powerplug.portrait.fill"
        case .mac: return "laptopcomputer"
        case .battery:
            switch percent {
            case ..<10: return "battery.0percent"
            case ..<35: return "battery.25percent"
            case ..<60: return "battery.50percent"
            case ..<85: return "battery.75percent"
            default: return "battery.100percent"
            }
        case .device: return DeviceKind.other.symbol
        }
    }

    private func device(_ id: String) -> DevicePower? { devices.first { $0.id == id } }

    private func name(_ id: FlowNodeID) -> String {
        switch id {
        case .adapter: return "Power adapter"
        case .mac: return "Mac"
        case .battery: return "Battery"
        case .device(let id): return device(id)?.name ?? "Device"
        }
    }

    /// True for a reading the system refreshes only about once a minute.
    private func isDated(_ id: FlowNodeID) -> Bool {
        if case .device(let id) = id { return device(id)?.source == .registry }
        return false
    }

    private func tooltip(_ node: SankeyNode) -> String {
        let watts = Format.flowWatts(node.power)
        switch node.id {
        case .adapter:
            let rating = adapterRating.map { " (\(Format.adapterRating($0)))" } ?? ""
            return "Power adapter\(rating)\nDelivering \(watts)"
        case .mac:
            return "This Mac, without its accessories\nUsing \(watts)"
        case .battery:
            return node.isSource ? "Battery\nSupplying \(watts)" : "Battery\nCharging at \(watts)"
        case .device(let id):
            guard let device = device(id) else { return watts }
            var lines = [device.name, "\(device.port): \(watts)"]
            if !device.children.isEmpty {
                lines.append("Connected through it: " + device.children.joined(separator: ", "))
            }
            if device.isBlocked {
                lines.append("macOS is not letting it exchange data yet.")
                lines.append("Unlock it or allow the accessory to see its name.")
            }
            if device.source == .registry { lines.append("Reading \u{2248}1 min old") }
            return lines.joined(separator: "\n")
        }
    }

    private func spoken(_ node: SankeyNode) -> String {
        let watts = String(format: "%.2f watts", node.power)
        switch node.id {
        case .adapter:
            let rating = adapterRating.map { ", " + Format.adapterRating($0).replacingOccurrences(of: " W", with: " watts") }
            return "Power adapter, delivering \(watts)\(rating ?? "")"
        case .mac: return "Mac, using \(watts)"
        case .battery: return node.isSource ? "Battery, supplying \(watts)" : "Battery, charging at \(watts)"
        case .device: return "\(name(node.id)), using \(watts)" + (isDated(node.id) ? ", about a minute old" : "")
        }
    }
}

private extension SankeyNode {
    struct Place: Hashable {
        let id: FlowNodeID
        let isSource: Bool
    }
    var place: Place { Place(id: id, isSource: isSource) }
}

extension DeviceKind {
    var symbol: String {
        switch self {
        case .phone: return "iphone"
        case .tablet: return "ipad"
        case .earbuds: return "airpods"
        case .headphones: return "headphones"
        case .storage: return "externaldrive.fill"
        case .display: return "display"
        case .hub: return "rectangle.connected.to.line.below"
        case .keyboard: return "keyboard.fill"
        case .mouse: return "computermouse.fill"
        case .watch: return "applewatch"
        case .other: return "cable.connector"
        }
    }
}

private struct Chevron: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        return p
    }
}
