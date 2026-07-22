import AppKit
import SwiftUI

/// The app icon: the Kalki brand mark on an evergreen rounded square.
///
/// Drawn programmatically because a SwiftPM executable has no asset catalogue — this is what
/// puts a real icon in the Dock and the ⌘-Tab switcher when the app is launched with
/// `swift run Kalki`. The mark's own geometry belongs to `BrandMark`; this type only supplies the
/// plate it sits on, so the Dock icon and the on-screen brand panel cannot drift apart.
enum AppIcon {

    /// Corner radius as a fraction of the plate's side, matching the design's 13 pt radius on a
    /// 52 pt mark. macOS "squircle" icons sit near 0.22–0.25.
    static let cornerRadiusRatio: CGFloat = 0.25

    /// Fraction of the canvas the plate occupies. Apple's icon grid puts a rounded-square app icon
    /// at 80.5 % of its canvas, the rest transparent margin, so Kalki lines up with its neighbours
    /// in the Dock instead of looming a head taller.
    static let plateRatio: CGFloat = 0.805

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
        let inset = rect.width * (1 - plateRatio) / 2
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

        // The mark, clipped to the plate so nothing bleeds past the rounded corners.
        NSGraphicsContext.saveGraphicsState()
        path.setClip()
        BrandMark.drawContents(in: plate)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Evergreen as an `NSColor`, bridged from the one place the literal lives (`Theme`).
    static let plateColor = NSColor(Theme.evergreen)

    /// Installs the icon on the running application.
    @MainActor
    static func install() {
        NSApp.applicationIconImage = image()
    }

    // MARK: - Bundle icon

    /// File name → pixel size, exactly the set `iconutil` expects inside an `.iconset`.
    static let iconsetVariants: [(name: String, pixels: Int)] = [
        ("icon_16x16", 16), ("icon_16x16@2x", 32),
        ("icon_32x32", 32), ("icon_32x32@2x", 64),
        ("icon_128x128", 128), ("icon_128x128@2x", 256),
        ("icon_256x256", 256), ("icon_256x256@2x", 512),
        ("icon_512x512", 512), ("icon_512x512@2x", 1024),
    ]

    /// Renders the icon at an exact pixel size and returns PNG bytes.
    ///
    /// Goes through `NSBitmapImageRep` rather than `image(side:).tiffRepresentation` because the
    /// `.iconset` contract is about *pixels*, not points — on a Retina machine the point-based path
    /// silently doubles every file and `iconutil` rejects the set.
    static func pngData(pixels: Int) -> Data? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        draw(in: NSRect(x: 0, y: 0, width: CGFloat(pixels), height: CGFloat(pixels)))
        NSGraphicsContext.restoreGraphicsState()

        return rep.representation(using: .png, properties: [:])
    }

    /// Errors from ``writeIconset(to:)`` — reported rather than swallowed so `bundle.sh` fails the
    /// build instead of shipping an app with no icon.
    enum IconsetError: LocalizedError {
        case renderFailed(name: String)

        var errorDescription: String? {
            switch self {
            case .renderFailed(let name): return "could not render \(name).png"
            }
        }
    }

    /// Writes a complete `.iconset` directory at `url`, ready for
    /// `iconutil --convert icns`. Creates the directory if it is missing.
    static func writeIconset(to url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for variant in iconsetVariants {
            guard let png = pngData(pixels: variant.pixels) else {
                throw IconsetError.renderFailed(name: variant.name)
            }
            try png.write(to: url.appendingPathComponent("\(variant.name).png"))
        }
    }
}
