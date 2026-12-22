import Foundation

/// Turns points into the strokes and areas a chart draws, broken at gaps.
public enum HistoryCurve {

    public struct Sample: Equatable, Sendable {
        public var date: Date
        public var watts: Double
    }

    /// An unbroken stretch of one line.
    public struct Run: Equatable, Sendable, Identifiable {
        public var id: Int
        public var samples: [Sample]
    }

    /// An unbroken stretch of the battery going one way.
    public struct Area: Equatable, Sendable, Identifiable {
        public var id: Int
        public var isCharging: Bool
        public var samples: [Sample]
    }

    /// One run per unbroken stretch, held level out to the edges of its first
    /// and last bucket. Without that a lone bucket, which is all the day view
    /// has for its first five minutes, would be a line of no length.
    public static func lines(
        _ points: [HistoryPoint], _ value: KeyPath<HistoryWatts, Double>
    ) -> [Run] {
        var runs: [Run] = []
        var samples: [Sample] = []
        var end = Date.distantPast
        func close() {
            guard let last = samples.last else { return }
            samples.append(Sample(date: end, watts: last.watts))
            runs.append(Run(id: runs.count, samples: samples))
            samples = []
        }
        for point in points {
            guard let watts = point.watts?[keyPath: value] else { close(); continue }
            if samples.isEmpty { samples.append(Sample(date: point.start, watts: watts)) }
            samples.append(Sample(date: point.date, watts: watts))
            end = point.end
        }
        close()
        return runs
    }

    /// The battery's line cut where it crosses zero, so that each piece can be
    /// filled in its own colour without the two overlapping at the turn.
    public static func batteryAreas(_ points: [HistoryPoint]) -> [Area] {
        var areas: [Area] = []
        for run in lines(points, \.battery) {
            var samples: [Sample] = []
            func close() {
                if let peak = samples.first(where: { $0.watts != 0 }) {
                    areas.append(Area(id: areas.count, isCharging: peak.watts > 0, samples: samples))
                }
                samples = []
            }
            var previous: Sample?
            for sample in run.samples {
                if let p = previous, p.watts * sample.watts < 0 {
                    let share = p.watts / (p.watts - sample.watts)
                    let turn = Sample(
                        date: p.date + sample.date.timeIntervalSince(p.date) * share, watts: 0)
                    samples.append(turn)
                    close()
                    samples = [turn]
                }
                samples.append(sample)
                if sample.watts == 0 {
                    // Closes a piece that ends here; the next may start here.
                    close()
                    samples = [sample]
                }
                previous = sample
            }
            close()
        }
        return areas
    }
}
