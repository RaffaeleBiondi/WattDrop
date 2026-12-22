import Foundation
import IOKit.pwr_mgt

/// Something that keeps the Mac from going to sleep by itself.
public struct AwakeHolder: Equatable, Sendable, Identifiable {
    public enum Reason: Int, Sendable, Comparable {
        case display, microphone, audio, other
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    public let pid: Int32
    public let name: String
    /// The most telling one, when it holds the Mac awake in several ways.
    public let reason: Reason
    /// When the oldest of its requests began.
    public let since: Date?
    public var id: String { name }

    public init(pid: Int32, name: String, reason: Reason, since: Date?) {
        self.pid = pid
        self.name = name
        self.reason = reason
        self.since = since
    }
}

/// Reads who asked macOS not to sleep: the list `pmset -g assertions` prints.
public enum AwakeHolders {

    public static func read(appNames: [Int32: String]) -> [AwakeHolder] {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess,
              let byProcess = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        return holders(in: byProcess.values.flatMap { $0 }) { pid in
            appNames[pid] ?? AppEnergySampler.processName(pid)
        }
    }

    private static let display: Set = ["PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"]
    private static let system: Set = [
        "PreventUserIdleSystemSleep", "NoIdleSleepAssertion", "PreventSystemSleep",
    ]

    static func holders(
        in assertions: [[String: Any]], nameOf: (Int32) -> String
    ) -> [AwakeHolder] {
        var found: [String: AwakeHolder] = [:]
        for assertion in assertions {
            guard let kind = (assertion["AssertionTrueType"] ?? assertion["AssertType"]) as? String,
                  display.contains(kind) || system.contains(kind),
                  (assertion["AssertLevel"] as? Int ?? 255) != 0,
                  let owner = assertion["AssertPID"] as? Int,
                  // The system's own bookkeeping, such as "the display is on".
                  assertion["Process Name"] as? String != "powerd" else { continue }
            // The audio system asks on behalf of whoever plays or records.
            let pid = Int32(truncatingIfNeeded: assertion["AssertionOnBehalfOfPID"] as? Int ?? owner)
            let resources = assertion["ResourcesUsed"] as? [String] ?? []
            let reason: AwakeHolder.Reason = display.contains(kind) ? .display
                : resources.contains("audio-in") ? .microphone
                : resources.contains("audio-out") ? .audio : .other
            let since = assertion["AssertStartWhen"] as? Date

            let name = nameOf(pid)
            let known = found[name]
            found[name] = AwakeHolder(
                pid: known?.pid ?? pid, name: name, reason: min(known?.reason ?? reason, reason),
                since: [known?.since, since].compactMap { $0 }.min())
        }
        return found.values.sorted { ($0.reason, $0.name) < ($1.reason, $1.name) }
    }
}
