import Foundation

/// Remembers what a power partner turned out to be once its data lines opened,
/// so that the next time it can be named while they are still closed.
///
/// Keeps a vendor and product number, a name and a kind. Nothing that tells one
/// phone from another of the same model.
final class DeviceMemory {
    private struct Entry: Codable, Equatable {
        /// Nil once two different things have used the same numbers: from then
        /// on they say nothing.
        var name: String?
        var kind: DeviceKind
    }

    static let limit = 64
    private static let key = "knownDevices"

    private let defaults: UserDefaults?
    private var entries: [String: Entry]

    /// - Parameter defaults: where to keep it, or nil for this run only.
    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        entries = defaults?.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    func identity(of partner: PowerPartner) -> DeviceIdentity? {
        guard let entry = entries[Self.key(partner)], let name = entry.name else { return nil }
        return DeviceIdentity(name: name, kind: entry.kind)
    }

    func learn(_ identity: DeviceIdentity, for partner: PowerPartner) {
        // Many devices leave the product number at 0, and what a hub is called
        // depends on what is plugged into it.
        guard partner.productID != 0, !partner.isHub, identity.kind != .hub,
              identity.isConclusive else { return }
        let key = Self.key(partner)
        var entry = Entry(name: identity.name, kind: identity.kind)
        if let old = entries[key] {
            guard old != entry, old.name != nil else { return }
            entry = Entry(name: nil, kind: .other)
        } else if entries.count >= Self.limit {
            return
        }
        entries[key] = entry
        defaults?.set(try? JSONEncoder().encode(entries), forKey: Self.key)
    }

    private static func key(_ partner: PowerPartner) -> String {
        String(format: "%04x:%04x", partner.vendorID, partner.productID)
    }
}
