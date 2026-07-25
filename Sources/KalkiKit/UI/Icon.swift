import CoreGraphics
import SwiftUI

// MARK: - Element

/// One drawable piece of a glyph, in the 16 × 16 design space of visual.html §6.
///
/// Circles, ellipses and rounded rectangles stay their own shapes rather than being flattened to
/// Béziers: they are exact, they read as what they are in the generated file, and a rounded
/// rectangle drawn as a rounded rectangle keeps its corners crisp at 11 pt.
struct IconElement: Equatable, Sendable {

    enum Shape: Equatable, Sendable {
        /// SVG path data, verbatim from the specification.
        case path(String)
        case circle(cx: CGFloat, cy: CGFloat, r: CGFloat)
        case ellipse(cx: CGFloat, cy: CGFloat, rx: CGFloat, ry: CGFloat)
        case rect(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, radius: CGFloat)
    }

    let shape: Shape

    /// §6: "Only dots, the play triangle and the stop square" are solid. Everything else is a
    /// stroke, which is what keeps one weight across the library.
    let filled: Bool

    /// Shading inside a glyph — the sidebar icon's filled rail is the only use in the library.
    let opacity: CGFloat

    init(_ shape: Shape, filled: Bool = false, opacity: CGFloat = 1) {
        self.shape = shape
        self.filled = filled
        self.opacity = opacity
    }

    /// The element as a `Path`, mapped from the 16 pt design space onto `rect`.
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / Icon.designSide
        let transform = CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: scale, y: scale)

        let unscaled: Path
        switch shape {
        case .path(let data):
            unscaled = SVGPath.path(from: data)
        case .circle(let cx, let cy, let r):
            unscaled = Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        case .ellipse(let cx, let cy, let rx, let ry):
            unscaled = Path(ellipseIn: CGRect(x: cx - rx, y: cy - ry,
                                              width: rx * 2, height: ry * 2))
        case .rect(let x, let y, let width, let height, let radius):
            let frame = CGRect(x: x, y: y, width: width, height: height)
            unscaled = radius > 0
                ? Path(roundedRect: frame, cornerRadius: radius, style: .continuous)
                : Path(frame)
        }
        return unscaled.applying(transform)
    }
}

// MARK: - Icon

/// The app's icon library — the sixty-three glyphs of visual.html §6, and nothing else.
///
/// An enum rather than a set of image names because §6 asks for exactly that: *"a name that does
/// not exist is a compile error rather than a blank square."* The geometry is generated from the
/// specification into `IconGeometry.swift`; this file holds the rules that govern how it is drawn.
///
/// Three of those rules are worth restating where they are enforced:
///
/// - **`currentColor` only.** `IconView` never sets a colour. It inherits the foreground style of
///   the text beside it, so a selected row's glyph tints accent and a destructive menu item's
///   tints red without either call site knowing an icon is involved.
/// - **One weight.** Stroke width falls out of ``strokeWidth(atSize:)``, not the call site, so a
///   12 pt glyph in a table row carries the same optical weight as a 24 pt one on a card.
/// - **Icons name things; labels name actions.** Nothing here can enforce that — it is a review
///   rule — but the case names are deliberately nouns wherever the glyph names a thing.
enum Icon: String, CaseIterable, Sendable, Identifiable {

    // Objects — what a thing *is*.
    case db
    case collection
    case view
    case doc
    case index
    case server
    case connection
    case connectionOff = "connection-off"
    case network

    // Modules — the tab strip inside a collection. `documents` and `indexes` reuse the object
    // glyphs (`doc`, `index`) exactly as §6's library grid shows them: one drawing, two roles.
    case aggregate
    case schema
    case validation
    case explain
    case live
    case profiler
    case monitor

    // Actions — toolbar, menus, row hovers.
    case plus
    case docPlus = "doc-plus"
    case importDocs = "import"
    case export
    case refresh
    case run
    case filter
    case search
    case columns
    case more
    case copy
    case edit
    case trash
    case close
    case chevronDown = "chevron-down"
    case chevronUp = "chevron-up"
    case chevronLeft = "chevron-left"
    case chevronRight = "chevron-right"
    case chevronUpDown = "chevron-updown"
    case minus
    case sidebar
    case external
    case code
    case drag
    case star
    case history
    case inbox

    // State — the only glyphs allowed to carry colour.
    case check
    case checkCircle = "check-circle"
    case warning
    case error
    case info
    case lock
    case shield
    case clock
    case bolt
    case eye
    case eyeOff = "eye-off"
    case mask
    case play
    case pause
    case stopCircle = "stop-circle"
    case slash

    // Settings rail.
    case sliders
    case contrast
    case keyboard
    case wrench

    var id: String { rawValue }

    /// Side of the space the geometry is expressed in (§6: "16 × 16, 1 px live area inset").
    static let designSide: CGFloat = 16

    // MARK: Optical sizes

    /// §6's optical-size table: stroke thins as the glyph grows, so perceived weight stays put.
    /// A 1.25 stroke scaled bodily to 34 pt would read as a marker pen beside 12 pt body text.
    private static let opticalSizes: [(size: CGFloat, stroke: CGFloat)] = [
        (11, 1.5), (12, 1.45), (14, 1.3), (16, 1.25), (20, 1.15), (24, 1.05), (34, 0.85),
    ]

    /// Stroke width for a glyph drawn at `size` points, interpolating between the table's rows and
    /// clamping outside them.
    static func strokeWidth(atSize size: CGFloat) -> CGFloat {
        guard let first = opticalSizes.first, let last = opticalSizes.last else { return 1.25 }
        if size <= first.size { return first.stroke }
        if size >= last.size { return last.stroke }
        for (lower, upper) in zip(opticalSizes, opticalSizes.dropFirst()) where size <= upper.size {
            let t = (size - lower.size) / (upper.size - lower.size)
            return lower.stroke + t * (upper.stroke - lower.stroke)
        }
        return last.stroke
    }

    // MARK: Labels

    /// Sentence-case name, for the tooltip §6 requires on every icon-only control and for the
    /// accessibility label when a call site does not supply a better one. Derived from the case
    /// name so a new glyph cannot ship without one.
    var defaultLabel: String {
        let words = rawValue.split(separator: "-").map(String.init)
        guard let head = words.first else { return rawValue }
        return ([head.prefix(1).uppercased() + head.dropFirst()] + words.dropFirst())
            .joined(separator: " ")
    }
}

// MARK: - Shape

/// A single element of a glyph as a SwiftUI `Shape`, so it can be stroked or filled and inherits
/// the foreground style of whatever it sits in.
private struct IconElementShape: SwiftUI.Shape {
    let element: IconElement
    func path(in rect: CGRect) -> Path { element.path(in: rect) }
}

// MARK: - View

/// A glyph from the library, drawn at `size` points in the current foreground style.
///
/// The frame is square and exactly `size`, so a row of icons aligns on its boxes; §6's 24 pt hit
/// target is the *control's* job, not the glyph's, and `Buttons.swift` provides it.
struct IconView: View {

    let icon: Icon

    /// Side in points. Defaults to the 16 pt toolbar size.
    var size: CGFloat = Theme.iconToolbar

    /// VoiceOver label. `nil` — the default — marks the glyph decorative, which is correct
    /// whenever a visible label sits beside it. Icon-only controls must pass one.
    var label: String?

    init(_ icon: Icon, size: CGFloat = Theme.iconToolbar, label: String? = nil) {
        self.icon = icon
        self.size = size
        self.label = label
    }

    var body: some View {
        ZStack {
            ForEach(Array(icon.elements.enumerated()), id: \.offset) { _, element in
                render(element)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .modifier(IconAccessibility(label: label))
    }

    @ViewBuilder
    private func render(_ element: IconElement) -> some View {
        let shape = IconElementShape(element: element)
        if element.filled {
            shape.opacity(element.opacity)
        } else {
            shape
                .stroke(style: StrokeStyle(
                    lineWidth: Icon.strokeWidth(atSize: size),
                    lineCap: .round,
                    lineJoin: .round
                ))
                .opacity(element.opacity)
        }
    }
}

/// Applies the label, or hides the glyph from VoiceOver when there is none. A modifier rather
/// than an `if` in the body so both branches keep the same view identity.
private struct IconAccessibility: ViewModifier {
    let label: String?

    func body(content: Content) -> some View {
        if let label {
            content.accessibilityLabel(label)
        } else {
            content.accessibilityHidden(true)
        }
    }
}

// MARK: - Previews

#Preview("Icon library") {
    let columns = Array(repeating: GridItem(.fixed(78), spacing: Theme.gapInline), count: 8)
    return ScrollView {
        LazyVGrid(columns: columns, spacing: Theme.gapInline) {
            ForEach(Icon.allCases) { icon in
                VStack(spacing: Theme.gapLabel) {
                    IconView(icon, size: Theme.iconFeature)
                    Text(icon.rawValue)
                        .font(Theme.monoTiny)
                        .foregroundColor(Theme.textSecondarySoft)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .frame(height: 46)
            }
        }
        .padding(Theme.padCard)
    }
    .foregroundColor(Theme.textPrimarySoft)
    .frame(width: 700, height: 520)
    .background(Theme.contentBackground)
}

#Preview("Optical sizes") {
    HStack(alignment: .bottom, spacing: Theme.gapSection) {
        ForEach([11, 12, 14, 16, 20, 24, 34] as [CGFloat], id: \.self) { size in
            VStack(spacing: Theme.gapInline) {
                IconView(.db, size: size)
                Text("\(Int(size)) / \(String(format: "%.2f", Icon.strokeWidth(atSize: size)))")
                    .font(Theme.monoTiny)
                    .foregroundColor(Theme.textSecondarySoft)
            }
        }
    }
    .foregroundColor(Theme.textPrimarySoft)
    .padding(Theme.padSheet)
    .background(Theme.contentBackground)
}
