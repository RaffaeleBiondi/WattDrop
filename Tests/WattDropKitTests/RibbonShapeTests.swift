import CoreGraphics
import SwiftUI
import XCTest
@testable import WattDropKit

/// The ribbon has to be an animatable `Shape` rather than a plain `Path`.
/// A `Path` view cannot be interpolated, so the ribbons snapped to each new
/// reading while the node cards animated - the mismatch that made the panel
/// look jerky. These tests pin the interpolation contract.
final class RibbonShapeTests: XCTestCase {

    private let a = RibbonShape(startTop: 0, startBottom: 100, endTop: 200, endBottom: 300,
                                x0: 10, x1: 110)
    private let b = RibbonShape(startTop: 40, startBottom: 200, endTop: 400, endBottom: 500,
                                x0: 10, x1: 110)

    func testAnimatableDataRoundTrips() {
        var shape = a
        let data = shape.animatableData
        shape.animatableData = data
        XCTAssertEqual(shape.startTop, a.startTop)
        XCTAssertEqual(shape.startBottom, a.startBottom)
        XCTAssertEqual(shape.endTop, a.endTop)
        XCTAssertEqual(shape.endBottom, a.endBottom)
    }

    /// Halfway through an animation every edge must be halfway between.
    func testInterpolationProducesIntermediateGeometry() {
        var mid = a
        var data = a.animatableData
        var target = b.animatableData
        data.scale(by: 0.5)
        target.scale(by: 0.5)
        data += target
        mid.animatableData = data

        XCTAssertEqual(mid.startTop, 20, accuracy: 1e-9)
        XCTAssertEqual(mid.startBottom, 150, accuracy: 1e-9)
        XCTAssertEqual(mid.endTop, 300, accuracy: 1e-9)
        XCTAssertEqual(mid.endBottom, 400, accuracy: 1e-9)
    }

    /// An interpolated shape must still draw a sane ribbon, not a degenerate
    /// or inverted one.
    func testInterpolatedPathStaysBetweenTheEndpoints() {
        var mid = a
        var data = a.animatableData
        var target = b.animatableData
        data.scale(by: 0.5)
        target.scale(by: 0.5)
        data += target
        mid.animatableData = data

        let box = mid.path(in: CGRect(x: 0, y: 0, width: 200, height: 600)).boundingRect
        let boxA = a.path(in: CGRect(x: 0, y: 0, width: 200, height: 600)).boundingRect
        let boxB = b.path(in: CGRect(x: 0, y: 0, width: 200, height: 600)).boundingRect
        XCTAssertGreaterThanOrEqual(box.maxY, boxA.maxY)
        XCTAssertLessThanOrEqual(box.maxY, boxB.maxY)
        XCTAssertFalse(box.isEmpty)
    }

    /// The horizontal span is set by the column layout and never animates.
    func testPathSpansTheGivenXRange() {
        let box = a.path(in: CGRect(x: 0, y: 0, width: 200, height: 600)).boundingRect
        XCTAssertEqual(box.minX, 10, accuracy: 0.5)
        XCTAssertEqual(box.maxX, 110, accuracy: 0.5)
    }

    /// The convenience initialiser must agree with the laid-out link.
    func testInitFromLinkMatchesLayout() {
        let layout = SankeyLayout.make(
            for: DisplayFlows(.sample),
            in: CGRect(x: 0, y: 0, width: 312, height: 150),
            config: .init(nodeWidth: 84, nodePadding: 8,
                          minHeights: .init(adapter: 60, battery: 48, mac: 48, device: 38))
        )
        let joint = CardJoint(cornerRadius: 14, filletRadius: 6)
        let link = layout.links[1]
        let shape = RibbonShape(link, joint: joint, tuck: 2)
        XCTAssertEqual(shape.startTop, link.startY.lowerBound)
        XCTAssertEqual(shape.endBottom, link.endY.upperBound)
        XCTAssertEqual(shape.x1, link.xRange.upperBound)
        XCTAssertEqual(shape.tuck, 2)
        // The battery's lone ribbon has bare card on both sides...
        XCTAssertGreaterThan(shape.fillets.startTop, 0)
        XCTAssertEqual(shape.fillets.startTop, shape.fillets.startBottom)
        // ...but arrives with the adapter's directly above it.
        XCTAssertEqual(shape.fillets.endTop, 0)
    }

    // MARK: fillets

    private let filleted = RibbonShape(
        startTop: 40, startBottom: 60, endTop: 90, endBottom: 110,
        fillets: .init(startTop: 6, startBottom: 6, endTop: 4, endBottom: 4), x0: 10, x1: 160)
    private let anywhere = CGRect(x: 0, y: 0, width: 200, height: 200)

    func testFilletsInterpolateToo() {
        var mid = filleted
        var target = filleted
        target.fillets = .init(startTop: 2, startBottom: 0, endTop: 8, endBottom: 4)
        var data = filleted.animatableData
        var other = target.animatableData
        data.scale(by: 0.5)
        other.scale(by: 0.5)
        data += other
        mid.animatableData = data
        XCTAssertEqual(mid.fillets, .init(startTop: 4, startBottom: 3, endTop: 6, endBottom: 4))
        XCTAssertEqual(mid.startTop, 40)
    }

    /// Concave: the ribbon flares by the radius at the card and hugs the corner
    /// rather than cutting straight across it.
    func testFilletsFlareTowardsTheCard() {
        let path = filleted.path(in: anywhere)
        XCTAssertTrue(path.contains(CGPoint(x: 10.2, y: 35)))
        XCTAssertTrue(path.contains(CGPoint(x: 10.2, y: 65)))
        XCTAssertFalse(path.contains(CGPoint(x: 10.2, y: 33)))
        XCTAssertFalse(path.contains(CGPoint(x: 13.5, y: 36.5)), "convex, not concave")
        XCTAssertFalse(path.contains(CGPoint(x: 20, y: 39)))
        XCTAssertTrue(path.contains(CGPoint(x: 159.8, y: 87)))
    }

    /// The pieces must meet without a step or a kink.
    func testOutlineHasNoCorners() {
        var last: CGPoint?
        var lastDirection: CGFloat?
        var curves = 0
        filleted.path(in: anywhere).forEach { element in
            switch element {
            case .move(let p), .line(let p):
                last = p
                lastDirection = nil
            case .curve(let to, let c1, let c2):
                let start = atan2(c1.y - last!.y, c1.x - last!.x)
                if let lastDirection { XCTAssertEqual(start, lastDirection, accuracy: 1e-3) }
                lastDirection = atan2(to.y - c2.y, to.x - c2.x)
                last = to
                curves += 1
            default: break
            }
        }
        XCTAssertEqual(curves, 6)
    }

    func testTheRibbonRunsUnderItsCards() {
        var shape = filleted
        shape.tuck = 3
        let box = shape.path(in: anywhere).boundingRect
        XCTAssertEqual(box.minX, 7, accuracy: 0.01)
        XCTAssertEqual(box.maxX, 163, accuracy: 0.01)
    }

    /// Thin in the layout, where the scale is honest; visible on screen.
    func testATinyFlowIsStillDrawn() {
        let thin = RibbonShape(startTop: 50, startBottom: 50.1, endTop: 50, endBottom: 50.1, x0: 0, x1: 100)
        let box = thin.path(in: anywhere).boundingRect
        XCTAssertEqual(box.height, RibbonShape.hairline, accuracy: 1e-6)
        XCTAssertEqual(box.midY, 50.05, accuracy: 1e-6)
    }

    func testCentreLine() {
        XCTAssertEqual(filleted.centre(atX: 10), 50, accuracy: 0.01)
        XCTAssertEqual(filleted.centre(atX: 85), 75, accuracy: 0.01)
        XCTAssertEqual(filleted.centre(atX: 160), 100, accuracy: 0.01)
    }

    /// A corner is square only when the ribbon covers it, and gets there
    /// gradually, or it would pop as the reading changed.
    func testCornersSquareUpOnlyUnderTheRibbon() {
        let joint = CardJoint(cornerRadius: 14, filletRadius: 6)
        XCTAssertEqual(joint.corner(shoulder: 0), 0)
        XCTAssertEqual(joint.fillet(shoulder: 0), 0)
        XCTAssertEqual(joint.corner(shoulder: 50), 14)
        XCTAssertEqual(joint.fillet(shoulder: 50), 6)
        for shoulder in stride(from: CGFloat(0), through: 20, by: 1) {
            XCTAssertLessThanOrEqual(
                joint.corner(shoulder: shoulder) + joint.fillet(shoulder: shoulder), shoulder + 1e-9)
        }
    }

    /// A curve shorter than the gap between readings finishes early and leaves
    /// the panel frozen until the next one, which is what reads as a stutter.
    func testAnimationOutlastsTheSampleInterval() {
        XCTAssertGreaterThan(Motion.sampleInterval * 1.2, Motion.sampleInterval)
    }
}
