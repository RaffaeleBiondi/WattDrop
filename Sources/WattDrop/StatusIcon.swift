import AppKit

/// What the menu-bar item shows.
enum StatusIcon: Equatable {
    /// The app's drop. The bolt in it means the cable is in, whether or not the
    /// battery is charging.
    case drop(pluggedIn: Bool)
    /// A battery with its level, by the name of its symbol.
    case battery(String)

    var image: NSImage? {
        switch self {
        case .drop(true): return Self.bolt ?? Self.symbol("bolt.fill", "WattDrop, plugged in")
        case .drop(false): return Self.plain ?? Self.symbol("drop.fill", "WattDrop, on battery")
        case .battery(let name): return Self.symbol(name, "Battery")
        }
    }

    /// The same with a dot beside it: the Mac is being kept awake.
    var awakeImage: NSImage? {
        guard let image else { return nil }
        let dot: CGFloat = 5, size = NSSize(width: image.size.width + dot * 0.6, height: image.size.height)
        let marked = NSImage(size: size, flipped: false) { frame in
            image.draw(in: NSRect(origin: .zero, size: image.size))
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: frame.maxX - dot, y: frame.maxY - dot - 1, width: dot, height: dot)).fill()
            return true
        }
        marked.isTemplate = true
        marked.accessibilityDescription = [image.accessibilityDescription, "staying awake"]
            .compactMap { $0 }.joined(separator: ", ")
        return marked
    }

    // Both are missing when the binary runs outside its bundle.
    private static let bolt = drop("MenuBarIcon", "WattDrop, plugged in")
    private static let plain = drop("MenuBarIconPlain", "WattDrop, on battery")

    private static func drop(_ name: String, _ description: String) -> NSImage? {
        guard let image = Bundle.main.image(forResource: name) else { return nil }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true     // the system colours it for the menu bar
        image.accessibilityDescription = description
        return image
    }

    private static func symbol(_ name: String, _ description: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: description)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
    }
}
