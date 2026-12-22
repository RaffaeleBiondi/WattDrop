import AppKit

/// What the menu-bar item shows: the app's drop, or a battery with its level.
enum StatusIcon {
    /// - Parameter symbol: the battery to show, or nil for the drop.
    static func image(symbol: String?) -> NSImage? {
        if symbol == nil, let drop { return drop }
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        return NSImage(systemSymbolName: symbol ?? "drop.fill", accessibilityDescription: "WattDrop")?
            .withSymbolConfiguration(config)
    }

    /// Missing when the binary runs outside its bundle.
    private static let drop: NSImage? = {
        guard let image = Bundle.main.image(forResource: "MenuBarIcon") else { return nil }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true     // the system colours it for the menu bar
        image.accessibilityDescription = "WattDrop"
        return image
    }()
}
