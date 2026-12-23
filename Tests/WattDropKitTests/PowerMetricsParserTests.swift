import XCTest
@testable import WattDropKit

final class PowerMetricsParserTests: XCTestCase {

    /// Cut down from what `powermetrics -f plist` wrote on an M5, with the
    /// figures as they were.
    private func plist(cpu: String = "20174", pressure: String = "Nominal") -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        <key>is_delta</key><true/>
        <key>elapsed_ns</key><integer>2009914875</integer>
        <key>processor</key>
        <dict>
        <key>clusters</key>
        <array>
        <dict>
        <key>name</key><string>E-Cluster</string>
        <key>freq_hz</key><real>3.02061e+09</real>
        <key>idle_ns</key><integer>0</integer>
        </dict>
        </array>
        <key>cpu_energy</key>
        <integer>40548</integer>
        <key>cpu_power</key>
        <real>\(cpu)</real>
        <key>gpu_energy</key>
        <integer>166</integer>
        <key>gpu_power</key>
        <real>82.5906</real>
        <key>ane_energy</key>
        <integer>0</integer>
        <key>ane_power</key>
        <real>0</real>
        <key>combined_power</key>
        <real>20256.6</real>
        </dict>
        <key>thermal_pressure</key><string>\(pressure)</string>
        </dict>
        </plist>

        """
    }

    private func check(_ sample: PowerMetricsSample?, cpu: Double = 20.174, line: UInt = #line) {
        XCTAssertEqual(sample?.cpu ?? -1, cpu, accuracy: 1e-9, line: line)
        XCTAssertEqual(sample?.gpu ?? -1, 0.0825906, accuracy: 1e-9, line: line)
        // An idle Neural Engine is a reading of zero, not a missing one.
        XCTAssertEqual(sample?.neuralEngine, 0, line: line)
        XCTAssertEqual(sample?.thermalPressure, .nominal, line: line)
    }

    /// The end of a sample is enough; the NUL only comes with the next one.
    func testASampleIsCompleteWithoutItsSeparator() {
        var parser = PowerMetricsParser()
        let samples = parser.add(Data(plist().utf8))
        XCTAssertEqual(samples.count, 1)
        check(samples.first)
    }

    func testChunksOfAnySize() {
        let stream = Data((plist() + "\0" + plist(cpu: "19439.2") + "\0" + plist(cpu: "1")).utf8)
        for size in [1, 7, 8, 9, 100, 4096, stream.count] {
            var parser = PowerMetricsParser()
            var samples: [PowerMetricsSample] = []
            var at = 0
            while at < stream.count {
                samples += parser.add(stream.subdata(in: at..<min(at + size, stream.count)))
                at += size
            }
            XCTAssertEqual(samples.count, 3, "chunks of \(size)")
            check(samples.first)
            check(samples.dropFirst().first, cpu: 19.4392)
            check(samples.last, cpu: 0.001)
        }
    }

    func testATruncatedSampleDoesNotSpoilTheNext() {
        var parser = PowerMetricsParser()
        let samples = parser.add(Data((plist().prefix(500) + "\0" + plist(cpu: "5000")).utf8))
        XCTAssertEqual(samples.count, 1)
        check(samples.first, cpu: 5)
    }

    func testDamagedSamplesAreSkipped() {
        var parser = PowerMetricsParser()
        XCTAssertTrue(parser.add(Data("</plist></plist>\0\0<plist><dict></plist>".utf8)).isEmpty)
        XCTAssertTrue(parser.add(Data([0xFF, 0xFE, 0, 0x3C])).isEmpty)
        XCTAssertTrue(parser.add(Data("\0<plist version=\"1.0\"><array/></plist>".utf8)).isEmpty)
        XCTAssertTrue(parser.add(Data()).isEmpty)
        check(parser.add(Data(("\0" + plist()).utf8)).first)
    }

    /// Whatever cannot be watts is unknown, never zero.
    func testNonsenseIsNil() {
        for cpu in ["-5", "nan", "inf"] {
            var parser = PowerMetricsParser()
            let sample = parser.add(Data(plist(cpu: cpu, pressure: "Tepid").utf8)).first
            XCTAssertNotNil(sample)
            XCTAssertNil(sample?.cpu, cpu)
            XCTAssertNotNil(sample?.gpu)
            XCTAssertNil(sample?.thermalPressure)
        }
    }

    func testEveryPressureMacOSNames() {
        for name in ["Nominal", "Moderate", "Heavy", "Trapping", "Sleeping"] {
            var parser = PowerMetricsParser()
            let pressure = parser.add(Data(plist(pressure: name).utf8)).first?.thermalPressure
            XCTAssertEqual(pressure?.rawValue, name)
            XCTAssertEqual(pressure?.isThrottling, name != "Nominal")
        }
    }

    func testTheBufferIsBounded() {
        var parser = PowerMetricsParser()
        let junk = Data(repeating: 0x41, count: 64 * 1024)
        for _ in 0..<100 {
            XCTAssertTrue(parser.add(junk).isEmpty)
            XCTAssertLessThanOrEqual(parser.buffered, PowerMetricsParser.maximumSample)
        }
        check(parser.add(Data(("</plist>\n\0" + plist()).utf8)).last)
    }
}
