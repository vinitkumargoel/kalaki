import AppKit
import CoreGraphics
import SwiftUI

/// The Kalki brand mark: the avatar's white horse standing on a datastore plinth.
///
/// The geometry lives here once, in a 512 × 512 design space with y increasing downward (the space
/// it was drawn in). Everything that shows the mark — the Dock icon, the welcome window's brand
/// panel, the About pane and the `.app` bundle's `AppIcon.icns` — renders *these* paths. Before
/// this file existed the icon was drawn twice, once in `AppIcon.swift` and once in a Swift snippet
/// inside `Scripts/bundle.sh`, and the two silently disagreed: the app showed one glyph while every
/// bundle shipped another. One definition, several renderers, no way to drift.
enum BrandMark {

    /// Side of the space the paths below are expressed in.
    static let designSide: CGFloat = 512

    // MARK: - Geometry

    /// The horse silhouette — near side, drawn as a single closed path so it stays solid when the
    /// mark shrinks to menu-bar size.
    static func horse() -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 400, y: 176))
        curve(path, 400, 167, 395, 156, 388, 147)
        line(path, 384, 136); line(path, 374, 112); line(path, 366, 135)
        curve(path, 363, 135, 360, 135, 357, 136)
        line(path, 351, 113); line(path, 343, 138)
        curve(path, 336, 146, 326, 156, 315, 168)   // poll into the crest
        curve(path, 299, 184, 288, 198, 282, 212)   // crest to withers
        curve(path, 260, 216, 234, 214, 208, 218)   // topline
        curve(path, 190, 222, 176, 230, 170, 242)   // croup
        curve(path, 154, 256, 139, 278, 133, 304)   // tail, outer edge
        curve(path, 131, 313, 140, 317, 147, 310)
        curve(path, 157, 300, 165, 284, 171, 268)   // tail, inner edge
        curve(path, 177, 256, 185, 251, 193, 253)
        curve(path, 195, 270, 192, 288, 200, 304)   // hind leg
        curve(path, 206, 316, 208, 326, 206, 336)
        line(path, 226, 336)
        curve(path, 224, 325, 218, 314, 216, 302)
        curve(path, 214, 289, 218, 277, 224, 267)
        curve(path, 242, 273, 260, 275, 278, 271)   // belly
        curve(path, 289, 269, 299, 264, 307, 256)
        curve(path, 305, 270, 303, 286, 307, 302)   // foreleg
        curve(path, 311, 316, 311, 326, 309, 336)
        line(path, 329, 336)
        curve(path, 327, 325, 323, 314, 323, 302)
        curve(path, 323, 288, 325, 272, 329, 258)
        curve(path, 335, 242, 343, 228, 351, 216)   // chest into the throat
        curve(path, 359, 204, 367, 194, 375, 188)
        curve(path, 385, 184, 394, 181, 400, 176)
        path.closeSubpath()
        return path
    }

    /// The two offside legs, held behind the body. Filled at reduced opacity so the near-side
    /// silhouette stays the shape you read.
    static func offsideLegs() -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 246, y: 262))
        curve(path, 240, 280, 236, 300, 240, 316)
        line(path, 238, 336); line(path, 258, 336); line(path, 256, 316)
        curve(path, 254, 300, 258, 280, 266, 264)
        path.closeSubpath()

        path.move(to: CGPoint(x: 300, y: 250))
        curve(path, 296, 272, 294, 296, 300, 316)
        line(path, 298, 336); line(path, 318, 336); line(path, 316, 316)
        curve(path, 312, 296, 314, 272, 320, 252)
        path.closeSubpath()
        return path
    }

    /// Top face of the plinth.
    static func plinthTop() -> CGPath {
        CGPath(ellipseIn: CGRect(x: 138, y: 292, width: 236, height: 76), transform: nil)
    }

    /// Barrel of the plinth, from the top face down to the base.
    static func plinthBody() -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 138, y: 330))
        line(path, 138, 422)
        curve(path, 138, 443, 191, 460, 256, 460)
        curve(path, 321, 460, 374, 443, 374, 422)
        line(path, 374, 330)
        curve(path, 374, 351, 321, 368, 256, 368)
        curve(path, 191, 368, 138, 351, 138, 330)
        path.closeSubpath()
        return path
    }

    /// The lower band — the detail that says "database" rather than "cylinder".
    static func plinthBand() -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 138, y: 388))
        line(path, 138, 422)
        curve(path, 138, 443, 191, 460, 256, 460)
        curve(path, 321, 460, 374, 443, 374, 422)
        line(path, 374, 388)
        curve(path, 374, 409, 321, 426, 256, 426)
        curve(path, 191, 426, 138, 409, 138, 388)
        path.closeSubpath()
        return path
    }

    /// Contact shadow under the hooves.
    static func contactShadow() -> CGPath {
        CGPath(ellipseIn: CGRect(x: 170, y: 313, width: 172, height: 34), transform: nil)
    }

    // MARK: - Placement

    /// Maps the design space onto `rect`. `flipped` is for AppKit contexts, whose origin is at the
    /// bottom left; SwiftUI and the design space both grow downward, so they pass `false`.
    static func transform(into rect: CGRect, flipped: Bool) -> CGAffineTransform {
        let scale = min(rect.width, rect.height) / designSide
        if flipped {
            return CGAffineTransform(translationX: rect.minX, y: rect.maxY)
                .scaledBy(x: scale, y: -scale)
        }
        return CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: scale, y: scale)
    }

    /// The mark's layers, back to front, each with the opacity it is filled at. The opacities live
    /// here rather than in the tokens because they are shading — what separates the plinth's lit
    /// top face from its body and its band — not three more colours.
    static let layers: [(path: () -> CGPath, tone: Tone, opacity: CGFloat)] = [
        (plinthTop, .plinth, 1.0),
        (plinthBody, .plinth, 0.62),
        (plinthBand, .plinth, 0.38),
        (contactShadow, .shadow, 0.18),
        (offsideLegs, .horse, 0.5),
        (horse, .horse, 1.0),
    ]

    /// Which token a layer is filled with. Kept abstract so both renderers resolve it themselves —
    /// AppKit needs `NSColor`, SwiftUI needs `Color`, and neither may hold the literal (Theme owns
    /// every colour in this app).
    enum Tone { case plinth, horse, shadow }

    // MARK: - AppKit rendering

    /// Draws the mark's contents into the current AppKit context, fitted to `rect`.
    /// The plate behind it is the caller's business.
    static func drawContents(in rect: CGRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        var matrix = transform(into: rect, flipped: true)

        for layer in layers {
            guard let fitted = layer.path().copy(using: &matrix) else { continue }
            context.saveGState()
            context.addPath(fitted)
            nsColor(for: layer.tone).withAlphaComponent(layer.opacity).setFill()
            context.fillPath()
            context.restoreGState()
        }
    }

    private static func nsColor(for tone: Tone) -> NSColor {
        switch tone {
        case .plinth: return NSColor(Theme.brandPlinth)
        case .horse: return NSColor(Theme.brandHorse)
        case .shadow: return NSColor(Theme.brandMarkShadow)
        }
    }

    // MARK: - Path helpers

    private static func curve(
        _ path: CGMutablePath,
        _ x1: CGFloat, _ y1: CGFloat,
        _ x2: CGFloat, _ y2: CGFloat,
        _ x: CGFloat, _ y: CGFloat
    ) {
        path.addCurve(
            to: CGPoint(x: x, y: y),
            control1: CGPoint(x: x1, y: y1),
            control2: CGPoint(x: x2, y: y2)
        )
    }

    private static func line(_ path: CGMutablePath, _ x: CGFloat, _ y: CGFloat) {
        path.addLine(to: CGPoint(x: x, y: y))
    }
}

// MARK: - SwiftUI

/// The brand mark as a view: evergreen plate, plinth, horse. Used by the welcome window's brand
/// panel and anywhere else the app shows its own identity on screen.
struct BrandMarkView: View {

    /// Side length in points.
    var side: CGFloat

    /// Plate corner radius. Defaults to the design's 13 pt on a 52 pt mark.
    var cornerRadius: CGFloat = Theme.radiusBrandMark

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Theme.evergreen)

            Canvas { context, size in
                let rect = CGRect(origin: .zero, size: size)
                var matrix = BrandMark.transform(into: rect, flipped: false)
                for layer in BrandMark.layers {
                    guard let fitted = layer.path().copy(using: &matrix) else { continue }
                    context.fill(
                        Path(fitted),
                        with: .color(color(for: layer.tone).opacity(layer.opacity))
                    )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }

    private func color(for tone: BrandMark.Tone) -> Color {
        switch tone {
        case .plinth: return Theme.brandPlinth
        case .horse: return Theme.brandHorse
        case .shadow: return Theme.brandMarkShadow
        }
    }
}
