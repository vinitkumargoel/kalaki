import SwiftUI

// MARK: - Hex bridge

/// The **only** place in the app where a colour literal is written. Every other file reads
/// `Theme.*`. (ORCHESTRATION §6: "No inline hex colours/fonts outside `UI/Theme.swift`".)
extension Color {
    /// 0xRRGGBB in the sRGB space.
    init(kalkiHex hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: opacity
        )
    }
}

// MARK: - BSON type colour token

/// Presentation facts about the BSON colour buckets. The token itself is declared UI-free by the
/// service layer (`Mongo/BSONBridge/DisplaySettings.swift`); the colour and the typographic
/// treatment belong here.
extension BSONColorToken {

    /// Human label used by the design-system gallery and the schema legend.
    var label: String {
        switch self {
        case .objectId: return "objectId"
        case .string: return "string"
        case .number: return "number / decimal"
        case .date: return "date"
        case .boolean: return "boolean"
        case .null: return "null / undefined"
        case .neutral: return "document / array"
        }
    }

    /// Null and undefined render italic (PRD §3.1).
    var isItalic: Bool { self == .null }
}

// MARK: - Live, user-tunable theme inputs (SET-2)

/// Accent choices offered by Settings ▸ Appearance (SET-2): evergreen default plus five
/// alternates. Everything in the app themes off `Theme.accent`, so switching is instant.
enum AccentOption: String, CaseIterable, Identifiable, Sendable {
    case evergreen
    case ocean
    case indigo
    case plum
    case ember
    case graphite

    var id: String { rawValue }

    var label: String {
        switch self {
        case .evergreen: return "Evergreen"
        case .ocean: return "Ocean"
        case .indigo: return "Indigo"
        case .plum: return "Plum"
        case .ember: return "Ember"
        case .graphite: return "Graphite"
        }
    }

    var base: Color {
        switch self {
        case .evergreen: return Color(kalkiHex: 0x0E6B4E)
        case .ocean: return Color(kalkiHex: 0x0B6272)
        case .indigo: return Color(kalkiHex: 0x2F4E9E)
        case .plum: return Color(kalkiHex: 0x6D3F7A)
        case .ember: return Color(kalkiHex: 0xA8541B)
        case .graphite: return Color(kalkiHex: 0x4A4A4F)
        }
    }

    var dark: Color {
        switch self {
        case .evergreen: return Color(kalkiHex: 0x0A523C)
        case .ocean: return Color(kalkiHex: 0x084B57)
        case .indigo: return Color(kalkiHex: 0x233C7B)
        case .plum: return Color(kalkiHex: 0x54305E)
        case .ember: return Color(kalkiHex: 0x853F12)
        case .graphite: return Color(kalkiHex: 0x343438)
        }
    }
}

/// Row density (SET-2). Values are the PRD's 24 / 28 / 32 pt.
enum RowDensity: String, CaseIterable, Identifiable, Sendable {
    case compact, standard, relaxed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .compact: return "Compact"
        case .standard: return "Default"
        case .relaxed: return "Relaxed"
        }
    }

    var rowHeight: CGFloat {
        switch self {
        case .compact: return 24
        case .standard: return 28
        case .relaxed: return 32
        }
    }

    /// Line height in the JSON document view. Tighter than ``rowHeight`` because a JSON line is
    /// read as part of a block of text, not clicked as a row: the leading only has to keep
    /// descenders clear, and every point spent on it is a line of the document you cannot see.
    var jsonLineHeight: CGFloat {
        switch self {
        case .compact: return 17
        case .standard: return 19
        case .relaxed: return 22
        }
    }

    /// Indent per nesting level in the JSON and tree views.
    var indentStep: CGFloat {
        switch self {
        case .compact: return 10
        case .standard: return 12
        case .relaxed: return 14
        }
    }
}

/// UI text scale (SET-2 "UI text size S/M/L").
enum UITextSize: String, CaseIterable, Identifiable, Sendable {
    case small, medium, large

    var id: String { rawValue }

    var label: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        }
    }

    var scale: CGFloat {
        switch self {
        case .small: return 0.92
        case .medium: return 1.0
        case .large: return 1.12
        }
    }
}

/// Mutable theme inputs, owned by Settings (T02 `SettingsStore` / T26 UI) and read by `Theme`.
///
/// Kept as a tiny main-actor box rather than an `ObservableObject` so `Theme` — which is used
/// from every view body — never needs an environment injection. Views that must repaint on a
/// settings change observe `SettingsStore`; the token values themselves are read through here.
@MainActor
enum ThemeSettings {
    /// SET-2 accent colour. Default evergreen, per PRD §3.1.
    static var accent: AccentOption = .evergreen

    /// SET-2 data font family. `nil` = system monospaced (SF Mono).
    static var dataFontName: String?

    /// SET-2 data font size (11–14). Default 12, matching PRD §3.1 ("12px mono data") and
    /// `SettingsStore.Defaults.dataFontSize`.
    static var dataFontSize: CGFloat = 12

    /// SET-2 row density.
    static var rowDensity: RowDensity = .standard

    /// SET-2 UI text size.
    static var textSize: UITextSize = .medium

    /// Restores the shipped defaults (SET-8 "Reset All Settings", and test isolation).
    static func resetToDefaults() {
        accent = .evergreen
        dataFontName = nil
        dataFontSize = 12
        rowDensity = .standard
        textSize = .medium
    }
}

// MARK: - Theme

/// Every design token from PRD §3.1, and nothing else.
///
/// Static `let`s are fixed tokens; static computed vars are the ones Settings can retune live
/// (accent, data font, row height, UI text scale).
enum Theme {

    // MARK: Accent (evergreen)

    /// The shipped brand accent. `accent` may differ if the user picked an alternate (SET-2).
    static let evergreen = Color(kalkiHex: 0x0E6B4E)
    /// Hover / pressed evergreen.
    static let evergreenDark = Color(kalkiHex: 0x0A523C)

    // The three tones of the brand mark (`BrandMark`). Each is opaque here; the per-layer
    // opacities that separate the plinth's top face from its body and band live next to the
    // geometry, in `BrandMark.layers`, so one table describes the whole stack.

    /// Mint of the datastore plinth the horse stands on. Brand mark only.
    static let brandPlinth = Color(kalkiHex: 0x7FD8B4)
    /// The horse itself — Kalki's white mount.
    static let brandHorse = Color(kalkiHex: 0xFFFFFF)
    /// Contact shadow under the hooves, so the horse stands on the plinth rather than floating.
    static let brandMarkShadow = Color(kalkiHex: 0x000000)

    /// Live accent — reads Settings, falls back to evergreen.
    @MainActor static var accent: Color { ThemeSettings.accent.base }
    /// Live accent, darker (hover / pressed / selected label).
    @MainActor static var accentDark: Color { ThemeSettings.accent.dark }
    /// Selection tint, `rgba(accent, .12)`.
    @MainActor static var accentTint: Color { ThemeSettings.accent.base.opacity(0.12) }
    /// Selected data-row tint, `.09`.
    @MainActor static var accentRowTint: Color { ThemeSettings.accent.base.opacity(0.09) }
    /// Selected data-row border, `.22`.
    @MainActor static var accentRowBorder: Color { ThemeSettings.accent.base.opacity(0.22) }

    // MARK: Text

    static let textPrimary = Color(kalkiHex: 0x1D1D1F)
    /// Second-level body text (`#3A3A3C`) — table cells, form labels' values.
    static let textPrimarySoft = Color(kalkiHex: 0x3A3A3C)
    static let textSecondary = Color(kalkiHex: 0x6E6E73)
    /// Softer secondary (`#8E8E93`) — mono URIs, muted numerics.
    static let textSecondarySoft = Color(kalkiHex: 0x8E8E93)
    static let textTertiary = Color(kalkiHex: 0x98989D)
    /// Inline shortcut hints (PRD §3.1 "mono 10px #A5A5AA").
    static let shortcutHint = Color(kalkiHex: 0xA5A5AA)
    /// Column type hints in table headers.
    static let textQuaternary = Color(kalkiHex: 0xB3B3B8)

    // MARK: Surfaces

    static let contentBackground = Color(kalkiHex: 0xFFFFFF)
    /// Filler below the last data row.
    static let contentBackgroundAlt = Color(kalkiHex: 0xFDFDFC)
    static let sidebarBackground = Color(kalkiHex: 0xEDECEA)
    /// Secondary rail inside sheets/managers.
    static let railBackground = Color(kalkiHex: 0xF4F3F1)
    static let toolbarBackground = Color(kalkiHex: 0xF7F6F5)
    static let tabStripBackground = Color(kalkiHex: 0xF1F0EE)
    static let tableHeaderBackground = Color(kalkiHex: 0xFAFAF8)
    /// Sheet body background (2d).
    static let sheetBackground = Color(kalkiHex: 0xF6F5F3)
    /// Sheet footer / dialog action bar.
    static let sheetFooterBackground = Color(kalkiHex: 0xECEAE7)
    /// Sidebar search field fill.
    static let sidebarFieldBackground = Color(kalkiHex: 0xE2E0DD)
    /// Segmented-control track.
    static let segmentedBackground = Color(kalkiHex: 0xE9E8E6)
    /// `{…}` / `[n]` chips in table cells.
    static let chipBackground = Color(kalkiHex: 0xF1F0EE)
    /// Backdrop behind a sheet.
    static let sheetScrim = Color(kalkiHex: 0xDCDAD6)
    /// Dimmed backdrop behind the command palette card — design 1c `rgba(24,24,22,.22)`.
    static let paletteScrim = Color(kalkiHex: 0x181816, opacity: 0.22)
    /// Command-palette card surface — design 1c `#FBFAF9`.
    static let paletteCardBackground = Color(kalkiHex: 0xFBFAF9)

    // MARK: Borders

    static let borderStrong = Color(kalkiHex: 0xDEDCD8)
    /// Strong border, warm variant used on toolbars/tab strips.
    static let borderStrongWarm = Color(kalkiHex: 0xE0DED9)
    static let borderMid = Color(kalkiHex: 0xE6E4E1)
    static let borderHairline = Color(kalkiHex: 0xF2F1EF)
    /// Hairline, warm variant used between stacked panels.
    static let borderHairlineWarm = Color(kalkiHex: 0xECEAE7)
    static let inputBorder = Color(kalkiHex: 0xD8D6D2)

    // MARK: Document views (VIEW-3)

    /// Indent guide in the JSON and tree views. Lighter than ``borderHairline`` on purpose: at
    /// depth these stack up — a 14-level document draws 14 of them — and a guide that competes
    /// with the text it is meant to organise makes the view harder to read, not easier.
    static let documentIndentGuide = Color(kalkiHex: 0xE9E7E4)

    /// Background behind the JSON line-number gutter.
    static let jsonGutterBackground = Color(kalkiHex: 0xFAF9F7)

    /// Alternate row tint in the tree view, so the eye can track a wide row from key to value.
    static let treeRowStripe = Color(kalkiHex: 0xFBFAF8)

    // MARK: Query assistance (QRY-5)

    /// Completion panel surface. Same family as the command-palette card, since both are floating
    /// overlays above the workspace rather than part of it.
    static let completionBackground = Color(kalkiHex: 0xFBFAF9)
    /// Section-header strip inside the panel.
    static let completionSectionBackground = Color(kalkiHex: 0xF2F1EE)
    /// The summary line under the list, which explains the highlighted row.
    static let completionSummaryBackground = Color(kalkiHex: 0xF6F5F2)
    /// `idx 1` badge on a field an index covers.
    static let indexBadgeBackground = Color(kalkiHex: 0xE2EFE9)
    static let indexBadgeText = Color(kalkiHex: 0x0E6B4E)

    // MARK: Environment badges

    static let envProdBackground = Color(kalkiHex: 0x9A3412)
    static let envProdText = Color(kalkiHex: 0xFFFFFF)
    static let envStagingBackground = Color(kalkiHex: 0xFFF3D6)
    static let envStagingText = Color(kalkiHex: 0x8A6116)
    static let envStagingBorder = Color(kalkiHex: 0xE8D5A0)
    static let envDevBackground = Color(kalkiHex: 0xE4E7EC)
    static let envDevText = Color(kalkiHex: 0x55606E)

    // MARK: Status dots

    static let statusConnected = Color(kalkiHex: 0x28C840)
    static let statusIdle = Color(kalkiHex: 0xC9C7C3)
    static let statusActivity = Color(kalkiHex: 0xFEBC2E)

    // MARK: Success tone

    static let successText = Color(kalkiHex: 0x17603F)
    static let successBackground = Color(kalkiHex: 0xE8F2EC)
    static let successBorder = Color(kalkiHex: 0xBCD8C9)

    // MARK: Warning tone (amber)

    static let warningText = Color(kalkiHex: 0x8A6116)
    static let warningBackground = Color(kalkiHex: 0xFFF3D6)
    static let warningBorder = Color(kalkiHex: 0xE8D5A0)
    /// Amber accent dot — warning toasts, reconnect banner, stale-stats notes.
    static let warningDot = Color(kalkiHex: 0xFEBC2E)

    // MARK: Error tone (burnt orange — never red)

    static let errorText = Color(kalkiHex: 0x8A3D10)
    static let errorBackground = Color(kalkiHex: 0xFAF0E8)
    static let errorBorder = Color(kalkiHex: 0xECCDB2)
    /// Secondary line inside an error panel (2e).
    static let errorTextSoft = Color(kalkiHex: 0xA56A42)
    /// visual.html §5 `.field.bad`: the ground of an invalid *field*, and deliberately not
    /// ``errorBackground``. A banner is a block of error and can afford `--err-bg`; a field is
    /// something the user is still typing into, so it stays near-white and lets the border carry
    /// the message. Editable text on `--err-bg` reads as disabled.
    static let errorFieldBackground = Color(kalkiHex: 0xFFFDFB)

    // MARK: Destructive (red — destructive intent ONLY)

    static let destructive = Color(kalkiHex: 0xC92C1E)
    static let destructiveBorder = Color(kalkiHex: 0xECC8C3)
    static let destructiveText = Color(kalkiHex: 0xFFFFFF)

    // MARK: Brand panel (welcome, 2a/2b)

    static let brandGradientTop = Color(kalkiHex: 0xEEF4F1)
    static let brandGradientBottom = Color(kalkiHex: 0xE2ECE7)
    static let brandBorder = Color(kalkiHex: 0xDBE4DF)
    static let brandSubtitle = Color(kalkiHex: 0x5F7269)
    static let brandFootnote = Color(kalkiHex: 0x8BA095)

    // MARK: BSON type colours

    static let bsonObjectID = Color(kalkiHex: 0x6D4FC4)
    static let bsonString = Color(kalkiHex: 0x9A4D0E)
    static let bsonNumber = Color(kalkiHex: 0x1A5FB4)
    static let bsonDate = Color(kalkiHex: 0x0D7377)
    static let bsonBoolean = Color(kalkiHex: 0xB0508A)
    static let bsonNull = Color(kalkiHex: 0x98989D)

    /// The one mapping from a BSON colour token to a paintable colour.
    static func color(for token: BSONColorToken) -> Color {
        switch token {
        case .objectId: return bsonObjectID
        case .string: return bsonString
        case .number: return bsonNumber
        case .date: return bsonDate
        case .boolean: return bsonBoolean
        case .null: return bsonNull
        case .neutral: return textSecondarySoft
        }
    }

    // MARK: Connection colour tags

    /// The one mapping from a profile's colour tag (model data, screen 2c) to a paintable
    /// colour. Views call this rather than reaching for `Color(kalkiHex:)` themselves.
    static func color(for tag: ConnectionColorTag) -> Color {
        Color(kalkiHex: tag.hexValue)
    }

    // MARK: - Fonts

    /// System (SF) face for UI chrome, scaled by the SET-2 UI text size.
    @MainActor static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size * ThemeSettings.textSize.scale, weight: weight)
    }

    /// Fixed-scale system face — for snapshot-stable chrome that must not resize.
    static func uiFixed(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    /// Monospaced face (SF Mono) for every data value, URI, count and shortcut hint.
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    /// The user's chosen data font (SET-2): custom family if set, otherwise SF Mono.
    @MainActor static func dataFont(_ weight: Font.Weight = .regular) -> Font {
        if let name = ThemeSettings.dataFontName, !name.isEmpty {
            return .custom(name, fixedSize: ThemeSettings.dataFontSize)
        }
        return mono(ThemeSettings.dataFontSize, weight)
    }

    // Semantic UI fonts (sizes taken from the design markup).
    @MainActor static var sectionLabel: Font { ui(9.5, .semibold) }
    @MainActor static var badge: Font { ui(9, .semibold) }
    @MainActor static var badgeSmall: Font { ui(8.5, .semibold) }
    @MainActor static var caption: Font { ui(10.5) }
    @MainActor static var footnote: Font { ui(11) }
    @MainActor static var control: Font { ui(11.5) }
    @MainActor static var controlStrong: Font { ui(11.5, .semibold) }
    @MainActor static var body: Font { ui(12) }
    @MainActor static var bodyStrong: Font { ui(12, .semibold) }
    @MainActor static var title: Font { ui(13, .semibold) }
    @MainActor static var sheetTitle: Font { ui(13.5, .bold) }
    @MainActor static var heading: Font { ui(14, .semibold) }
    @MainActor static var brandTitle: Font { ui(21, .bold) }

    // Semantic mono fonts.
    /// Inline shortcut hints — mono 10 (PRD §3.1).
    static let keyHintFont = mono(10)
    static let monoTiny = mono(9.5)
    static let monoSmall = mono(10.5)
    static let monoData = mono(11.5)
    static let monoField = mono(12)

    // MARK: - Metrics

    /// Sidebar width, 232 pt (NAV-1).
    static let sidebarWidth: CGFloat = 232
    /// Traffic-light header inside the hidden-title-bar sidebar.
    static let sidebarHeaderHeight: CGFloat = 48
    /// Toolbar row (SHELL-1).
    static let toolbarHeight: CGFloat = 48
    /// Tab strip (SHELL-1).
    static let tabStripHeight: CGFloat = 34
    /// Status bar (SHELL-1).
    static let statusBarHeight: CGFloat = 26
    /// Data row, 28 pt (PRD §3.1 density). Use `rowHeight` for the density-aware value.
    static let dataRowHeight: CGFloat = 28
    /// Table / list header row.
    static let headerRowHeight: CGFloat = 26
    /// Sidebar tree row, 24 pt.
    static let sidebarRowHeight: CGFloat = 24
    /// Sidebar section (connection) row.
    static let sidebarGroupRowHeight: CGFloat = 26
    /// Database-overview row (2f).
    static let overviewRowHeight: CGFloat = 32
    /// Staleness strip under an overview header (2f, DBOV-2).
    static let stalenessRowHeight: CGFloat = 24

    /// Density-aware data-row height (SET-2).
    @MainActor static var rowHeight: CGFloat { ThemeSettings.rowDensity.rowHeight }

    // MARK: Document views (VIEW-3)

    /// Density-aware line height in the JSON document view.
    @MainActor static var jsonLineHeight: CGFloat { ThemeSettings.rowDensity.jsonLineHeight }

    /// Density-aware indent per nesting level, shared by the JSON and tree views so a document
    /// keeps the same shape when you switch between them.
    @MainActor static var documentIndentStep: CGFloat { ThemeSettings.rowDensity.indentStep }

    /// Line-number gutter in the JSON view. Wide enough for four digits — past that the number
    /// truncates rather than shoving the document sideways, since a 10 000-line document is
    /// already being read by scrolling, not by line number.
    static let jsonGutterWidth: CGFloat = 34

    /// Fold-chevron column between the gutter and the text.
    static let jsonFoldColumnWidth: CGFloat = 12

    /// Width of the tree view's key column — indent guides, chevron and field name. Values begin
    /// at its trailing edge, so a column of them reads straight down the page instead of chasing
    /// a ragged edge. A key deeper than this truncates rather than pushing the value column out
    /// of alignment: alignment is the whole point, and the full path is in the row's tooltip and
    /// its accessibility label either way.
    static let treeKeyColumnWidth: CGFloat = 300

    /// Width of the tree view's value lane. Bounded rather than greedy so the type badge stays
    /// beside the value it describes instead of drifting to the far edge of a maximised window.
    static let treeValueColumnWidth: CGFloat = 460

    /// Type-badge column at the trailing edge of a tree row.
    static let treeTypeColumnWidth: CGFloat = 44

    // Completion panel (QRY-5).

    /// Wide enough for a long dotted field path plus its type summary and index badge, narrow
    /// enough not to cover the query it is helping you write.
    static let completionPanelWidth: CGFloat = 380
    static let completionRowHeight: CGFloat = 22
    /// Rows visible before the list scrolls. Past this the panel stops being a hint and starts
    /// being a directory of the collection.
    static let completionVisibleRows: Int = 9
    /// Tag column (`op`, `fld`, `fn`) at the leading edge of a row.
    static let completionTagWidth: CGFloat = 24
    /// Gap between the caret and the top of the panel.
    static let completionCaretGap: CGFloat = 4

    // MARK: - Icon sizes (visual.html §6)

    // §6 maps a glyph size to the place it is used, not to a role in the abstract. These are those
    // places. A view picks the token for *where it is*, and the stroke weight follows from
    // `Icon.strokeWidth(atSize:)`, so one weight survives across the whole library.

    /// 12 pt — inside a 24 pt table row: the gutter, type chips, the kill button.
    static let iconRow: CGFloat = 12
    /// 13 pt — sidebar rows, module tabs, menus, the palette, the settings rail.
    static let iconChrome: CGFloat = 13
    /// 16 pt — toolbar buttons, banners, section headers inside a card.
    static let iconToolbar: CGFloat = 16
    /// 20 pt — the welcome window, and the connection kind on a card.
    static let iconFeature: CGFloat = 20
    /// 24 pt — the empty-state glyph, at quaternary tone, and only there.
    static let iconEmpty: CGFloat = 24
    /// Dashed medallion the empty-state glyph sits inside.
    static let emptyStateMedallion: CGFloat = 52

    /// §6: "A 12 px icon still gets a 24 × 24 hit area." Icon-only controls size their tappable
    /// box to this regardless of the glyph inside it.
    static let iconHitTarget: CGFloat = 24

    // Radii (PRD §3.1).
    static let radiusButton: CGFloat = 6
    static let radiusField: CGFloat = 6
    static let radiusCard: CGFloat = 8
    static let radiusRow: CGFloat = 8
    static let radiusSheet: CGFloat = 11
    static let radiusPalette: CGFloat = 12
    static let radiusBadge: CGFloat = 4
    static let radiusBadgeSmall: CGFloat = 3
    static let radiusChip: CGFloat = 4
    static let radiusBrandMark: CGFloat = 13

    // MARK: - Spacing scale (visual.html §2.1)

    // One 8pt-derived scale, eight steps. The nine ad-hoc steps it replaces sat between 2 and 20,
    // which gave every developer a different plausible answer for the same gap and no answer at
    // all for anything larger than 20 — so hierarchy above "a bit of padding" could not be
    // expressed. This scale is coarse enough that there is usually one obvious choice, and it
    // reaches to 64 so a hero composition and a form row are visibly different orders of space.
    //
    // Views do not use these directly. They ask for the *role* — `gutter`, `padCard`, `gapRow` —
    // and the role resolves to a step here, in one place. That indirection is what keeps the
    // padding consistent across screens, and what makes a density setting or a dark theme a
    // one-file edit rather than a sweep of 900 call sites.

    /// 4 pt — icon ↔ its label, label ↔ its own field. The smallest gap that still reads as a gap.
    static let step1: CGFloat = 4
    /// 8 pt — adjacent controls inside one row.
    static let step2: CGFloat = 8
    /// 12 pt — form rows, and the gutter inside dense chrome.
    static let step3: CGFloat = 12
    /// 16 pt — the window gutter, and padding inside a card.
    static let step4: CGFloat = 16
    /// 24 pt — sheet padding, and the gap between two cards.
    static let step5: CGFloat = 24
    /// 32 pt — between labelled form sections.
    static let step6: CGFloat = 32
    /// 48 pt — breathing room around an empty state.
    static let step7: CGFloat = 48
    /// 64 pt — hero and welcome composition.
    static let step8: CGFloat = 64

    /// 2 pt — **badge and chip internals only.** Off the scale on purpose: it survives because a
    /// 9 pt uppercase badge needs a hairline of vertical padding and nothing on the scale is that
    /// small. It is never a gap between two things the user can point at.
    static let stepMicro: CGFloat = 2
    /// 6 pt — **badge and chip internals only.** The horizontal companion to ``stepMicro``: the
    /// inset inside an env badge or a `{…}` chip. For a *gap* rather than an inset, reach for
    /// ``gapInline`` (8) or, inside a dense repeating row, ``gapTight`` — never this.
    static let stepChip: CGFloat = 6

    // MARK: Semantic spacing (visual.html §2.2)

    // Each token below encodes exactly one rule. The doc comment *is* the rule — if a view needs
    // a value the rules do not cover, the rules are wrong and this file changes, rather than the
    // view improvising a number.

    /// Content ↔ window edge, everywhere, no exceptions. The toolbar, the table, the status bar
    /// and the overview all inset by this, and therefore share one left edge down the window.
    /// A screen that picks its own edge inset is the defect this token exists to prevent.
    static let gutter: CGFloat = step4

    /// The same content ↔ edge rule inside dense chrome: sidebar rows and the tab strip. Tighter
    /// than ``gutter`` because these bands are narrow and repeat vertically, so 16 pt would eat
    /// the row rather than frame it. Dense chrome is the *only* exemption from ``gutter``.
    static let gutterTight: CGFloat = step3

    /// Sheet body inset, all four sides. A sheet is a document, not a strip of chrome: it gets
    /// more air than the window gutter so the content reads as lifted off the workspace.
    static let padSheet: CGFloat = step5

    /// Inside any bordered card. Matches ``gutter`` so a card sitting at the window edge lines its
    /// content up with the un-carded content above and below it.
    static let padCard: CGFloat = step4

    /// Between labelled form sections. Large enough that the section label reads as belonging to
    /// the rows *below* it rather than floating between two groups.
    static let gapSection: CGFloat = step6

    /// Between form rows. One value for every row gap in a form — the measured 74/80/64/66/48/86
    /// sequence in the edit sheet was the absence of this token, not a series of decisions.
    static let gapRow: CGFloat = step3

    /// Between neighbouring controls in a row — button ↔ button, field ↔ its trailing menu.
    static let gapInline: CGFloat = step2

    /// The same neighbour ↔ neighbour rule inside a dense repeating row: a connection row's dot,
    /// name and badges; a live-tail event's operation pill and namespace. Tighter than
    /// ``gapInline`` for the same reason ``gutterTight`` is tighter than ``gutter`` — these rows
    /// repeat vertically, so 8 pt between every element makes the row read as scattered parts
    /// rather than one line. Off the scale at 6 pt, like the chip tokens it sits beside: the
    /// alternative was rows that shipped at 6 pt anyway, spelled ``stepChip``, which said the
    /// element was a badge when it was a gap.
    static let gapTight: CGFloat = stepChip

    /// A label and the field it names. Deliberately the smallest step: the pair has to read as one
    /// object, so the gap inside it must be clearly tighter than ``gapRow`` between pairs.
    static let gapLabel: CGFloat = step1

    /// Maximum width of a form field. Fields never stretch to fill the sheet — a 1250 pt-wide
    /// text field is unreadable and leaves a dead area beside it either way. The label+field pair
    /// is what centres in the available width; the field itself stops here.
    static let measureForm: CGFloat = 520

    /// Fixed width of a form's label column, **left**-aligned. Fixed so labels of different lengths
    /// still start their fields at one x; left-aligned because that gives a straight leading edge,
    /// where right-alignment gives the ragged one the sheets show today.
    static let labelColumn: CGFloat = 132

    /// Hairline thickness.
    static let hairline: CGFloat = 1

    /// visual.html §9 `.modtabs`: the module band under the toolbar.
    static let moduleBandHeight: CGFloat = 30

    /// The band's active-module rule. Two points, not a hairline — it is the answer to "which of
    /// these seven am I in", read at a glance from across the window.
    static let moduleBandRule: CGFloat = 2

    /// visual.html §13: the grid's focused cell wears a 2 pt accent inset. Thicker than a hairline
    /// because it is the keyboard cursor for the whole grid — at 1 pt it is indistinguishable from
    /// the column rules it sits between.
    static let cellFocusBorder: CGFloat = 2

    /// visual.html §5 `.field.focus`: `box-shadow: 0 0 0 3px var(--accent-tint)`. The halo is drawn
    /// wholly outside the control, so taking focus never changes a field's size.
    static let focusHalo: CGFloat = 3

    // MARK: Deprecated raw steps

    // The nine original steps, kept working at their **exact current values** so the ~900 call
    // sites across `Features/` still compile and still lay out identically until each one is
    // migrated deliberately. Re-pointing them at the nearest new step here would silently move
    // every screen in the app at once, which is the opposite of a controlled migration — so the
    // replacement is named in each message and applied at the call site, not here.
    //
    // The `@available` attribute is compiled in only under `-DKALKI_STRICT_SPACING`, because
    // `swift build -c release` must stay warning-clean (README) and switching it on unconditionally
    // would emit a warning for all ~900 sites today. To work through the migration list:
    //
    //     swift build -Xswiftc -DKALKI_STRICT_SPACING 2>&1 | grep deprecated
    //
    // Once `Features/` is migrated, delete the `#if` guards, then delete these declarations.

    #if KALKI_STRICT_SPACING
    @available(*, deprecated, message: "Badge/chip internals only — use Theme.stepMicro.")
    #endif
    static let spacing2: CGFloat = 2

    #if KALKI_STRICT_SPACING
    @available(*, deprecated, message: "Use Theme.gapLabel (label ↔ field), else Theme.step1.")
    #endif
    static let spacing4: CGFloat = 4

    #if KALKI_STRICT_SPACING
    @available(*, deprecated, message: "Chip internals: Theme.stepChip. Dense-row gap: Theme.gapTight. Else: Theme.gapInline (8).")
    #endif
    static let spacing6: CGFloat = 6

    #if KALKI_STRICT_SPACING
    @available(*, deprecated, message: "Use Theme.gapInline (adjacent controls), else Theme.step2.")
    #endif
    static let spacing8: CGFloat = 8

    #if KALKI_STRICT_SPACING
    @available(*, deprecated, message: "Off the scale — use Theme.gapInline (8) or Theme.gutterTight (12).")
    #endif
    static let spacing10: CGFloat = 10

    #if KALKI_STRICT_SPACING
    @available(*, deprecated, message: "Use Theme.gutterTight (dense chrome) or Theme.gapRow (form rows), else Theme.step3.")
    #endif
    static let spacing12: CGFloat = 12

    #if KALKI_STRICT_SPACING
    @available(*, deprecated, message: "Off the scale — use Theme.gutter (16).")
    #endif
    static let spacing14: CGFloat = 14

    #if KALKI_STRICT_SPACING
    @available(*, deprecated, message: "Use Theme.gutter (window edge) or Theme.padCard (inside a card), else Theme.step4.")
    #endif
    static let spacing16: CGFloat = 16

    #if KALKI_STRICT_SPACING
    @available(*, deprecated, message: "Off the scale — use Theme.padSheet (24) or Theme.gutter (16).")
    #endif
    static let spacing20: CGFloat = 20

    // Component sizes.
    static let toastWidth: CGFloat = 330
    static let toastMaxVisible: Int = 3
    static let toastAutoDismissSeconds: TimeInterval = 4
    static let confirmWidth: CGFloat = 430
    /// STATE-4: PROD confirmations enable their button only after this beat.
    static let prodConfirmDelaySeconds: TimeInterval = 1.5
    static let statusDotSize: CGFloat = 8
    static let statusDotSizeLarge: CGFloat = 9
    static let statusDotSizeSmall: CGFloat = 7
    static let brandMarkSize: CGFloat = 52

    // Window geometry.
    /// visual.html §10. Fixed: the welcome window does exactly two things and there is nothing
    /// in it that a larger frame would show more of.
    static let welcomeWidth: CGFloat = 760
    static let welcomeHeight: CGFloat = 460
    static let connectionsWidth: CGFloat = 880
    static let connectionsHeight: CGFloat = 580
    static let workspaceWidth: CGFloat = 1240
    static let workspaceHeight: CGFloat = 760
    /// visual.html §25.
    static let settingsWidth: CGFloat = 720
    static let settingsHeight: CGFloat = 520
    /// visual.html §9: "the whole product in one frame" — six bands, one gutter. Below this the
    /// sidebar has to become an overlay and the module tabs have to scroll, which the workspace
    /// already does; narrower than this and the results table has nothing left to give.
    static let minWindowWidth: CGFloat = 960
    static let minWindowHeight: CGFloat = 600
    /// Floor for the windows that are *not* the product frame — the connections manager and the
    /// gallery. §9's minimum describes the workspace, and applying it here would stop the
    /// connections manager (880 × 580) from opening at the size §11 draws it.
    static let minUtilityWidth: CGFloat = 680
    static let minUtilityHeight: CGFloat = 470

    // MARK: - Shadows

    /// Sheet drop shadow (2d).
    static let sheetShadow = (color: Color.black.opacity(0.28), radius: CGFloat(20), y: CGFloat(16))
    /// Toast / popover shadow.
    static let floatingShadow = (color: Color.black.opacity(0.16), radius: CGFloat(12), y: CGFloat(4))

    // MARK: - Motion (NFR-2)
    //
    // Deliberately absent. `Theme.motion(_:reduced:)` used to wrap whatever animation a call site
    // had already invented, which applied the Reduce Motion rule but left every duration and curve
    // a local decision — eleven animations at six durations nobody chose together. `Motion` names
    // the whole set instead (visual.html §5, §7) and `DesignAudit` keeps it that way.
}

// MARK: - Tone

/// The four message tones the app is allowed to speak in. Red is absent on purpose: it is
/// reserved exclusively for destructive intent (PRD §3.1) and lives in `ConfirmCenter`.
enum MessageTone: String, CaseIterable, Identifiable, Sendable {
    case success, warning, error, neutral

    var id: String { rawValue }

    var foreground: Color {
        switch self {
        case .success: return Theme.successText
        case .warning: return Theme.warningText
        case .error: return Theme.errorText
        case .neutral: return Theme.textSecondary
        }
    }

    var background: Color {
        switch self {
        case .success: return Theme.successBackground
        case .warning: return Theme.warningBackground
        case .error: return Theme.errorBackground
        case .neutral: return Theme.tabStripBackground
        }
    }

    var border: Color {
        switch self {
        case .success: return Theme.successBorder
        case .warning: return Theme.warningBorder
        case .error: return Theme.errorBorder
        case .neutral: return Theme.borderStrongWarm
        }
    }

    /// Glyph shown at the leading edge of banners and toasts. These are four of the five state
    /// icons — the only ones visual.html §6 allows to carry colour, which is exactly what a tone
    /// is for.
    var icon: Icon {
        switch self {
        case .success: return .checkCircle
        case .warning: return .warning
        case .error: return .error
        case .neutral: return .info
        }
    }

    var accessibilityPrefix: String {
        switch self {
        case .success: return "Success"
        case .warning: return "Warning"
        case .error: return "Error"
        case .neutral: return "Note"
        }
    }
}
