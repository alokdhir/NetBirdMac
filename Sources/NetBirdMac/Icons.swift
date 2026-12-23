// Menu bar icons (NetBird's own macOS template icons, BSD-3-Clause) and the
// colored status dot on the menu's first line.
import AppKit

enum Icons {
    enum Tray: String {
        case connected, connecting, disconnected, error
        case needsLogin = "needs-login"
    }

    @MainActor private static var cache: [String: NSImage] = [:]

    /// Template icon for the menu bar. NetBird's PNGs are 366px squares with
    /// wide transparent margins, so crop to the bird (plus badge) and draw it
    /// 14pt tall (16 looked a touch big next to other menu bar glyphs).
    @MainActor
    static func tray(_ t: Tray) -> NSImage {
        let name = "netbird-systemtray-\(t.rawValue)-macos"
        if let img = cache[name] { return img }
        let img: NSImage
        if let src = load(name) {
            // Union of the content boxes of all five icons, in pixels from the
            // top-left, plus a few pixels of margin (scripts: see commit msg).
            let px = src.representations.first.map { CGFloat($0.pixelsHigh) } ?? 366
            let scale = src.size.height / px
            let crop = NSRect(x: 54 * scale, y: (px - 302) * scale, width: 260 * scale, height: 218 * scale)
            let height: CGFloat = 14
            img = NSImage(size: NSSize(width: (height * 260 / 218).rounded(), height: height), flipped: false) { rect in
                src.draw(in: rect, from: crop, operation: .sourceOver, fraction: 1)
                return true
            }
        } else {
            img = NSImage(systemSymbolName: "network", accessibilityDescription: "NetBird")!
        }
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
        #if DEBUG
        let dev = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Resources/\(name).png")
        return NSImage(contentsOf: dev)
        #else
        return nil
        #endif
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
