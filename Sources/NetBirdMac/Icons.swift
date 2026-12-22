// Menu bar icons (NetBird's own macOS template icons, BSD-3-Clause) and the
// colored status dot on the menu's first line.
import AppKit

enum Icons {
    enum Tray: String {
        case connected, connecting, disconnected, error
        case needsLogin = "needs-login"
    }

    @MainActor private static var cache: [String: NSImage] = [:]

    /// Template icon for the menu bar, 18pt.
    @MainActor
    static func tray(_ t: Tray) -> NSImage {
        let name = "netbird-systemtray-\(t.rawValue)-macos"
        if let img = cache[name] { return img }
        let img = load(name) ?? NSImage(systemSymbolName: "network", accessibilityDescription: "NetBird")!
        img.size = NSSize(width: 18, height: 18)
        img.isTemplate = true
        cache[name] = img
        return img
    }

    /// Bundled PNGs live in Contents/Resources; a dev run from .build falls
    /// back to the source tree.
    private static func load(_ name: String) -> NSImage? {
        if let url = Bundle.main.url(forResource: name, withExtension: "png") {
            return NSImage(contentsOf: url)
        }
        let dev = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Resources/\(name).png")
        return NSImage(contentsOf: dev)
    }

    /// Small filled circle for the status line. Not a template, so it keeps
    /// its color.
    static func dot(_ color: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}
