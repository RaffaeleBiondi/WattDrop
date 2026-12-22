import Foundation

/// Every number and unit the panel prints.
public enum Format {
    /// Anything in the diagram: two decimals always, so figures that add up
    /// can be seen to.
    public static func flowWatts(_ w: Double) -> String {
        String(format: "%.2f W", w)
    }

    /// App rows are an attribution, not a sensor, so they claim less: one
    /// decimal, and none once they are large.
    public static func appWatts(_ w: Double) -> String {
        w >= 10 ? String(format: "%.0f W", w) : String(format: "%.1f W", w)
    }

    /// Printed size, or only what this connection agreed to.
    public static func adapterRating(_ rating: AdapterRating) -> String {
        switch rating {
        case .rated(let watts): return "\(watts) W rated"
        case .negotiated(let watts): return "up to \(watts) W"
        }
    }
}
