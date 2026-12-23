import Foundation

/// What is known about the SMC's temperature keys, for one chip.
///
/// Apple documents none of them and gives them new meanings with every chip, so
/// a key gets a name only where someone has established one, and otherwise keeps
/// its code. A name says which cluster a sensor sits on and not which core,
/// because the numbers follow the order of the keys.
///
/// Sources, all under the MIT licence:
///   * exelban/stats, Modules/Sensors/values.swift
///   * aurora-silicon/linux, arch/arm64/boot/dts/apple/*hwmon*.dtsi, whose
///     authors loaded one cluster at a time, which macOS does not allow
///   * MiikaLaurila/mac-temp-sensor-analysis, for which M5 sensors share a core
///   * Justaboringname/pastecheck, for the estimates that an M5 works out itself
public struct TemperatureCatalog: Sendable {
    public typealias Group = TemperatureReading.Group

    /// The chip in this Mac.
    public static let current = TemperatureCatalog(chip: SystemInfo.chip, coreLevels: SystemInfo.coreLevels)

    private struct Entry { let group: Group, name: String, rank: Int }

    private let known: [String: Entry]
    private let family: Family
    private let coreLevels: [String]

    /// - Parameters:
    ///   - chip: `machdep.cpu.brand_string`, such as "Apple M5 Pro".
    ///   - coreLevels: macOS's own names for the kinds of core, fastest first.
    public init(chip: String, coreLevels: [String]) {
        family = Family(chip: chip)
        self.coreLevels = coreLevels
        var known: [String: Entry] = [:]
        for (key, group, name) in Self.common + family.sensors {
            known[key] = Entry(group: group, name: name, rank: known.count)
        }
        self.known = known
    }

    public func name(of key: String) -> String? { known[key]?.name }

    /// Keys that look like a temperature and are none: on an M5 the first never
    /// changes, and the second is a limit.
    public func isTemperature(_ key: String) -> Bool {
        family != .m5 || !["TR0Z", "TVmS"].contains(key)
    }

    /// Unnamed keys go by their first two letters where those have meant the
    /// same on every chip looked at so far, and otherwise to `other`.
    public func group(of key: String) -> Group {
        if let entry = known[key] { return entry.group }
        guard family != .notApple else { return .other }
        switch key.prefix(2) {
        // On an M5, only these cooled when the efficiency cores alone eased off.
        // Every Tp key stayed with the super cores.
        case "Te": return .efficiencyCores
        case "Tp": return family.mixesCores ? .other : .superCores
        // Not TG, which reads some 45 degrees less on the same Mac.
        case "Tg": return .gpu
        case "TB": return .battery
        default: return .other
        }
    }

    /// The kinds of core are called what macOS calls them on this Mac: the
    /// fastest are "Super" on an M5 and "Performance" on an M4.
    public func title(of group: Group) -> String {
        switch group {
        case .superCores:
            let levels = coreLevels.count > 1 ? Array(coreLevels.dropLast()) : coreLevels
            guard let first = levels.first else { return "Performance cores" }
            return ([first] + levels.dropFirst().map { $0.lowercased() }).joined(separator: " and ") + " cores"
        case .efficiencyCores:
            return (coreLevels.count > 1 ? coreLevels.last! : "Efficiency") + " cores"
        case .gpu: return "GPU"
        case .battery: return "Battery"
        case .other: return "Other sensors"
        }
    }

    /// An order that depends on nothing but the keys, so that rows stay where
    /// they are while their values change: by group, the named ones first.
    public func sorted(_ keys: [String]) -> [String] {
        let order = Dictionary(uniqueKeysWithValues: Group.allCases.enumerated().map { ($1, $0) })
        func place(_ key: String) -> (Int, Int, String) {
            (order[group(of: key)] ?? .max, known[key]?.rank ?? .max, key)
        }
        return keys.map(place).sorted { $0 < $1 }.map(\.2)
    }

    // MARK: - names

    private typealias Sensor = (key: String, group: Group, name: String)

    private static let common: [Sensor] = [
        ("TB0T", .battery, "Battery, hottest"),
        ("TB1T", .battery, "Battery sensor 1"),
        ("TB2T", .battery, "Battery sensor 2"),
        ("TH0x", .other, "SSD"),
        ("TW0P", .other, "Wi-Fi and Bluetooth"),
        ("TCHP", .other, "Charge regulator"),
        ("TaLP", .other, "Airflow left"),
        ("TaRF", .other, "Airflow right"),
    ]

    private enum Family {
        case notApple, m1, m3, m4, m5, m5ProOrMax, otherApple

        init(chip: String) {
            let words = chip.split(separator: " ")
            guard words.first == "Apple" else { self = .notApple; return }
            switch words.dropFirst().first {
            case "M1": self = .m1
            case "M3": self = .m3
            case "M4": self = .m4
            case "M5": self = words.count == 2 ? .m5 : .m5ProOrMax
            // The M2 included: on its larger versions the keys that go round as
            // efficiency cores were measured to be a performance cluster.
            default: self = .otherApple
            }
        }

        /// Whether both kinds of core have Tp keys, so that an unlisted one could
        /// belong to either.
        var mixesCores: Bool { self == .m1 || self == .m5ProOrMax }

        var sensors: [Sensor] {
            switch self {
            case .notApple, .otherApple:
                return []
            case .m1:
                return Self.numbered("Performance cluster", .superCores,
                                     "Tp01 Tp05 Tp0D Tp0H Tp0L Tp0P Tp0X Tp0b")
                    + Self.numbered("Efficiency cluster", .efficiencyCores, "Tp09 Tp0T")
                    + Self.numbered("GPU", .gpu, "Tg05 Tg0D Tg0L Tg0T")
                    + Self.numbered("Memory", .other, "Tm02 Tm06 Tm08 Tm09")
            case .m3:
                return Self.numbered("Performance cluster", .superCores,
                                     "Tf04 Tf09 Tf0A Tf0B Tf0D Tf0E Tf44 Tf49 Tf4A Tf4B Tf4D Tf4E")
                    + Self.numbered("Efficiency cluster", .efficiencyCores, "Te05 Te0L Te0P Te0S")
                    + Self.numbered("GPU", .gpu, "Tf14 Tf18 Tf19 Tf1A Tf24 Tf28 Tf29 Tf2A")
            case .m4:
                return Self.numbered("Performance cluster", .superCores,
                                     "Tp01 Tp05 Tp09 Tp0D Tp0V Tp0Y Tp0b Tp0e")
                    + Self.numbered("Efficiency cluster", .efficiencyCores, "Te05 Te0S Te09 Te0H")
                    + Self.numbered("GPU", .gpu, "Tg0G Tg0H Tg1U Tg1k Tg0K Tg0L Tg0d Tg0e Tg0j Tg0k")
                    + Self.numbered("Memory", .other, "Tm0p Tm1p Tm2p")
            case .m5:
                // Eight sensors move in four pairs, one a few degrees above the
                // other, which is two on each of the four super cores. The six
                // cooler ones follow the same cores, not the efficiency ones.
                let cores = [("Tp00", "Tp04"), ("Tp0C", "Tp0G"), ("Tp0O", "Tp0R"), ("Tp0X", "Tp0a")]
                return cores.enumerated().flatMap { index, pair -> [Sensor] in
                    [(pair.0, .superCores, "Super core \(index + 1)"),
                     (pair.1, .superCores, "Super core \(index + 1), sensor 2")]
                }
                    + Self.numbered("Super cluster", .superCores, "Tp0p Tp0u Tp0y Tp12 Tp16 Tp1E")
                    + Self.numbered("Efficiency cluster", .efficiencyCores, "Te04 Te08 Te0C Te0R")
                    + Self.numbered("GPU", .gpu, "Tg0U Tg0X Tg0d Tg0g Tg0j Tg1Y Tg1c Tg1g")
                    + [("TAOL", .other, "Ambient")] + Self.estimates
                    // Moves with what macOS itself calls "PMU tdie". The last
                    // was the highest of the others in every one of 50 readings.
                    + [("TPDX", .other, "Power management chip, hottest")]
                    + Self.numbered("Power management chip", .other,
                                    "TPD0 TPD1 TPD2 TPD3 TPD4 TPD5 TPD6 TPD7 TPD8 TPD9 TPDA TPDB TPDC TPDD TPDE TPDF")
            case .m5ProOrMax:
                // Six super cores and up to twelve performance ones, which take
                // the efficiency cores' place as the slower kind.
                return Self.numbered("Super cluster", .superCores, "Tp00 Tp04 Tp08 Tp0C Tp0G Tp0K")
                    + Self.numbered("Performance cluster", .efficiencyCores,
                                    "Tp0O Tp0R Tp0U Tp0X Tp0a Tp0d Tp0g Tp0j Tp0m Tp0p Tp0u Tp0y")
                    + Self.numbered("GPU", .gpu, "Tg0U Tg0X Tg0d Tg0g Tg0j Tg1Y Tg1c Tg1g")
                    + Self.numbered("Memory", .other, "Tm0p") + Self.estimates
            }
        }

        /// Worked out by the Mac and measured by no sensor: the hottest probe of
        /// the CPU or GPU plus a few degrees, for the spots between the probes.
        /// `TVD0` is the highest of them, and `TCMb` is `TVD0` a second late.
        private static let estimates: [Sensor] = [
            ("TVD0", .other, "Chip hotspot, estimated"),
            ("TCMb", .other, "Chip hotspot, estimated a second ago"),
            ("TVC0", .other, "CPU hotspot, estimated"),
            ("TVG0", .other, "GPU hotspot, estimated"),
        ]

        private static func numbered(_ name: String, _ group: Group, _ keys: String) -> [Sensor] {
            keys.split(separator: " ").enumerated().map { index, key in
                (String(key), group, "\(name) sensor \(index + 1)")
            }
        }
    }
}

/// What macOS says about the processor.
private enum SystemInfo {
    static var chip: String { string("machdep.cpu.brand_string") ?? "" }

    static var coreLevels: [String] {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("hw.nperflevels", &count, &size, nil, 0) == 0 else { return [] }
        let names = (0..<max(0, count)).compactMap { string("hw.perflevel\($0).name") }
        return names.count == Int(count) ? names : []
    }

    private static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }
}
