import Foundation

/// One temperature sensor's reading.
public struct TemperatureReading: Equatable, Sendable, Identifiable {
    public enum Group: String, CaseIterable, Sendable {
        case superCores, efficiencyCores, gpu, battery, other
    }

    /// The SMC key.
    public let key: String
    /// Nil where nobody has established what the key measures.
    public let name: String?
    public let group: Group
    public let celsius: Double
    public var id: String { key }

    public init(key: String, name: String?, group: Group, celsius: Double) {
        self.key = key
        self.name = name
        self.group = group
        self.celsius = celsius
    }
}
