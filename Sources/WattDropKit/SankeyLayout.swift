import CoreGraphics
import Foundation

public struct SankeyNode: Equatable, Sendable, Identifiable {
    public let id: FlowNodeID
    /// Which column the node sits in: sources on the left, sinks on the right.
    public let isSource: Bool
    public let centiwatts: Int
    public let frame: CGRect
    /// Bare edge above, and equally below, the ribbons this node touches.
    public let shoulder: CGFloat

    /// Watts flowing through the node.
    public var power: Double { Double(centiwatts) / 100 }
}

public struct SankeyLink: Equatable, Sendable, Identifiable {
    /// Bare card edge beyond a ribbon's top and bottom, where a fillet can go.
    /// Nil on a side that touches another ribbon.
    public struct Shoulders: Equatable, Sendable {
        public var top: CGFloat?
        public var bottom: CGFloat?
    }
    public struct ID: Hashable, Sendable {
        public let from: FlowNodeID
        public let to: FlowNodeID
    }

    public let from: FlowNodeID
    public let to: FlowNodeID
    public let centiwatts: Int
    /// True when neither end shows this figure, because both ends split.
    public let needsNumber: Bool
    /// Vertical span where the ribbon leaves the source node.
    public let startY: ClosedRange<CGFloat>
    /// Vertical span where the ribbon enters the target node.
    public let endY: ClosedRange<CGFloat>
    public let startShoulders: Shoulders
    public let endShoulders: Shoulders
    /// Horizontal span the ribbon covers, card edge to card edge.
    public let xRange: ClosedRange<CGFloat>

    public var id: ID { ID(from: from, to: to) }
    public var power: Double { Double(centiwatts) / 100 }
}

public struct SankeyLayout: Equatable, Sendable {
    public var nodes: [SankeyNode]
    public var links: [SankeyLink]
    /// Points of height per watt, the same for every ribbon. Zero when there
    /// is no flow.
    public var scale: CGFloat

    /// The least height at which each kind of card still holds its contents.
    public struct MinHeights: Equatable, Sendable {
        public var adapter: CGFloat
        public var battery: CGFloat
        public var mac: CGFloat
        public var device: CGFloat

        public init(adapter: CGFloat, battery: CGFloat, mac: CGFloat, device: CGFloat) {
            self.adapter = adapter
            self.battery = battery
            self.mac = mac
            self.device = device
        }

        public subscript(id: FlowNodeID) -> CGFloat {
            switch id {
            case .adapter: return adapter
            case .battery: return battery
            case .mac: return mac
            case .device: return device
            }
        }
    }

    public struct Config: Equatable, Sendable {
        /// Width of a node card.
        public var nodeWidth: CGFloat
        /// Vertical space between two nodes stacked in the same column.
        public var nodePadding: CGFloat
        /// Bare edge a card keeps above and below its ribbons, however thick
        /// they are. Without it a busy card and its ribbon merge into a slab.
        public var shoulder: CGFloat
        public var minHeights: MinHeights

        public init(nodeWidth: CGFloat, nodePadding: CGFloat, shoulder: CGFloat = 0, minHeights: MinHeights) {
            self.nodeWidth = nodeWidth
            self.nodePadding = nodePadding
            self.shoulder = shoulder
            self.minHeights = minHeights
        }
    }

    /// A height that suits the number of nodes: the minimum the fuller column
    /// needs, plus some for the wattage to show in, and never less than the
    /// simple states look good at. One card each side needs less: with nothing
    /// to branch, more height would only be a thicker bar.
    public static func preferredHeight(for flows: DisplayFlows, config: Config) -> CGFloat {
        if flows.sources.count <= 1, flows.sinks.count <= 1 { return 1.6 * config.minHeights.adapter }
        let simple = 2.5 * config.minHeights.adapter
        let slack = 0.5 * config.minHeights.adapter
        let tallest = [flows.sources, flows.sinks].map { column -> CGFloat in
            let gaps = CGFloat(max(0, column.count - 1)) * config.nodePadding
            return column.reduce(gaps) { $0 + config.minHeights[$1.id] }
        }.max() ?? 0
        return max(simple, tallest + slack)
    }

    /// Lay the diagram out inside `rect`.
    ///
    /// Ribbons are strictly to scale. A card is as tall as its ribbons plus a
    /// shoulder at each end, until that would leave it too small to read; then
    /// it keeps its minimum and its ribbons meet the middle of its edge.
    public static func make(for flows: DisplayFlows, in rect: CGRect, config: Config) -> SankeyLayout {
        guard !flows.sources.isEmpty, !flows.sinks.isEmpty else {
            return SankeyLayout(nodes: [], links: [], scale: 0)
        }

        let columns = [flows.sources, flows.sinks].map { Column($0, height: rect.height, config: config) }
        let scale = columns.map(\.largestScale).min() ?? 0

        var nodes: [SankeyNode] = []
        for (column, isSource) in zip(columns, [true, false]) {
            let heights = column.heights(at: scale)
            let stack = heights.reduce(0, +) + CGFloat(heights.count - 1) * config.nodePadding
            var y = rect.midY - stack / 2
            for (flow, height) in zip(column.flows, heights) {
                nodes.append(SankeyNode(
                    id: flow.id, isSource: isSource, centiwatts: flow.centiwatts,
                    frame: CGRect(x: isSource ? rect.minX : rect.maxX - config.nodeWidth,
                                  y: y, width: config.nodeWidth, height: height),
                    shoulder: max(0, height - CGFloat(flow.watts) * scale) / 2
                ))
                y += height + config.nodePadding
            }
        }
        let xRange = (rect.minX + config.nodeWidth)...max(rect.minX + config.nodeWidth,
                                                          rect.maxX - config.nodeWidth)
        return SankeyLayout(nodes: nodes, links: connect(nodes, scale: scale, xRange: xRange), scale: scale)
    }

    /// Matches the two columns from the top down, each source spent before the
    /// next is touched (the north-west corner rule). Both columns are used up
    /// in order, so ribbons cannot cross, and they add up to their nodes.
    ///
    /// Which source feeds which sink is a **convention**, not a measurement:
    /// behind the adapter and the battery there is a single rail, and nobody
    /// can say whose watts reached the phone. Giving the adapter the top of the
    /// list says what matters, that the battery covers what it cannot.
    private static func connect(
        _ nodes: [SankeyNode], scale: CGFloat, xRange: ClosedRange<CGFloat>
    ) -> [SankeyLink] {
        let sources = nodes.filter(\.isSource), sinks = nodes.filter { !$0.isSource }
        var links: [SankeyLink] = []
        var (i, j) = (0, 0)
        // Centiwatts of the current source and sink already spoken for.
        var (spent, filled) = (0, 0)
        while i < sources.count, j < sinks.count {
            let (source, sink) = (sources[i], sinks[j])
            let amount = min(source.centiwatts - spent, sink.centiwatts - filled)
            func span(_ node: SankeyNode, _ used: Int) -> ClosedRange<CGFloat> {
                let top = node.frame.minY + node.shoulder + CGFloat(used) / 100 * scale
                return top...(top + CGFloat(amount) / 100 * scale)
            }
            func shoulders(_ node: SankeyNode, _ used: Int) -> SankeyLink.Shoulders {
                .init(top: used == 0 ? node.shoulder : nil,
                      bottom: used + amount == node.centiwatts ? node.shoulder : nil)
            }
            links.append(SankeyLink(
                from: source.id, to: sink.id, centiwatts: amount,
                needsNumber: amount != source.centiwatts && amount != sink.centiwatts,
                startY: span(source, spent), endY: span(sink, filled),
                startShoulders: shoulders(source, spent), endShoulders: shoulders(sink, filled),
                xRange: xRange
            ))
            spent += amount
            filled += amount
            if spent == source.centiwatts { (i, spent) = (i + 1, 0) }
            if filled == sink.centiwatts { (j, filled) = (j + 1, 0) }
        }
        return links
    }

    /// One side of the diagram and the scale it could take by itself.
    private struct Column {
        let flows: [DisplayFlows.Flow]
        let minimums: [CGFloat]
        /// Both shoulders of a card together.
        let margin: CGFloat
        let largestScale: CGFloat

        init(_ flows: [DisplayFlows.Flow], height: CGFloat, config: Config) {
            self.flows = flows
            let usable = max(1, height - CGFloat(flows.count - 1) * config.nodePadding)
            let wanted = flows.map { config.minHeights[$0.id] }
            // Asked to fit where even the minimums do not, shrink them alike
            // rather than spill out.
            let squeeze = min(1, usable / max(1, wanted.reduce(0, +)))
            let minimums = wanted.map { $0 * squeeze }
            // Never more than the smallest card has, so a card at its minimum
            // still has room for them.
            let margin = min(2 * config.shoulder * squeeze, minimums.min() ?? 0)

            // Every node pinned at its minimum leaves less for the others, which
            // can push another one under. Repeat until nobody new is pinned.
            var free = Array(flows.indices)
            var room = usable
            var scale: CGFloat = 0
            while !free.isEmpty {
                scale = (room - margin * CGFloat(free.count)) / CGFloat(free.reduce(0) { $0 + flows[$1].watts })
                let short = free.filter { CGFloat(flows[$0].watts) * scale + margin < minimums[$0] }
                if short.isEmpty || short.count == free.count { break }
                room -= short.reduce(0) { $0 + minimums[$1] }
                free.removeAll(where: short.contains)
            }
            self.minimums = minimums
            self.margin = margin
            largestScale = max(0, scale)
        }

        func heights(at scale: CGFloat) -> [CGFloat] {
            zip(flows, minimums).map { max($1, CGFloat($0.watts) * scale + margin) }
        }
    }
}
