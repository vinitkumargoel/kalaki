import SwiftUI

/// Design tokens and metrics that exist only in the ⌘K overlay (design 1c).
///
/// Every colour is a `Theme` token — the two the palette needed (`paletteScrim`,
/// `paletteCardBackground`) were folded into `UI/Theme.swift` by the wave integrator, so no
/// colour literal lives outside Theme.
///
/// Values are taken verbatim from `design/Workspace Explorations.dc.html`, screen `#1c`:
/// ```html
/// <div style="…background:rgba(24,24,22,.22)…padding-top:110px">
///   <div style="width:560px;background:#fbfaf9;border-radius:12px;
///               box-shadow:0 18px 50px rgba(0,0,0,.3);border:1px solid rgba(0,0,0,.1)">
/// ```
enum PaletteTheme {

    // MARK: Colours

    /// Dimmed backdrop behind the card — `rgba(24,24,22,.22)`.
    static let scrim = Theme.paletteScrim

    /// Card surface — `#FBFAF9`.
    static let cardBackground = Theme.paletteCardBackground

    /// Card hairline — `rgba(0,0,0,.1)`.
    static let cardBorder = Color.black.opacity(0.1)

    /// Card drop shadow — `0 18px 50px rgba(0,0,0,.3)`.
    static let cardShadow = (color: Color.black.opacity(0.3), radius: CGFloat(25), y: CGFloat(9))

    // MARK: Metrics

    /// Card width, 560 pt.
    static let cardWidth: CGFloat = 560
    /// Distance from the top of the window to the top of the card, 110 pt.
    static let cardTopInset: CGFloat = 110
    /// Tallest the results list may grow before it scrolls.
    static let resultsMaxHeight: CGFloat = 400

    /// Search row padding — `padding:12px 16px`.
    static let searchPaddingH: CGFloat = 16
    static let searchPaddingV: CGFloat = 12
    /// Search field text size — `font-size:14px`.
    static let searchFontSize: CGFloat = 14

    /// Result list padding — `padding:6px 6px 4px`.
    static let listPaddingH: CGFloat = 6
    static let listPaddingTop: CGFloat = 6
    static let listPaddingBottom: CGFloat = 4

    /// Row padding — `padding:7px 12px`.
    static let rowPaddingH: CGFloat = 12
    static let rowPaddingV: CGFloat = 7
    /// Row corner radius — `border-radius:7px`.
    static let rowRadius: CGFloat = 7
    /// Row label size — `font-size:12.5px`.
    static let rowFontSize: CGFloat = 12.5

    /// Section header padding — `padding:4px 12px` (first) / `8px 12px 4px` (subsequent).
    static let sectionHeaderTopFirst: CGFloat = 4
    static let sectionHeaderTop: CGFloat = 8
    static let sectionHeaderBottom: CGFloat = 4

    /// Footer hint bar — `padding:7px 16px`, `gap:14px`, `font-size:10.5px`.
    static let footerPaddingH: CGFloat = 16
    static let footerPaddingV: CGFloat = 7
    static let footerGap: CGFloat = 14

    /// Cap per section (task T27: "cap 6 per section").
    static let sectionLimit = 6
}
