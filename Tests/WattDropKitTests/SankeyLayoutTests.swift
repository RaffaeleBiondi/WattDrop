import CoreGraphics
import XCTest
@testable import WattDropKit

private let config = SankeyLayout.Config(
    nodeWidth: 88, nodePadding: 8, shoulder: 11,
    minHeights: .init(adapter: 60, battery: 48, mac: 48, device: 38)
)

private let states: [(String, PowerSnapshot)] = [
    ("sample", .sample), ("charging", .charging), ("battery", .onBattery), ("full", .full),
    ("charging-phone", .chargingWithPhone), ("charging-three", .chargingWithThree),
    ("battery-two", .onBatteryWithTwo), ("assist-phone", .assistWithPhone),
]

private func layout(_ s: PowerSnapshot, height: CGFloat? = nil) -> SankeyLayout {
    let flows = DisplayFlows(s)
    let h = height ?? SankeyLayout.preferredHeight(for: flows, config: config)
    return SankeyLayout.make(
        for: flows, in: CGRect(x: 10, y: 20, width: 312, height: h), config: config)
}

private extension ClosedRange where Bound == CGFloat {
    var length: CGFloat { upperBound - lowerBound }
    var middle: CGFloat { (upperBound + lowerBound) / 2 }
}

final class SankeyLayoutTests: XCTestCase {

    // MARK: who is where

    func testColumnsReadTopDownInAFixedOrder() {
        let l = layout(.chargingWithThree)
        XCTAssertEqual(l.nodes.filter(\.isSource).map(\.id), [.adapter])
        XCTAssertEqual(l.nodes.filter { !$0.isSource }.map(\.id), [
            .mac, .battery, .device("Port-USB-C@1"), .device("Port-USB-C@2"), .device("Port-USB-C@4"),
        ])
    }

    func testBatteryChangesSides() {
        XCTAssertEqual(layout(.charging).nodes.first { $0.id == .battery }?.isSource, false)
        XCTAssertEqual(layout(.sample).nodes.first { $0.id == .battery }?.isSource, true)
        XCTAssertNil(layout(.full).nodes.first { $0.id == .battery })
    }

    func testNoFlowProducesNothingToDraw() {
        let l = layout(PowerSnapshot())
        XCTAssertTrue(l.nodes.isEmpty)
        XCTAssertTrue(l.links.isEmpty)
        XCTAssertEqual(l.scale, 0)
    }

    // MARK: balance

    /// In whole centiwatts, so equal means equal.
    func testEveryNodeIsTheSumOfItsRibbons() {
        for (name, state) in states {
            let l = layout(state)
            for node in l.nodes {
                let links = l.links.filter { node.isSource ? $0.from == node.id : $0.to == node.id }
                XCTAssertEqual(links.reduce(0) { $0 + $1.centiwatts }, node.centiwatts, "\(name) \(node.id)")
            }
        }
    }

    /// The adapter is spent first, from the top; the battery makes up the rest.
    func testTheAdapterFillsFirst() {
        let l = layout(.assistWithPhone)
        XCTAssertEqual(l.links.map(\.from), [.adapter, .battery, .battery])
        XCTAssertEqual(l.links.map(\.to), [.mac, .mac, .device("Port-USB-C@1")])
        XCTAssertEqual(l.links.map(\.centiwatts), [6737, 921, 1234])
    }

    /// Only the ribbon whose figure appears on neither card carries its own.
    func testNumbersAreNotRepeated() {
        XCTAssertEqual(layout(.assistWithPhone).links.map(\.needsNumber), [false, true, false])
        for (name, state) in states where name != "assist-phone" {
            XCTAssertFalse(layout(state).links.contains(where: \.needsNumber), name)
        }
    }

    // MARK: geometry

    func testRibbonsNeverCross() {
        for (name, state) in states {
            let l = layout(state)
            for (i, a) in l.links.enumerated() {
                for b in l.links[(i + 1)...] {
                    XCTAssertLessThanOrEqual(a.startY.upperBound, b.startY.lowerBound + 1e-6, name)
                    XCTAssertLessThanOrEqual(a.endY.upperBound, b.endY.lowerBound + 1e-6, name)
                }
            }
        }
    }

    func testOneScaleForEveryRibbon() {
        for (name, state) in states {
            let l = layout(state)
            XCTAssertGreaterThan(l.scale, 0)
            for link in l.links {
                let expected = CGFloat(link.power) * l.scale
                XCTAssertEqual(link.startY.length, expected, accuracy: 1e-6, name)
                XCTAssertEqual(link.endY.length, expected, accuracy: 1e-6, name)
            }
        }
    }

    func testNodesAreNeverTooSmallToRead() {
        for (name, state) in states {
            for node in layout(state).nodes {
                XCTAssertGreaterThanOrEqual(
                    node.frame.height, config.minHeights[node.id] - 1e-6, "\(name) \(node.id)")
            }
        }
    }

    /// A node above its minimum is as tall as the watts through it, plus its
    /// two shoulders.
    func testNodesAboveTheirMinimumAreToScale() {
        for (_, state) in states {
            let l = layout(state)
            for node in l.nodes where node.frame.height > config.minHeights[node.id] + 1e-6 {
                XCTAssertEqual(node.frame.height, CGFloat(node.power) * l.scale + 2 * config.shoulder, accuracy: 1e-6)
            }
        }
    }

    /// So that every joint in the diagram has a rounded corner and a fillet.
    func testEveryCardKeepsItsShoulders() {
        for (name, state) in states {
            for node in layout(state).nodes {
                XCTAssertGreaterThanOrEqual(node.shoulder, config.shoulder - 1e-6, "\(name) \(node.id)")
            }
        }
    }

    func testEverythingFitsAndNothingOverlaps() {
        for (name, state) in states {
            for height: CGFloat? in [nil, 400, 120, 70] {
                let l = layout(state, height: height)
                let h = height ?? SankeyLayout.preferredHeight(for: DisplayFlows(state), config: config)
                for isSource in [true, false] {
                    let column = l.nodes.filter { $0.isSource == isSource }
                    for node in column {
                        XCTAssertGreaterThanOrEqual(node.frame.minY, 20 - 1e-6, name)
                        XCTAssertLessThanOrEqual(node.frame.maxY, 20 + h + 1e-6, name)
                    }
                    for (a, b) in zip(column, column.dropFirst()) {
                        XCTAssertEqual(b.frame.minY - a.frame.maxY, config.nodePadding, accuracy: 1e-6, name)
                    }
                }
            }
        }
    }

    /// The scale is the largest one that fits, so some column is full.
    func testTheTighterColumnFillsTheHeight() {
        for (name, state) in states {
            let l = layout(state)
            let h = SankeyLayout.preferredHeight(for: DisplayFlows(state), config: config)
            let spans = [true, false].map { side -> CGFloat in
                let column = l.nodes.filter { $0.isSource == side }
                return column.map(\.frame.maxY).max()! - column.map(\.frame.minY).min()!
            }
            XCTAssertEqual(spans.max()!, h, accuracy: 1e-6, name)
        }
    }

    func testRibbonStackIsCentredOnItsNode() {
        for (name, state) in states {
            let l = layout(state)
            for node in l.nodes {
                let spans = node.isSource
                    ? l.links.filter { $0.from == node.id }.map(\.startY)
                    : l.links.filter { $0.to == node.id }.map(\.endY)
                let stack = spans.first!.lowerBound...spans.last!.upperBound
                XCTAssertEqual(stack.middle, node.frame.midY, accuracy: 1e-6, "\(name) \(node.id)")
                XCTAssertEqual(node.shoulder, stack.lowerBound - node.frame.minY, accuracy: 1e-6)
            }
        }
    }

    /// No gutter: a ribbon starts where its card ends.
    func testRibbonsTouchTheirCards() {
        let l = layout(.sample)
        for link in l.links {
            XCTAssertEqual(link.xRange.lowerBound, l.nodes.first { $0.isSource }!.frame.maxX)
            XCTAssertEqual(link.xRange.upperBound, l.nodes.first { !$0.isSource }!.frame.minX)
        }
    }

    /// Only the outside of a stack meets bare card; inside it ribbons touch.
    func testShouldersBelongToTheOutsideOfAStack() {
        let links = layout(.chargingWithThree).links
        XCTAssertTrue(links.dropFirst().allSatisfy { $0.startShoulders.top == nil })
        XCTAssertTrue(links.dropLast().allSatisfy { $0.startShoulders.bottom == nil })
        XCTAssertNotNil(links.first?.startShoulders.top)
        XCTAssertNotNil(links.last?.startShoulders.bottom)
        // Each sink here has a single ribbon, so both its sides are outside.
        XCTAssertTrue(links.allSatisfy { $0.endShoulders.top != nil && $0.endShoulders.bottom != nil })
    }

    func testTheDiagramGrowsWithItsNodes() {
        func height(_ s: PowerSnapshot) -> CGFloat {
            SankeyLayout.preferredHeight(for: DisplayFlows(s), config: config)
        }
        XCTAssertEqual(height(.sample), 150, accuracy: 10)
        XCTAssertEqual(height(.charging), 150, accuracy: 10)
        XCTAssertLessThan(height(.full), height(.charging))
        XCTAssertGreaterThan(height(.chargingWithPhone), height(.charging))
        XCTAssertGreaterThan(height(.chargingWithThree), height(.chargingWithPhone))
    }

    /// Scaling the panel must not change any proportion.
    func testLayoutIsScaleInvariant() {
        let flows = DisplayFlows(.chargingWithThree)
        let one = SankeyLayout.make(
            for: flows, in: CGRect(x: 0, y: 0, width: 312, height: 270), config: config)
        let two = SankeyLayout.make(
            for: flows, in: CGRect(x: 0, y: 0, width: 624, height: 540),
            config: .init(nodeWidth: 176, nodePadding: 16, shoulder: 22,
                          minHeights: .init(adapter: 120, battery: 96, mac: 96, device: 76)))
        XCTAssertEqual(one.scale * 2, two.scale, accuracy: 1e-6)
        for (a, b) in zip(one.nodes, two.nodes) {
            XCTAssertEqual(a.frame.minY * 2, b.frame.minY, accuracy: 1e-6)
            XCTAssertEqual(a.frame.height * 2, b.frame.height, accuracy: 1e-6)
        }
    }
}
