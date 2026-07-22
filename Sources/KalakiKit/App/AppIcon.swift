import AppKit
import SwiftUI

/// The brand mark from the design (2a): a white "K" on an evergreen rounded square.
///
/// Drawn programmatically because a SwiftPM executable has no asset catalogue — this is what
/// puts a real icon in the Dock and the ⌘-Tab switcher when the app is launched with
/// `swift run Kalaki`.
enum AppIcon {

    /// Corner radius as a fraction of the side, matching the design's 13 pt radius on a 52 pt
    /// mark. macOS "squircle" icons sit near 0.22–0.25.
    static let cornerRadiusRatio: CGFloat = 0.25

    /// Renders the icon at `side` × `side` points (2× backing store).
    static func image(side: CGFloat = 512) -> NSImage {
        let size = NSSize(width: side, height: side)
        let image = NSImage(size: size, flipped: false) { rect in
            draw(in: rect)
            return true
        }
        image.isTemplate = false
        return image
    }

    /// Draws the mark into the current graphics context.
    static func draw(in rect: NSRect) {
        let inset = rect.width * 0.045
        let plate = rect.insetBy(dx: inset, dy: inset)
        let radius = plate.width * cornerRadiusRatio

        // Evergreen plate. The accent literal lives in Theme; AppKit needs an NSColor, so the
        // one conversion happens here.
        let path = NSBezierPath(roundedRect: plate, xRadius: radius, yRadius: radius)
        plateColor.setFill()
        path.fill()

        // A soft top highlight so the mark does not read as flat at Dock size.
        NSGraphicsContext.saveGraphicsState()
        path.setClip()
        NSGradient(
            colors: [NSColor.white.withAlphaComponent(0.16), NSColor.white.withAlphaComponent(0.0)]
        )?.draw(in: plate, angle: 90)
        NSGraphicsContext.restoreGraphicsState()

        // The glyph.
        let fontSize = plate.height * 0.62
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        let glyph = NSAttributedString(string: "K", attributes: attributes)
        let glyphSize = glyph.size()
        let origin = NSPoint(
            x: plate.midX - glyphSize.width / 2,
            y: plate.midY - glyphSize.height / 2
        )
        glyph.draw(at: origin)
    }

    /// Evergreen as an `NSColor`, bridged from the one place the literal lives (`Theme`).
    static let plateColor = NSColor(Theme.evergreen)

    /// Installs the icon on the running application.
    @MainActor
    static func install() {
        NSApp.applicationIconImage = image()
    }
}
