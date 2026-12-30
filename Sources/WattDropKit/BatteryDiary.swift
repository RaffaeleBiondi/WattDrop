import Foundation

/// What the battery went through, day by day: how much was drawn and put back,
/// each charge, and when a cycle was completed.
///
/// macOS says only how many cycles there have been. When they were, and what a
/// day took, is known from the moment WattDrop looks on.
public struct BatteryDiary: Codable, Equatable, Sendable {
    /// Levels are percentages of a full battery.
    public struct Day: Codable, Equatable, Sendable, Identifiable {
        public var start: Date
        public var charged = 0.0
        public var drained = 0.0
        /// As last read that day. Nil on days taken from macOS's log.
        public var cycles: Int?
        public var health: Double?
        public var id: Date { start }

        public init(start: Date, charged: Double = 0, drained: Double = 0, cycles: Int? = nil, health: Double? = nil) {
            self.start = start
            self.charged = charged
            self.drained = drained
            self.cycles = cycles
            self.health = health
        }
    }

    public struct Charge: Codable, Equatable, Sendable, Identifiable {
        public var start: Date
        public var end: Date
        public var from: Double
        public var to: Double
        public var id: Date { start }

        public init(start: Date, end: Date, from: Double, to: Double) {
            self.start = start
            self.end = end
            self.from = from
            self.to = to
        }
    }

    /// The count going up. It happened between two readings, which are days
    /// apart if WattDrop was closed.
    public struct Completion: Codable, Equatable, Sendable {
        public var cycles: Int
        public var after: Date
        public var before: Date
    }

    /// One reading, from the battery or from macOS's log.
    public struct Reading: Equatable, Sendable {
        public var date: Date
        public var percent: Double
        public var isPluggedIn: Bool
        public var cycles: Int?
        public var health: Double?

        public init(date: Date, percent: Double, isPluggedIn: Bool, cycles: Int? = nil, health: Double? = nil) {
            self.date = date
            self.percent = percent
            self.isPluggedIn = isPluggedIn
            self.cycles = cycles
            self.health = health
        }
    }

    private struct Last: Codable, Equatable, Sendable {
        var date: Date
        /// Follows the readings, but not a gauge that wavers by a point.
        var level: Double
        var cycles: Int?
        var cyclesDate: Date?
    }

    /// What is dated later than the clock now says, after it went back. Either
    /// it had run ahead, or it is wrong now and this is the true history. There
    /// is no telling which, so it is kept apart until its time comes.
    private struct Ahead: Codable, Equatable, Sendable {
        /// What the clock went back from, and to.
        var from: Date
        var to: Date
        var days: [Day]
        var charges: [Charge]
        var completion: Completion?
        var replaced: Date?

        var due: Date { days.first?.start ?? from }
    }

    /// Oldest first, both, and none later than the last reading.
    public private(set) var days: [Day] = []
    public private(set) var charges: [Charge] = []
    public private(set) var lastCompletion: Completion?
    /// Drawn since then, so how far along the next cycle is. Nil until one has
    /// been seen.
    public private(set) var drainedSinceCompletion: Double?
    /// When the count went down, which only another battery explains.
    public private(set) var replaced: Date?
    /// Whether macOS's log has been read.
    public var hasImported = false

    private var last: Last?
    private var ahead: Ahead?
    private var isCharging = false

    /// Ten years, and more charges than a chart will ever show.
    static let maximumDays = 3660, maximumCharges = 500
    /// Less than this is a gauge finding its feet, or a limit being held.
    static let smallestCharge = 3.0
    /// After a longer pause nobody knows which day the change belongs to.
    static let longestPause: TimeInterval = 86_400
    static let shortBreak: TimeInterval = 900
    /// The clock is put right by seconds, and the log and the battery overlap by
    /// little more. Waiting that out costs nothing: the change is counted once
    /// the time is reached again. Past a few hours that is too long to wait.
    static let longestOverlap: TimeInterval = 3 * 3600

    public init() {}

    /// Returns whether anything changed that is worth saving or drawing.
    @discardableResult
    public mutating func add(_ reading: Reading, calendar: Calendar = .current) -> Bool {
        guard reading.percent.isFinite, (0...100).contains(reading.percent) else { return false }
        guard let last else {
            last = Last(date: reading.date, level: reading.percent)
            note(reading, calendar)
            return true
        }
        let pause = reading.date.timeIntervalSince(last.date)
        let wentBack = pause < -Self.longestOverlap
        guard pause >= 0 || wentBack else { return false }

        let before = self
        if wentBack { goBack(to: reading.date, from: last.date) } else { catchUp(to: reading.date, after: pause) }
        self.last?.date = reading.date
        if !reading.isPluggedIn { endCharge() }

        let change = reading.percent - last.level
        let isUnexplained = !reading.isPluggedIn && change > 0
        if wentBack || pause > Self.longestPause {
            endCharge()
            self.last?.level = reading.percent
        } else if isUnexplained {
            // Either the gauge corrects itself, or the cable came and went
            // while nobody looked.
            if change >= Self.smallestCharge {
                self.last?.level = reading.percent
                if pause > 300 {
                    self.days[day(reading.date, calendar)].charged += change
                    append(Charge(start: last.date, end: reading.date, from: last.level, to: reading.percent))
                }
            }
        } else if change > 0 {
            self.last?.level = reading.percent
            self.days[day(reading.date, calendar)].charged += change
            if isCharging, let i = charges.indices.last {
                charges[i].to = reading.percent
                charges[i].end = reading.date
            } else {
                append(Charge(start: last.date, end: reading.date, from: last.level, to: reading.percent))
                isCharging = true
            }
        } else if change < 0 {
            self.last?.level = reading.percent
            self.days[day(reading.date, calendar)].drained -= change
            drainedSinceCompletion = drainedSinceCompletion.map { $0 - change }
            // A battery kept inside a range starts over from the bottom of it.
            if isCharging, let top = charges.last?.to, top - reading.percent >= Self.smallestCharge { endCharge() }
        }
        note(reading, calendar)
        return days != before.days || charges != before.charges || lastCompletion != before.lastCompletion
            || replaced != before.replaced
    }

    /// Sets apart what is dated after `date`, on top of what already was.
    private mutating func goBack(to date: Date, from: Date) {
        endCharge()
        let allDays = days + (ahead?.days ?? []), allCharges = charges + (ahead?.charges ?? [])
        days = allDays.filter { $0.start <= date }
        charges = allCharges.filter { $0.end <= date }
        var apart = Ahead(from: max(from, ahead?.from ?? from), to: date, days: allDays.filter { $0.start > date },
                          charges: allCharges.filter { $0.end > date }, completion: ahead?.completion, replaced: ahead?.replaced)
        // These did happen, and by now at the latest.
        let known = days.last?.start ?? date
        if let late = lastCompletion, late.before > date {
            apart.completion = apart.completion ?? late
            lastCompletion = Completion(cycles: late.cycles, after: late.after <= date ? late.after : known, before: date)
        }
        if let late = replaced, late > date {
            apart.replaced = apart.replaced ?? late
            replaced = date
        }
        if let read = last?.cyclesDate, read > date { last?.cyclesDate = known }
        ahead = apart
    }

    /// Puts back what was set apart, once its time has come.
    private mutating func catchUp(to date: Date, after pause: TimeInterval) {
        guard var apart = ahead, date >= apart.due else { return }
        // A charge under way stays the last one.
        let current = isCharging ? charges.popLast() : nil
        days += apart.days.filter { $0.start <= date }
        charges += apart.charges.filter { $0.end <= date } + [current].compactMap { $0 }
        apart.days.removeAll { $0.start <= date }
        apart.charges.removeAll { $0.end <= date }
        ahead = apart
        guard date >= apart.from else { return }
        ahead = nil
        // A leap means that the clock was wrong in between, as far as anyone
        // can tell: the old dates hold, and what came since is only known to
        // have happened by now.
        guard pause > Self.longestPause else { return }
        if let completion = apart.completion {
            lastCompletion = completion
        } else if let since = lastCompletion, since.before >= apart.to {
            lastCompletion?.before = date
        }
        if let old = apart.replaced {
            replaced = old
        } else if let since = replaced, since >= apart.to {
            replaced = date
        }
    }

    private mutating func append(_ charge: Charge) {
        // A cable pulled out for a moment does not make two of one.
        if let last = charges.last, charge.start.timeIntervalSince(last.end) < Self.shortBreak,
           abs(charge.from - last.to) < Self.smallestCharge, last.to < 99.5 {
            charges[charges.count - 1].end = charge.end
            charges[charges.count - 1].to = max(last.to, charge.to)
            return
        }
        charges.append(charge)
        if charges.count > Self.maximumCharges { charges.removeFirst(charges.count - Self.maximumCharges) }
    }

    private mutating func endCharge() {
        guard isCharging else { return }
        isCharging = false
        if let charge = charges.last, charge.to - charge.from < Self.smallestCharge { charges.removeLast() }
    }

    private mutating func note(_ reading: Reading, _ calendar: Calendar) {
        let i = day(reading.date, calendar)
        if let health = reading.health, abs((days[i].health ?? -1) - health) >= 0.1 { days[i].health = health }
        guard let cycles = reading.cycles else { return }
        if let known = last?.cycles {
            if cycles > known {
                lastCompletion = Completion(cycles: cycles, after: last?.cyclesDate ?? reading.date, before: reading.date)
                drainedSinceCompletion = 0
                ahead?.completion = nil
            } else if cycles < known {
                for j in days.indices { days[j].cycles = nil }
                lastCompletion = nil
                drainedSinceCompletion = nil
                replaced = reading.date
                for j in (ahead?.days ?? []).indices { ahead?.days[j].cycles = nil }
                ahead?.completion = nil
                ahead?.replaced = nil
            }
        }
        last?.cycles = cycles
        last?.cyclesDate = reading.date
        if days[i].cycles != cycles { days[i].cycles = cycles }
    }

    /// Where that day is, made if need be. Readings come in order.
    private mutating func day(_ date: Date, _ calendar: Calendar) -> Int {
        // Asked every second, and a calendar takes its time.
        if let newest = days.last, date >= newest.start, date.timeIntervalSince(newest.start) < 82_800 {
            return days.count - 1
        }
        let start = calendar.startOfDay(for: date)
        // Moving to another time zone can put the start before the last one.
        if let newest = days.last, start <= newest.start { return days.count - 1 }
        days.append(Day(start: start))
        if days.count > Self.maximumDays { days.removeFirst(days.count - Self.maximumDays) }
        return days.count - 1
    }

    /// The last time it was filled right up.
    public var lastFull: Date? { charges.last { $0.to >= 99.5 }?.end }

    /// How much of the next cycle has been drawn, 0...1. A cycle is a whole
    /// battery's worth, however many charges that took.
    public var nextCycle: Double? { drainedSinceCompletion.map { min(0.99, $0 / 100) } }
}

// MARK: - over the years

/// The cycles against time: what was seen, what must have come before, and
/// where it is heading.
public struct CycleTrend: Equatable, Sendable {
    public struct Point: Equatable, Sendable, Identifiable {
        public let date: Date
        public let cycles: Double
        public var id: Date { date }

        public init(date: Date, cycles: Double) {
            self.date = date
            self.cycles = cycles
        }
    }

    /// The day this Mac was first set up, or its battery replaced. The count is
    /// taken to have been zero then.
    public let start: Date?
    /// Only days when it was read, up to now.
    public let seen: [Point]
    public let design: Int?
    /// On average since the start. Nil while that is too short to mean anything.
    public let perMonth: Double?
    /// When the design figure is reached at that pace. Nil once it has been.
    public let reachesDesign: Date?

    static let month = 365.25 / 12 * 86_400

    public init?(_ diary: BatteryDiary, cycles: Int?, design: Int?, setUp: Date?, now: Date) {
        guard let cycles, cycles >= 0 else { return nil }
        self.design = design
        let start = (diary.replaced ?? setUp).flatMap { $0 < now ? $0 : nil }
        self.start = start
        // A wrong clock leaves a day where it does not belong. The count began
        // at the start and only goes up, so what says otherwise is left out.
        let earliest = start.map { $0 - 86_400 } ?? .distantPast
        var seen = [Point(date: now, cycles: Double(cycles))], lowest = cycles
        for day in diary.days.reversed() where day.start < now && day.start > earliest {
            guard let count = day.cycles, count <= lowest else { continue }
            lowest = count
            seen.append(Point(date: day.start, cycles: Double(count)))
        }
        self.seen = seen.reversed()
        let months = start.map { now.timeIntervalSince($0) / Self.month } ?? 0
        let pace = months >= 2 && cycles > 0 ? Double(cycles) / months : nil
        perMonth = pace
        reachesDesign = pace.flatMap { pace in
            guard let design, design > cycles else { return nil }
            return now.addingTimeInterval(Double(design - cycles) / pace * Self.month)
        }
    }
}

// MARK: - macOS's log

/// The charge as macOS's own log has it, which goes back about a week. Read
/// once, so that the charts do not start out empty.
public enum PowerLog {
    /// `2026-12-23 11:02:14 +0100 DarkWake ... Using BATT (Charge:18%)`
    ///
    /// The log runs to many megabytes, so this looks for the few lines that
    /// matter in the bytes and makes text of those alone.
    public static func readings(in log: Data) -> [BatteryDiary.Reading] {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        let mark = Data("(Charge:".utf8), newline = UInt8(ascii: "\n")
        var readings: [BatteryDiary.Reading] = [], from = log.startIndex
        while let found = log.range(of: mark, in: from..<log.endIndex) {
            let start = log[from..<found.lowerBound].lastIndex(of: newline).map { $0 + 1 } ?? from
            let end = log[found.upperBound...].firstIndex(of: newline) ?? log.endIndex
            from = end
            let level = String(decoding: log[found.upperBound..<end].prefix(8), as: UTF8.self).drop { $0 == " " }
            let digits = level.prefix { $0.isNumber }, after = level.dropFirst(digits.count).first
            // A long line is cut short, and 59 then reads as 5.
            guard after == "%" || after == ")", let percent = Double(digits), (0...100).contains(percent) else { continue }
            let before = String(decoding: log[start..<found.lowerBound], as: UTF8.self)
            guard let using = before.range(of: "Using ", options: .backwards) else { continue }
            let isPluggedIn = before[using.upperBound...].hasPrefix("AC")
            // Thousands of lines say the same as the one before.
            if let last = readings.last, last.percent == percent, last.isPluggedIn == isPluggedIn { continue }
            guard let date = format.date(from: String(before.prefix(25))) else { continue }
            readings.append(.init(date: date, percent: percent, isPluggedIn: isPluggedIn))
        }
        return readings
    }

    /// Takes a few seconds, so not on the main thread.
    public static func read() -> [BatteryDiary.Reading] {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "log"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = (try? output.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        return readings(in: data)
    }
}

/// When this Mac was first set up: the age of the mark macOS leaves then.
/// Erasing the Mac starts it over.
public enum MacAge {
    public static func setUp(mark: String = "/var/db/.AppleSetupDone") -> Date? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: mark)
        let dates = [attributes?[.creationDate], attributes?[.modificationDate]].compactMap { $0 as? Date }
        // Before there were Macs like these it is a clock that was not set yet.
        return dates.filter { $0.timeIntervalSince1970 > 1_262_304_000 }.min()
    }
}

/// Keeps the diary on disk. Like `HistoryStore`, it never gets in the way: what
/// cannot be read is an empty diary.
public final class BatteryDiaryStore {
    let file: URL
    private let queue = DispatchQueue(label: "WattDrop.diary", qos: .utility)
    private var saved: BatteryDiary?
    private var lastTurn: TimeInterval?

    public init(directory: URL? = nil) {
        file = (directory ?? URL.applicationSupportDirectory.appending(path: "WattDrop")).appending(path: "battery.json")
    }

    public func load() -> BatteryDiary {
        let diary = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(BatteryDiary.self, from: $0) }
        saved = diary
        return diary ?? BatteryDiary()
    }

    public func saveIfDue(_ diary: BatteryDiary, at monotonic: TimeInterval = PowerHistory.now) {
        guard let last = lastTurn, monotonic >= last else {
            lastTurn = monotonic
            return
        }
        guard monotonic - last >= HistoryStore.interval else { return }
        lastTurn = monotonic
        _ = write(diary)
    }

    /// Waits for it, though not for long. For sleep and quitting.
    public func saveNow(_ diary: BatteryDiary) {
        _ = write(diary)?.wait(timeout: .now() + .seconds(1))
    }

    private func write(_ diary: BatteryDiary) -> DispatchWorkItem? {
        guard diary != saved, let data = try? JSONEncoder().encode(diary) else { return nil }
        saved = diary
        let item = DispatchWorkItem { [file] in _ = HistoryStore.replace(file, with: data) }
        queue.async(execute: item)
        return item
    }
}
