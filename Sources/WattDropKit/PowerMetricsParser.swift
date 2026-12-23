import Foundation

/// One sample of `powermetrics`, in watts. Nil means that it did not say.
public struct PowerMetricsSample: Equatable, Sendable {
    public var cpu: Double?
    public var gpu: Double?
    public var neuralEngine: Double?
    public var thermalPressure: ThermalPressure?

    /// Nil unless this is a property list with at least one usable figure.
    init?(plist data: Data) {
        guard let root = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        else { return nil }
        let processor = root["processor"] as? [String: Any]
        func watts(_ key: String) -> Double? {
            guard let milliwatts = (processor?[key] as? NSNumber)?.doubleValue,
                  milliwatts.isFinite, milliwatts >= 0 else { return nil }
            return milliwatts / 1000
        }
        cpu = watts("cpu_power")
        gpu = watts("gpu_power")
        neuralEngine = watts("ane_power")
        thermalPressure = (root["thermal_pressure"] as? String).flatMap(ThermalPressure.init(rawValue:))
        if cpu == nil, gpu == nil, neuralEngine == nil, thermalPressure == nil { return nil }
    }
}

/// Finds the samples in what `powermetrics -f plist` writes, however the pipe
/// happens to cut it.
///
/// The NUL that separates two samples comes just before the second one, so
/// waiting for it would hand over every sample an interval late. The closing tag
/// ends a sample, and the NUL only marks where a damaged one was abandoned.
public struct PowerMetricsParser {
    /// A sample is about 28 KB on an M5. Anything this long is not one.
    static let maximumSample = 1 << 20
    private static let closing = Data("</plist>".utf8)

    private var buffer = Data()
    /// How much of the buffer is known not to hold a closing tag.
    private var searched = 0

    public init() {}

    var buffered: Int { buffer.count }

    /// Adds a piece and returns the samples it completes, oldest first.
    public mutating func add(_ chunk: Data) -> [PowerMetricsSample] {
        buffer.append(chunk)
        var samples: [PowerMetricsSample] = []
        var start = buffer.startIndex
        var from = start + searched
        while let end = buffer.range(of: Self.closing, in: from..<buffer.endIndex)?.upperBound {
            let document = buffer[start..<end]
            let begins = document.lastIndex(of: 0).map { $0 + 1 } ?? start
            if let sample = PowerMetricsSample(plist: Data(document[begins...])) { samples.append(sample) }
            start = end
            from = end
        }
        // Copied, so that the indices start from zero again.
        buffer = Data(buffer[start...])
        // What is left of an overlong sample ends in a closing tag of its own,
        // fails to parse there, and the one after it is good again.
        if buffer.count > Self.maximumSample { buffer = Data() }
        // The tag itself may be cut in two.
        searched = max(0, buffer.count - (Self.closing.count - 1))
        return samples
    }
}
