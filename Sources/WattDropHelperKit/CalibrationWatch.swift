import Foundation

/// Says whether macOS is charging past the limit on purpose. Nothing else tells
/// a recalibration from a limit that is not being kept.
public protocol CalibrationWatching: AnyObject {
    /// - Parameter afterAbsence: nobody was watching for a while, the Mac having
    ///   slept, so it may have begun hours ago.
    /// - Parameter completion: called once, on any queue. False also when the
    ///   log could not be read.
    func look(afterAbsence: Bool, completion: @escaping @Sendable (Bool) -> Void)
}

/// Asks the unified log what macOS's charging agent said. Costs a second or two
/// of a process of its own, so it is for the rare moment that calls for it.
public final class CalibrationLog: CalibrationWatching {
    private static let phrases = ["ChargingUpForGauging", "MCL will be ignored"]
    private static let patience: TimeInterval = 60
    /// Far more than the few lines that can match.
    private static let largest = 4 * 1024 * 1024
    private let queue = DispatchQueue(label: "WattDrop.calibration", qos: .utility)

    public init() {}

    static func arguments(afterAbsence: Bool) -> [String] {
        let said = phrases.map { "eventMessage CONTAINS \"\($0)\"" }.joined(separator: " OR ")
        return ["show", "--last", afterAbsence ? "12h" : "30m", "--info", "--style", "ndjson",
                "--predicate", "process == \"PowerUIAgent\" AND (\(said))"]
    }

    /// Reads the messages themselves: the tool can repeat the question, phrases
    /// included, in what it prints around them.
    static func confirms(_ output: Data) -> Bool {
        output.split(separator: UInt8(ascii: "\n")).contains { line in
            guard let entry = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let message = entry["eventMessage"] as? String else { return false }
            return phrases.contains { message.contains($0) }
        }
    }

    public func look(afterAbsence: Bool, completion: @escaping @Sendable (Bool) -> Void) {
        let arguments = Self.arguments(afterAbsence: afterAbsence)
        queue.async {
            completion(Self.run("/usr/bin/log", arguments, for: Self.patience).map(Self.confirms) ?? false)
        }
    }

    /// Nil when it fails, says too much or takes too long.
    static func run(_ path: String, _ arguments: [String], for patience: TimeInterval) -> Data? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = [:]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .utility
        guard (try? process.run()) != nil else { return nil }

        // Killed rather than asked: it has nothing to put in order, and its end
        // is what lets the read below return.
        let deadline = DispatchWorkItem { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + patience, execute: deadline)
        var output = Data()
        while output.count <= largest,
              let part = try? pipe.fileHandleForReading.read(upToCount: 64 * 1024), !part.isEmpty {
            output.append(part)
        }
        if output.count > largest, process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
        deadline.cancel()
        return process.terminationReason == .exit && process.terminationStatus == 0
            && output.count <= largest ? output : nil
    }
}
