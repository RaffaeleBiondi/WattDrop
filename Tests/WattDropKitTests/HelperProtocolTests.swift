import XCTest
@testable import WattDropKit

final class HelperProtocolTests: XCTestCase {
    private let limits = FanLimits(minimum: 2317, maximum: 6550)!

    func testCurveInterpolatesAndIsApplesBelowTheFirstPoint() {
        let curve = FanCurve([.init(celsius: 80, rpm: 5000), .init(celsius: 60, rpm: 3000)])!
        XCTAssertNil(curve.rpm(at: 59.9))
        XCTAssertEqual(curve.rpm(at: 60), 3000)
        XCTAssertEqual(curve.rpm(at: 70)!, 4000, accuracy: 0.001)
        XCTAssertEqual(curve.rpm(at: 99), 5000)
    }

    func testCurveRefusesWhatMakesNoSense() {
        XCTAssertNil(FanCurve([.init(celsius: 60, rpm: 3000)]))
        XCTAssertNil(FanCurve([.init(celsius: 60, rpm: 3000), .init(celsius: 60, rpm: 4000)]))
        XCTAssertNil(FanCurve([.init(celsius: 60, rpm: 4000), .init(celsius: 80, rpm: 3000)]), "slower when hotter")
        XCTAssertNil(FanCurve([.init(celsius: 60, rpm: .nan), .init(celsius: 80, rpm: 3000)]))
        XCTAssertNil(FanCurve([.init(celsius: 10, rpm: 3000), .init(celsius: 80, rpm: 4000)]))
    }

    func testDecodingChecksToo() {
        let falling = Data(#"{"points":[{"celsius":60,"rpm":4000},{"celsius":80,"rpm":3000}]}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(FanCurve.self, from: falling))
        for bad in [#"{"limit":5}"#, #"{"limit":101}"#, #"{"limit":80,"resumeBelow":79}"#, #"{"limit":80,"heatLimit":90}"#] {
            XCTAssertThrowsError(try JSONDecoder().decode(ChargeSettings.self, from: Data(bad.utf8)), bad)
        }
    }

    func testCommandsSurviveTheTrip() throws {
        for command in [FanCommand.automatic, .fixed(rpm: 6550), .curve(.standard(limits))] {
            let data = try JSONEncoder().encode(command)
            XCTAssertLessThan(data.count, HelperContract.maximumMessage)
            XCTAssertEqual(try JSONDecoder().decode(FanCommand.self, from: data), command)
        }
        let settings = ChargeSettings(limit: 80, resumeBelow: 70, heatLimit: 35)!
        XCTAssertEqual(try JSONDecoder().decode(ChargeSettings.self, from: JSONEncoder().encode(settings)), settings)
    }

    func testSafetyFloorRisesToFullSpeed() {
        XCTAssertNil(FanSafety.floor(at: 82, limits: limits))
        XCTAssertEqual(FanSafety.floor(at: 95, limits: limits), 6550)
        XCTAssertEqual(FanSafety.floor(at: 120, limits: limits), 6550)
        XCTAssertEqual(FanSafety.floor(at: .nan, limits: limits), 6550, "an unreadable temperature is not a cool one")
        XCTAssertGreaterThan(FanSafety.floor(at: 93, limits: limits)!, 5800)
    }

    func testLimitsClamp() {
        XCTAssertNil(FanLimits(minimum: 0, maximum: 6550))
        XCTAssertNil(FanLimits(minimum: 6550, maximum: 2317))
        XCTAssertEqual(limits.clamp(0), 2317)
        XCTAssertEqual(limits.clamp(9000), 6550)
        XCTAssertEqual(limits.clamp(.nan), 6550)
    }
}
