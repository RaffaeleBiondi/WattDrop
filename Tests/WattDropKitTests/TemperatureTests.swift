import XCTest
@testable import WattDropKit

private let m5 = TemperatureCatalog(chip: "Apple M5", coreLevels: ["Super", "Efficiency"])

private func reading(_ key: String, _ celsius: Double, _ catalog: TemperatureCatalog = m5) -> TemperatureReading {
    TemperatureReading(key: key, name: catalog.name(of: key), group: catalog.group(of: key), celsius: celsius)
}

final class TemperatureCatalogTests: XCTestCase {

    /// Seen on an M5: with the super cores at full load throughout, these four
    /// alone cooled, by two to four degrees, when the efficiency cores eased off.
    func testM5EfficiencyCoresAreTheTeKeys() {
        for key in ["Te04", "Te08", "Te0C", "Te0R"] { XCTAssertEqual(m5.group(of: key), .efficiencyCores, key) }
        for key in ["Tp0p", "Tp0u", "Tp0y", "Tp12", "Tp16", "Tp1E"] {
            XCTAssertEqual(m5.group(of: key), .superCores, key)
        }
    }

    func testM5SuperCoresHaveTwoSensorsEach() {
        XCTAssertEqual(["Tp00", "Tp0C", "Tp0O", "Tp0X"].map(m5.name),
                       ["Super core 1", "Super core 2", "Super core 3", "Super core 4"])
        XCTAssertEqual(m5.name(of: "Tp0a"), "Super core 4, sensor 2")
    }

    /// The same key is another sensor on another chip.
    func testNamesDependOnTheChip() {
        XCTAssertEqual(TemperatureCatalog(chip: "Apple M1 Pro", coreLevels: []).name(of: "Tp0X"),
                       "Performance cluster sensor 7")
        XCTAssertEqual(TemperatureCatalog(chip: "Apple M5 Max", coreLevels: []).group(of: "Tp0X"), .efficiencyCores)
        XCTAssertEqual(TemperatureCatalog(chip: "Apple M3", coreLevels: []).group(of: "Tf14"), .gpu)
        XCTAssertNil(TemperatureCatalog(chip: "Apple M2", coreLevels: []).name(of: "Tp1h"))
    }

    func testAnUnknownKeyKeepsItsCode() {
        XCTAssertNil(m5.name(of: "TV04"))
        XCTAssertEqual(m5.group(of: "TV04"), .other)
    }

    func testAChipFromTheFutureStillHasGroups() {
        let m9 = TemperatureCatalog(chip: "Apple M9 Ultra", coreLevels: ["Super", "Performance", "Efficiency"])
        XCTAssertEqual(m9.group(of: "Tp99"), .superCores)
        XCTAssertEqual(m9.group(of: "Te99"), .efficiencyCores)
        XCTAssertEqual(m9.group(of: "Tg99"), .gpu)
        XCTAssertNil(m9.name(of: "Tp99"))
        XCTAssertEqual(m9.title(of: .superCores), "Super and performance cores")
        XCTAssertEqual(m9.title(of: .efficiencyCores), "Efficiency cores")
    }

    /// Where both kinds of core have Tp keys, one that is not listed is not guessed.
    func testAnUnlistedKeyIsNotGuessedOnAMixedChip() {
        XCTAssertEqual(TemperatureCatalog(chip: "Apple M1", coreLevels: []).group(of: "Tp0A"), .other)
    }

    func testCapitalGIsNotTheGPU() {
        XCTAssertEqual(m5.group(of: "TG0B"), .other)
        XCTAssertEqual(m5.group(of: "Tg0X"), .gpu)
    }

    func testAnIntelMacClaimsNothingFromAppleKeys() {
        let intel = TemperatureCatalog(chip: "Intel(R) Core(TM) i7", coreLevels: [])
        XCTAssertEqual(intel.group(of: "Tp0P"), .other)
        XCTAssertEqual(intel.group(of: "TB1T"), .battery)
    }

    func testTitlesFollowWhatMacOSCallsTheCores() {
        XCTAssertEqual(m5.title(of: .superCores), "Super cores")
        let m4 = TemperatureCatalog(chip: "Apple M4", coreLevels: ["Performance", "Efficiency"])
        XCTAssertEqual(m4.title(of: .superCores), "Performance cores")
        let pro = TemperatureCatalog(chip: "Apple M5 Pro", coreLevels: ["Super", "Performance"])
        XCTAssertEqual(pro.title(of: .efficiencyCores), "Performance cores")
        XCTAssertEqual(TemperatureCatalog(chip: "Apple M4", coreLevels: []).title(of: .superCores), "Performance cores")
    }

    func testOrderDependsOnTheKeysAlone() {
        let expected = ["Tp00", "Tp04", "Tp0C", "Te04", "Tg0U", "Tg04", "TB0T", "TH0x", "TV04", "Ta00"]
        XCTAssertEqual(m5.sorted(expected.reversed()), expected)
        XCTAssertEqual(m5.sorted(expected.sorted()), expected)
    }
}

final class TemperatureSamplerTests: XCTestCase {

    /// A stand-in for the SMC. Used from the sampler's queue and, between
    /// samples, from the test.
    private final class Fake {
        var values: [String: Double?]
        var listed = 0, reconnected = 0, opened = 0
        var reads: [String] = []
        var canList = true, canReconnect = true

        init(_ values: [String: Double?]) { self.values = values }

        func open() -> TemperatureSampler.Source? {
            opened += 1
            return .init(
                keys: { self.listed += 1; return self.canList ? Array(self.values.keys) : nil },
                celsius: { self.reads.append($0); return self.values[$0] ?? nil },
                reconnect: { self.reconnected += 1; return self.canReconnect })
        }
    }

    private func sampler(_ fake: Fake) -> TemperatureSampler { .init(catalog: m5, open: fake.open) }

    func testReadsNothingUnlessStarted() {
        let fake = Fake(["Tp00": 50])
        let sampler = sampler(fake)
        XCTAssertEqual(sampler.sample(), [])
        XCTAssertEqual(fake.opened, 0)
        sampler.start()
        XCTAssertEqual(sampler.sample(), [reading("Tp00", 50)])
        sampler.stop()
        XCTAssertFalse(sampler.isRunning)
        XCTAssertEqual(sampler.sample(), [])
        XCTAssertEqual(fake.reads.count, 1)
    }

    func testLeavesOutWhatNoTemperatureCanBe() {
        let fake = Fake(["Tp00": 50, "TV02": -4, "TV01": 0.4, "TVMD": 0, "TX00": 131, "TX01": nil,
                         "TX02": .nan, "TA00": 10, "TA01": 130])
        let sampler = sampler(fake)
        sampler.start()
        XCTAssertEqual(sampler.sample().map(\.key), ["Tp00", "TA00", "TA01"])
    }

    /// Finding the keys takes thousands of calls and always gives the same answer.
    func testListsTheKeysOnce() {
        let fake = Fake(["Tp00": 50])
        let sampler = sampler(fake)
        for _ in 0..<2 {
            sampler.start()
            _ = sampler.sample()
            _ = sampler.sample()
            sampler.stop()
        }
        XCTAssertEqual(fake.listed, 1)
    }

    func testAFailedListingIsTriedAgain() {
        let fake = Fake(["Tp00": 50])
        fake.canList = false
        let sampler = sampler(fake)
        sampler.start()
        XCTAssertEqual(sampler.sample(), [])
        fake.canList = true
        XCTAssertEqual(sampler.sample().count, 1)
    }

    /// The GPU's sensors read zero while it is off, so a zero is not for ever.
    func testAZeroIsAskedForLessOftenButNotForgotten() {
        let fake = Fake(["Tg0U": 0])
        let sampler = sampler(fake)
        sampler.start()
        for _ in 0..<9 { XCTAssertEqual(sampler.sample(), []) }
        XCTAssertEqual(fake.reads.count, TemperatureSampler.zerosBeforeRest)
        fake.values["Tg0U"] = 45
        XCTAssertEqual(sampler.sample().map(\.celsius), [45])
        XCTAssertEqual(sampler.sample().map(\.celsius), [45])
    }

    func testWakingReconnectsAndReopensIfThatFails() {
        let fake = Fake(["Tp00": 50])
        let sampler = sampler(fake)
        sampler.reconnect()
        XCTAssertFalse(sampler.isRunning)
        sampler.start()
        sampler.reconnect()
        XCTAssertEqual(sampler.sample().count, 1)
        XCTAssertEqual([fake.reconnected, fake.opened], [1, 1])
        fake.canReconnect = false
        sampler.reconnect()
        XCTAssertEqual(sampler.sample().count, 1)
        XCTAssertEqual([fake.reconnected, fake.opened], [2, 2])
    }

    func testReadingsOffTheCallersThread() async {
        let sampler = sampler(Fake(["Tp00": 50]))
        sampler.start()
        let readings = await sampler.readings()
        XCTAssertEqual(readings, [reading("Tp00", 50)])
    }

    /// Copies and estimates have names, so that nobody takes them for a hotter part.
    func testWhatAnM5WorksOutItselfIsCalledAnEstimate() {
        for key in ["TVC0", "TVD0", "TVG0", "TCMb"] {
            XCTAssertTrue(m5.name(of: key)?.contains("estimated") ?? false, key)
            XCTAssertEqual(m5.group(of: key), .other, "no fan may follow it")
        }
        XCTAssertEqual(m5.name(of: "TPDX"), "Power management chip, hottest")
        XCTAssertNil(m5.name(of: "TfC0"), "not established")
        XCTAssertNil(TemperatureCatalog(chip: "Apple M4", coreLevels: []).name(of: "TVC0"))
        XCTAssertFalse(m5.isTemperature("TR0Z"))
        XCTAssertTrue(TemperatureCatalog(chip: "Apple M4", coreLevels: []).isTemperature("TR0Z"))
    }

    /// Bytes of `TG0B` and `TR0Z` as an M5 gave them.
    func testDecodesFixedPoint() {
        XCTAssertEqual(TemperatureSampler.celsius(bytes: [51, 51, 30, 0, 0, 0, 0, 0], type: "ioft")!, 30.2, accuracy: 0.001)
        XCTAssertEqual(TemperatureSampler.celsius(bytes: [236, 209, 51, 0, 0, 0, 0, 0], type: "ioft")!, 51.82, accuracy: 0.001)
        XCTAssertNil(TemperatureSampler.celsius(bytes: [51, 51, 30], type: "ioft"))
        XCTAssertNil(TemperatureSampler.celsius(bytes: [16, 0, 0, 0], type: "si32"))
        XCTAssertNil(TemperatureSampler.celsius(bytes: [0, 0, 0xC0, 0x7F], type: "flt "))
    }
}

final class TemperatureSummaryTests: XCTestCase {

    func testMaximumAverageAndCountPerGroup() {
        let summary = TemperatureSummary([reading("TB1T", 30), reading("Tp00", 90), reading("Tp04", 80)])
        XCTAssertEqual(summary.groups.map(\.group), [.superCores, .battery])
        XCTAssertEqual(summary.groups[0].maximum, 90)
        XCTAssertEqual(summary.groups[0].hottest.key, "Tp00")
        XCTAssertEqual(summary.groups[0].average, 85)
        XCTAssertEqual(summary.groups[0].count, 2)
        XCTAssertEqual(summary.groups[0].level, .warm)
    }

    func testHottestOnTheChipIgnoresEverythingElse() {
        XCTAssertEqual(TemperatureSummary([reading("TVC0", 105), reading("Tg0U", 70), reading("Te04", 75)])
            .hottestChip?.key, "Te04")
        XCTAssertNil(TemperatureSummary([reading("TB1T", 30)]).hottestChip)
        XCTAssertEqual(TemperatureSummary([]).groups, [])
    }

    func testLevels() {
        XCTAssertEqual(TemperatureLevel(81.9, in: .gpu), .normal)
        XCTAssertEqual(TemperatureLevel(82, in: .gpu), .warm)
        XCTAssertEqual(TemperatureLevel(95, in: .superCores), .hot)
        XCTAssertEqual(TemperatureLevel(45, in: .battery), .hot)
        XCTAssertNil(TemperatureLevel(105, in: .other))
    }

    func testSearchByNameKeyOrGroup() {
        let all = [reading("Tp00", 90), reading("Te04", 80), reading("TV04", 15)]
        XCTAssertEqual(all.matching("  ", in: m5), all)
        XCTAssertEqual(all.matching("CORE 1", in: m5).map(\.key), ["Tp00"])
        XCTAssertEqual(all.matching("tv0", in: m5).map(\.key), ["TV04"])
        XCTAssertEqual(all.matching("efficiency cores", in: m5).map(\.key), ["Te04"])
        XCTAssertEqual(all.matching("nothing", in: m5), [])
    }
}

final class TemperatureHistoryTests: XCTestCase {

    private func summary(_ celsius: Double) -> TemperatureSummary { .init([reading("Tp00", celsius)]) }

    /// However long the page stays open, the line covers all of it, stays
    /// short, and still shows the peak.
    func testStaysShortAndKeepsStartEndAndPeak() {
        var history = TemperatureHistory()
        for i in 0..<5000 { history.add(summary(i == 777 ? 99 : 50), at: Double(i)) }
        let line = history[.superCores]
        XCTAssertLessThanOrEqual(line.count, TemperatureHistory.maximumPoints)
        XCTAssertEqual(line.first?.time, 0)
        XCTAssertEqual(line.last?.time, 4999)
        XCTAssertGreaterThan(line.count, TemperatureHistory.maximumPoints / 2)
        XCTAssertEqual(line.filter { $0.celsius == 99 }.map(\.time), [777])
        XCTAssertTrue(zip(line, line.dropFirst()).allSatisfy { $0.time < $1.time })
    }

    func testIgnoresTimeStandingStill() {
        var history = TemperatureHistory()
        history.add(summary(50), at: 5)
        history.add(summary(60), at: 5)
        XCTAssertEqual(history[.superCores], [.init(time: 5, celsius: 50)])
        XCTAssertEqual(history[.gpu], [])
    }
}
