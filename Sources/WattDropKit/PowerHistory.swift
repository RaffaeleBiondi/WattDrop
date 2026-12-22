import Foundation

/// The last 24 hours of power, in three resolutions.
///
/// It lives off readings the app takes anyway: it owns no timer and never
/// touches a sensor. Each window is a ring of fixed size, so a day costs the
/// same few kilobytes whether it has just begun or been overwritten a hundred
/// times, and the oldest data goes by being written over.
///
/// Buckets hold energy and the time it was measured over, not averages. Watts
/// and watt-hours then come out of the same numbers, and a bucket that was only
/// half covered does not pass for a whole one.
public struct PowerHistory: Sendable {

    public enum Window: Int, CaseIterable, Sendable {
        case tenMinutes, oneHour, day

        /// Seconds the window reaches back.
        public var length: TimeInterval { bucketWidth * Double(bucketCount) }
        /// Seconds each point stands for.
        public var bucketWidth: TimeInterval {
            switch self {
            case .tenMinutes: 5
            case .oneHour: 30
            case .day: 300
            }
        }
        public var bucketCount: Int { self == .day ? 288 : 120 }
    }

    /// The longest time one reading can answer for. The slowest cadence with
    /// its timer as late as the system may make it still counts; past that,
    /// nobody was measuring, and guessing would invent energy.
    public static let maximumSpan: TimeInterval = {
        let slowest = SamplingCadence.interval(
            panelVisible: false, showsWatts: false, displayAsleep: false) ?? 15
        return slowest + SamplingCadence.tolerance(for: slowest, panelVisible: false) + 5
    }()

    /// Seconds from a clock that never jumps and, unlike `systemUptime`, keeps
    /// counting while the Mac sleeps. On one that stops, eight hours of sleep
    /// would vanish and yesterday evening would sit right next to this morning.
    public static var now: TimeInterval {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9
    }

    private var rings = Window.allCases.map(Ring.init)

    /// Where the last reading falls on the history's own timeline: seconds that
    /// start out equal to the wall clock and from then on follow only the
    /// monotonic one. Buckets are cut from this, so no change to the wall clock
    /// can reorder them or fill one twice.
    private var position: Double?
    /// Wall clock minus timeline. Turns bucket times into dates.
    private var labelOffset = 0.0
    /// A pair of matching instants on the two clocks. Positions are measured
    /// from here rather than summed, so rounding does not pile up over a day.
    private var anchor: (monotonic: Double, position: Double)?
    private var lastMonotonic = -Double.infinity
    /// Whether the next reading may answer for the time since the last one.
    private var isContinuous = false

    /// Moves whenever measured time is added, so a caller can tell whether
    /// there is anything new to save.
    public private(set) var changeCount = 0

    public init() {}

    // MARK: - recording

    /// Records a reading, which stands for the time since the one before.
    ///
    /// - Parameters:
    ///   - monotonic: seconds from `PowerHistory.now`.
    ///   - wallClock: used only to label the buckets.
    public mutating func add(
        _ snapshot: PowerSnapshot, at monotonic: TimeInterval = PowerHistory.now, wallClock: Date = Date()
    ) {
        guard monotonic.isFinite else { return }
        let wall = wallClock.timeIntervalSinceReferenceDate
        let previous = position
        let current: Double
        if let anchor, monotonic >= lastMonotonic {
            current = anchor.position + (monotonic - anchor.monotonic)
        } else {
            // The first reading of this run. Only the wall clock knows how long
            // it has been since the saved ones, and it may not move us back.
            current = max(previous ?? wall, wall - labelOffset)
            anchor = (monotonic, current)
            isContinuous = false
        }
        lastMonotonic = monotonic
        position = current

        // The clock was set, or has drifted far enough to show. Either way the
        // readings are as old as they were, so all their labels move together.
        // Following it more closely would relabel, and so redraw, every point
        // on every reading.
        if abs(wall - (current + labelOffset)) > 1 { labelOffset = wall - current }

        let rates = Bucket(rates: snapshot)
        let covers = isContinuous && rates.isUsable
        isContinuous = rates.isUsable
        for i in rings.indices { rings[i].advance(to: current) }
        guard covers, let previous, current > previous, current - previous <= Self.maximumSpan
        else { return }
        for i in rings.indices { rings[i].record(rates, from: previous, to: current) }
        changeCount &+= 1
    }

    /// Breaks continuity: the time up to the next reading will not be counted,
    /// however short. For sleep and waking, when the last reading says nothing
    /// about what followed it.
    public mutating func interrupt() {
        isContinuous = false
    }

    // MARK: - reading back

    /// Every point of the window, oldest first, evenly spaced, with nil watts
    /// where nothing was measured. Empty until the first reading.
    public func series(for window: Window) -> [HistoryPoint] {
        guard position != nil else { return [] }
        let ring = rings[window.rawValue]
        return ring.slots.map { slot in
            let bucket = ring[slot]
            return HistoryPoint(
                start: Date(timeIntervalSinceReferenceDate: Double(slot) * ring.width + labelOffset),
                width: ring.width, coveredSeconds: bucket.seconds, watts: bucket.averageWatts)
        }
    }

    /// Energy over the window, and how much of it was actually measured.
    public func totals(for window: Window) -> HistoryTotals {
        var sum = Bucket()
        if position != nil {
            let ring = rings[window.rawValue]
            for slot in ring.slots { sum.add(ring[slot]) }
        }
        return HistoryTotals(
            input: sum.input / 3600, mac: sum.mac / 3600,
            charged: sum.charged / 3600, discharged: sum.discharged / 3600,
            devices: sum.devices / 3600,
            coveredSeconds: sum.seconds, window: window)
    }
}

// MARK: - what comes out

/// Watts on each line of the chart.
public struct HistoryWatts: Equatable, Sendable {
    public var input: Double
    public var mac: Double
    /// Net: positive into the battery, negative out of it.
    public var battery: Double
    public var devices: Double

    public init(input: Double, mac: Double, battery: Double, devices: Double) {
        self.input = input
        self.mac = mac
        self.battery = battery
        self.devices = devices
    }

    public init(_ snapshot: PowerSnapshot) {
        self.init(input: snapshot.adapterPower, mac: snapshot.macLoad,
                  battery: snapshot.batteryPower, devices: snapshot.deviceLoad)
    }
}

/// One bucket, as the chart wants it.
public struct HistoryPoint: Equatable, Sendable, Identifiable {
    public var start: Date
    /// Seconds the point stands for.
    public var width: TimeInterval
    /// How many of those were measured.
    public var coveredSeconds: TimeInterval
    /// Averages over the measured part; nil marks a gap.
    public var watts: HistoryWatts?

    public init(start: Date, width: TimeInterval, coveredSeconds: TimeInterval, watts: HistoryWatts?) {
        self.start = start
        self.width = width
        self.coveredSeconds = coveredSeconds
        self.watts = watts
    }

    public var id: Date { start }
    public var end: Date { start + width }
    /// The middle of the bucket, which is where its average belongs.
    public var date: Date { start + width / 2 }
}

/// Energy over a window, in watt-hours.
public struct HistoryTotals: Equatable, Sendable {
    public var input: Double
    public var mac: Double
    /// Into and out of the battery. Kept apart: a pack that was filled and
    /// emptied again did a good deal of work, and a net figure would hide it.
    public var charged: Double
    public var discharged: Double
    public var devices: Double
    /// Seconds of the window that were measured.
    public var coveredSeconds: TimeInterval
    public var window: PowerHistory.Window

    public init(input: Double = 0, mac: Double = 0, charged: Double = 0, discharged: Double = 0,
                devices: Double = 0, coveredSeconds: TimeInterval = 0, window: PowerHistory.Window) {
        self.input = input
        self.mac = mac
        self.charged = charged
        self.discharged = discharged
        self.devices = devices
        self.coveredSeconds = coveredSeconds
        self.window = window
    }

    /// The newest bucket is always still filling, so a window with nothing
    /// missing is up to one bucket short of its nominal length.
    public var isComplete: Bool {
        coveredSeconds >= window.length - window.bucketWidth - 0.01
    }
}

// MARK: - storage

/// Joules per series and the seconds they were measured over. The same shape
/// with one second in it doubles as a set of watts.
private struct Bucket {
    var seconds = 0.0
    var input = 0.0
    var mac = 0.0
    var charged = 0.0
    var discharged = 0.0
    var devices = 0.0

    static let fieldCount = 6
    /// Far beyond any laptop. Only there to refuse nonsense.
    static let maximumWatts = 10_000.0

    init() {}

    init(rates snapshot: PowerSnapshot) {
        seconds = 1
        // Not clamped with max(0, _), which can turn NaN into a plausible zero.
        input = snapshot.adapterPower < 0 ? 0 : snapshot.adapterPower
        // Taken once: each of these walks the list of accessories.
        devices = snapshot.deviceLoad
        mac = snapshot.systemLoad - devices
        charged = snapshot.batteryPower > 0 ? snapshot.batteryPower : 0
        discharged = snapshot.batteryPower < 0 ? -snapshot.batteryPower : 0
        if mac < 0 { mac = 0 }
        if !snapshot.batteryPower.isFinite || !snapshot.systemLoad.isFinite { seconds = .nan }
    }

    /// Rejects NaN too, since every comparison with it is false.
    var isUsable: Bool { isPlausible(within: 1) }

    func isPlausible(within width: Double) -> Bool {
        let joules = 0...(width * Self.maximumWatts)
        // A hair of slack for the rounding of a full bucket.
        return (0...(width + 1e-3)).contains(seconds)
            && joules.contains(input) && joules.contains(mac) && joules.contains(charged)
            && joules.contains(discharged) && joules.contains(devices)
    }

    /// Adds another bucket, or `scale` seconds' worth of a set of watts.
    mutating func add(_ other: Bucket, scale: Double = 1) {
        seconds += other.seconds * scale
        input += other.input * scale
        mac += other.mac * scale
        charged += other.charged * scale
        discharged += other.discharged * scale
        devices += other.devices * scale
    }

    var averageWatts: HistoryWatts? {
        // Less than this is rounding, not a measurement.
        guard seconds > 1e-3 else { return nil }
        return HistoryWatts(input: input / seconds, mac: mac / seconds,
                            battery: (charged - discharged) / seconds, devices: devices / seconds)
    }
}

/// Buckets addressed by slot, the number of whole bucket widths since the
/// timeline's zero. A slot always lands on the same place in the array, so
/// moving on is a matter of clearing what it lands on.
private struct Ring {
    let width: Double
    var buckets: [Bucket]
    var head: Int?

    init(_ window: PowerHistory.Window) {
        width = window.bucketWidth
        buckets = Array(repeating: Bucket(), count: window.bucketCount)
    }

    /// The slots currently held, oldest first.
    var slots: Range<Int> {
        guard let head else { return 0..<0 }
        return (head - buckets.count + 1)..<(head + 1)
    }

    subscript(slot: Int) -> Bucket { buckets[index(slot)] }

    private func index(_ slot: Int) -> Int {
        let r = slot % buckets.count
        return r < 0 ? r + buckets.count : r
    }

    private func slot(at position: Double) -> Int { Int((position / width).rounded(.down)) }

    /// Makes room up to `position`, dropping what falls off the far end.
    mutating func advance(to position: Double) {
        let new = slot(at: position)
        guard let old = head else { head = new; return }
        guard new > old else { return }
        // After a long pause everything is stale; once round is enough.
        for slot in max(old + 1, new - buckets.count + 1)...new { buckets[index(slot)] = Bucket() }
        head = new
    }

    /// Shares a stretch of constant power among the buckets it crosses. The
    /// stretch must end at or before the head and be shorter than the ring.
    mutating func record(_ rates: Bucket, from: Double, to: Double) {
        var slot = slot(at: from)
        var time = from
        while time < to {
            let edge = min(to, Double(slot + 1) * width)
            if edge > time { buckets[index(slot)].add(rates, scale: edge - time) }
            time = max(time, edge)
            slot += 1
        }
    }

    /// Moves the head back to `position`, dropping every bucket that had not
    /// ended by then.
    mutating func rewind(to position: Double) {
        guard let old = head else { return }
        let new = slot(at: position)
        guard new <= old else { return }
        for slot in max(new, old - buckets.count + 1)...old { buckets[index(slot)] = Bucket() }
        head = new
    }
}

// MARK: - archiving

extension PowerHistory {
    // magic, version, checksum, then doubles: position, label offset and every
    // bucket of every ring. All little-endian, and always the same size, which
    // is what gives a truncated file away.
    private static let magic: UInt32 = 0x4850_4650      // "PFPH"
    private static let version: UInt32 = 1
    private static let headerSize = 16
    private static let valueCount =
        2 + Window.allCases.reduce(0) { $0 + $1.bucketCount } * Bucket.fieldCount
    /// Bytes in an archive.
    static let archiveSize = headerSize + valueCount * 8

    /// Nil when there is nothing worth keeping yet.
    func archive() -> Data? {
        position == nil ? nil : Self.seal(archivedValues)
    }

    var archivedValues: [Double] {
        var values = [position ?? 0, labelOffset]
        values.reserveCapacity(Self.valueCount)
        for ring in rings {
            for b in ring.buckets {
                values.append(b.seconds)
                values.append(b.input)
                values.append(b.mac)
                values.append(b.charged)
                values.append(b.discharged)
                values.append(b.devices)
            }
        }
        return values
    }

    static func seal(_ values: [Double]) -> Data {
        var data = Data(capacity: headerSize + values.count * 8)
        func append(_ value: some FixedWidthInteger) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let bits = values.map(\.bitPattern)
        append(magic)
        append(version)
        append(checksum(bits))
        bits.map(\.littleEndian).withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    /// FNV-1a over whole words: enough to notice damage, which is all it is for.
    private static func checksum(_ words: [UInt64]) -> UInt64 {
        words.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ $1) &* 0x100_0000_01b3 }
    }

    /// Reads an archive back as of `wallClock`, without anything that is over a
    /// day old or that the clock says has yet to happen. Nil unless every byte
    /// is as it was written and every value is possible.
    init?(archive data: Data, wallClock: Date) {
        guard data.count == Self.archiveSize else { return nil }
        let (header, bits): ([UInt64], [UInt64]) = data.withUnsafeBytes { raw in
            let words = (0..<data.count / 8).map {
                UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 8, as: UInt64.self))
            }
            return (Array(words.prefix(2)), Array(words.dropFirst(2)))
        }
        guard header[0] == UInt64(Self.version) << 32 | UInt64(Self.magic),
              header[1] == Self.checksum(bits) else { return nil }
        let values = bits.map(Double.init(bitPattern:))

        // Generous, but small enough to be turned into a slot safely.
        let sane = -1e11...1e11
        let wall = wallClock.timeIntervalSinceReferenceDate
        let saved = values[0], offset = values[1]
        guard sane.contains(saved), sane.contains(offset), sane.contains(wall) else { return nil }

        self.init()
        var next = 2
        for r in rings.indices {
            for b in rings[r].buckets.indices {
                var bucket = Bucket()
                bucket.seconds = values[next]
                bucket.input = values[next + 1]
                bucket.mac = values[next + 2]
                bucket.charged = values[next + 3]
                bucket.discharged = values[next + 4]
                bucket.devices = values[next + 5]
                guard bucket.isPlausible(within: rings[r].width) else { return nil }
                rings[r].buckets[b] = bucket
                next += Bucket.fieldCount
            }
            rings[r].advance(to: saved)     // an empty ring only takes its head from this
        }

        labelOffset = offset
        var current = wall - offset
        if current < saved, saved - current <= Self.maximumSpan {
            current = saved                 // an ordinary correction, not a clock set back
        }
        for r in rings.indices {
            if current < saved { rings[r].rewind(to: current) } else { rings[r].advance(to: current) }
        }
        position = current
    }
}
