import Foundation

/// What the app and the helper that runs as root have to agree on.
public enum HelperContract {
    public static let label = "io.github.raffaelebiondi.wattdrop.helper"
    /// Raised whenever the helper's code changes. An installed helper with
    /// another version is replaced, which takes the password again.
    public static let version = 6
    /// The helper's words for a Mac without a fan, which is no failure.
    public static let noFan = "This Mac has no fan that WattDrop can control."
    /// How long a fan command holds without being renewed. The app renews it
    /// every `renewal` seconds, so one that quits, hangs or crashes gives the
    /// fan back to Apple.
    public static let lease: TimeInterval = 10
    public static let renewal: TimeInterval = 3
    /// The same for staying awake with the lid closed. Nothing is in danger from
    /// one moment to the next there, so it is asked for less often.
    public static let lidLease: TimeInterval = 60
    public static let lidRenewal: TimeInterval = 20
    /// Requests larger than this are refused unread.
    public static let maximumMessage = 16 * 1024
}

/// All the helper can be asked. Payloads are JSON of the types below; replies
/// carry either data or the reason there is none. There is no way to name an
/// SMC key, a path or a command.
@objc public protocol WattDropHelperXPC {
    func version(reply: @escaping (Int) -> Void)
    /// `FanCommand` in, `FanStatus` out. Doubles as the renewal.
    func setFan(_ command: Data, reply: @escaping (Data?, String?) -> Void)
    /// `FanStatus` out.
    func fanStatus(reply: @escaping (Data?, String?) -> Void)
    /// `ChargeSettings` in, `ChargeStatus` out. Outlives the app.
    func setCharge(_ settings: Data, reply: @escaping (Data?, String?) -> Void)
    /// Charge to 100% once, or call that off. `ChargeStatus` out.
    func chargeToFullOnce(_ on: Bool, reply: @escaping (Data?, String?) -> Void)
    /// `ChargeStatus` out.
    func chargeStatus(reply: @escaping (Data?, String?) -> Void)
    /// `PowerReport` out. Nothing is measured unless this is called.
    func powerReport(reply: @escaping (Data?, String?) -> Void)
    /// Keep the Mac awake with the lid closed, or no longer. `LidStatus` out.
    /// Doubles as the renewal.
    func setLid(_ staysAwake: Bool, reply: @escaping (Data?, String?) -> Void)
    /// Fan to Apple and the charge limit back to what it was before the helper.
    func prepareForRemoval(reply: @escaping (Bool) -> Void)
}

// MARK: - fan

public enum FanCommand: Codable, Equatable, Sendable {
    case automatic
    case fixed(rpm: Double)
    case curve(FanCurve)
}

public struct FanStatus: Codable, Equatable, Sendable {
    /// Why the fan is not doing exactly what was asked.
    public enum Note: String, Codable, Sendable {
        /// The safety floor asks for more than the command does.
        case protecting
        /// Below the first point of the curve, so Apple decides.
        case belowCurve
        case sensorsUnreadable
        /// Another program changed the mode. The helper lets go.
        case takenByAnotherProgram
        case writeFailed
    }

    /// What is in force. `.automatic` once a lease has run out.
    public var command: FanCommand
    public var limits: FanLimits?
    public var rpm: Double
    public var target: Double?
    /// The hottest CPU or GPU sensor, which the curve follows.
    public var hottest: Double?
    public var note: Note?

    public init(command: FanCommand, limits: FanLimits?, rpm: Double, target: Double? = nil,
                hottest: Double? = nil, note: Note? = nil) {
        self.command = command
        self.limits = limits
        self.rpm = rpm
        self.target = target
        self.hottest = hottest
        self.note = note
    }
}

// MARK: - charge

public struct ChargeSettings: Codable, Equatable, Sendable {
    public static let limits: ClosedRange<Int> = 20...100
    public static let heatLimits: ClosedRange<Double> = 30...45
    /// Smallest distance between `resumeBelow` and `limit`.
    public static let smallestRange = 2

    /// Whether there is a limit of WattDrop's. Without one, macOS goes back to the
    /// limit it had before, and the other two say nothing.
    public let isLimited: Bool
    /// Percent. 100 is no limit. Set below the present charge, macOS runs the
    /// Mac off the battery until it gets there, even with the cable in.
    public let limit: Int
    /// With a range, a charge between the two is held where it is, and charging
    /// starts again only below this. Never drains towards it.
    public let resumeBelow: Int?
    /// Pauses charging above this battery temperature, in Celsius.
    public let heatLimit: Double?

    /// No limit of WattDrop's, and perhaps a pause when the battery is hot.
    public static func macOSOwn(heatLimit: Double? = nil) -> ChargeSettings? {
        ChargeSettings(limit: 100, heatLimit: heatLimit, isLimited: false)
    }

    /// Whether this leaves everything to macOS.
    public var asksForNothing: Bool { !isLimited && heatLimit == nil }

    public init?(limit: Int, resumeBelow: Int? = nil, heatLimit: Double? = nil, isLimited: Bool = true) {
        guard Self.limits.contains(limit) else { return nil }
        if let low = resumeBelow {
            guard low >= Self.limits.lowerBound, low <= limit - Self.smallestRange else { return nil }
        }
        if let heatLimit { guard Self.heatLimits.contains(heatLimit) else { return nil } }
        self.isLimited = isLimited
        self.limit = isLimited ? limit : 100
        self.resumeBelow = isLimited ? resumeBelow : nil
        self.heatLimit = heatLimit
    }

    /// Goes through the same checks as `init`: this arrives over XPC.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let limit = try c.decode(Int.self, forKey: .limit)
        let low = try c.decodeIfPresent(Int.self, forKey: .resumeBelow)
        guard let settings = ChargeSettings(
            limit: limit, resumeBelow: low, heatLimit: try c.decodeIfPresent(Double.self, forKey: .heatLimit),
            // Up to version 2, turning the limit off was kept as a limit of 100.
            isLimited: try c.decodeIfPresent(Bool.self, forKey: .isLimited) ?? (limit < 100 || low != nil))
        else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "invalid charge settings"))
        }
        self = settings
    }

    private enum CodingKeys: String, CodingKey { case isLimited, limit, resumeBelow, heatLimit }
}

public struct ChargeStatus: Codable, Equatable, Sendable {
    public enum Activity: String, Codable, Sendable {
        /// No limit asked for.
        case unlimited
        case chargingToLimit
        case atLimit
        /// Above the limit, coming down.
        case drainingToLimit
        /// Inside the range, waiting to fall below its lower end.
        case holdingInRange
        case pausedForHeat
        case chargingToFullOnce
        /// Full, and kept so until the cable comes out.
        case fullOnce
        /// macOS is recalibrating and ignores every limit until it is done.
        case calibrating
        case onBattery
    }

    /// Nil until the helper has been given any.
    public var settings: ChargeSettings?
    public var activity: Activity
    /// The limit macOS reports, which is the proof that one is in force.
    public var registeredLimit: Int?
    public var lastCalibration: Date?
    /// macOS did not take the limit.
    public var problem: String?
    /// Another program has set a limit since, which is left alone.
    public var hasYielded: Bool
    /// What removing the helper goes back to. Nil while there is nothing to undo.
    public var originalLimit: Int?

    /// What macOS holds the battery to in the end: the limit chosen here, or its own.
    public var limit: Int {
        if hasYielded, let registeredLimit { return registeredLimit }
        if let settings, settings.isLimited { return settings.limit }
        return originalLimit ?? registeredLimit ?? 100
    }

    public init(settings: ChargeSettings?, activity: Activity, registeredLimit: Int? = nil,
                lastCalibration: Date? = nil, problem: String? = nil, hasYielded: Bool = false,
                originalLimit: Int? = nil) {
        self.settings = settings
        self.activity = activity
        self.registeredLimit = registeredLimit
        self.lastCalibration = lastCalibration
        self.problem = problem
        self.hasYielded = hasYielded
        self.originalLimit = originalLimit
    }
}

// MARK: - lid

public struct LidStatus: Codable, Equatable, Sendable {
    /// Whether closing the lid leaves the Mac awake.
    public var isHeld: Bool

    public init(isHeld: Bool) { self.isHeld = isHeld }
}

// MARK: - power

public enum ThermalPressure: String, Codable, Sendable {
    case nominal = "Nominal", moderate = "Moderate", heavy = "Heavy"
    case trapping = "Trapping", sleeping = "Sleeping"

    /// Whether the Mac is slowing down to cool off.
    public var isThrottling: Bool { self != .nominal }
}

/// What only root can measure. Watts are averages since the previous report.
public struct PowerReport: Codable, Equatable, Sendable {
    /// The whole CPU, system processes included.
    public var cpu: Double?
    public var gpu: Double?
    public var neuralEngine: Double?
    public var thermalPressure: ThermalPressure?
    /// Processes that belong to no user logged in at the screen, together.
    /// Nil until there are two readings to compare.
    public var systemProcesses: ProcessCPUPower?
    /// All processes, split by kind of core.
    public var allProcesses: ProcessCPUPower?

    public init(cpu: Double? = nil, gpu: Double? = nil, neuralEngine: Double? = nil,
                thermalPressure: ThermalPressure? = nil, systemProcesses: ProcessCPUPower? = nil,
                allProcesses: ProcessCPUPower? = nil) {
        self.cpu = cpu
        self.gpu = gpu
        self.neuralEngine = neuralEngine
        self.thermalPressure = thermalPressure
        self.systemProcesses = systemProcesses
        self.allProcesses = allProcesses
    }
}
