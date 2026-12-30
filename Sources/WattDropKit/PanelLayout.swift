import Foundation

/// Which sections the menu-bar panel shows, and in what order.
///
/// The choice is an ordered list of single sections. What is stored may come
/// from another version of the app, so everything here starts by cleaning it.
public enum PanelLayout {
    /// The order of everything that can be chosen, for whatever has not been.
    public static let canonical: [PanelSections] = [
        .stayAwake, .apps, .history, .hardware, .temperatures, .fan, .battery, .awake,
    ]

    /// Drops what is unknown and what is repeated, and keeps the order.
    public static func cleaned(_ chosen: [PanelSections]) -> [PanelSections] {
        var seen = Set<PanelSections>()
        return chosen.filter { canonical.contains($0) && seen.insert($0).inserted }
    }

    /// What is chosen, in its order, then the rest in the usual one.
    public static func all(_ chosen: [PanelSections]) -> [PanelSections] {
        let shown = cleaned(chosen)
        return shown + canonical.filter { !shown.contains($0) }
    }

    /// Adds a section after the last chosen one that usually comes before it, so
    /// that turning sections on in any order still ends with the usual one.
    public static func adding(_ section: PanelSections, to chosen: [PanelSections]) -> [PanelSections] {
        var shown = cleaned(chosen)
        guard let rank = canonical.firstIndex(of: section), !shown.contains(section) else { return shown }
        let before = Set(canonical[..<rank])
        let place = shown.lastIndex(where: before.contains).map { $0 + 1 } ?? 0
        shown.insert(section, at: place)
        return shown
    }

    public static func removing(_ section: PanelSections, from chosen: [PanelSections]) -> [PanelSections] {
        cleaned(chosen).filter { $0 != section }
    }

    /// Moves the section at one place so that it stands before the one at
    /// `destination`, both counted before the move, as a list reports a drag.
    /// Beyond the last chosen section means last.
    public static func moving(from source: Int, to destination: Int, in chosen: [PanelSections]) -> [PanelSections] {
        var shown = cleaned(chosen)
        guard shown.indices.contains(source) else { return shown }
        let target = min(max(0, destination), shown.count)
        let section = shown.remove(at: source)
        shown.insert(section, at: target > source ? target - 1 : target)
        return shown
    }

    /// Moves a section up (negative) or down by a number of places, as far as
    /// there is room.
    public static func moving(_ section: PanelSections, by places: Int, in chosen: [PanelSections]) -> [PanelSections] {
        var shown = cleaned(chosen)
        guard let source = shown.firstIndex(of: section) else { return shown }
        shown.remove(at: source)
        shown.insert(section, at: min(max(0, source + places), shown.count))
        return shown
    }

    /// The sections whose contents are on screen: chosen, and pulled down. One
    /// left open and then taken out of the panel must not go on being measured.
    public static func visible(_ chosen: [PanelSections], open: PanelSections) -> PanelSections {
        open.intersection(PanelSections(cleaned(chosen)))
    }
}

/// The pages of the app's window, in the order of its sidebar.
public enum WindowPage: String, CaseIterable, Identifiable, Sendable {
    case overview, battery, fan, temperatures, power, history, stayAwake
    case menuBar, general

    public var id: Self { self }

    /// What has to be measured while the page is up, said as the panel sections
    /// that need the same.
    public func measures(chosen: [PanelSections], open: PanelSections) -> PanelSections {
        switch self {
        case .overview: return [.apps, .temperatures, .fan]
        case .battery: return .battery
        case .fan: return [.fan, .temperatures]
        case .temperatures: return .temperatures
        case .power: return [.apps, .hardware]
        case .history: return .history
        // It lists everything that prevents sleep.
        case .stayAwake: return .awake
        // It shows the panel itself.
        case .menuBar: return PanelLayout.visible(chosen, open: open)
        case .general: return []
        }
    }
}
