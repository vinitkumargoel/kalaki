import SwiftUI

// MARK: - Hex bridge

/// The **only** place in the app where a colour literal is written. Every other file reads
/// `Theme.*`. (ORCHESTRATION §6: "No inline hex colours/fonts outside `UI/Theme.swift`".)
extension Color {
    /// 0xRRGGBB in the sRGB space.
    init(kalakiHex hex: UInt32, opacity: Double = 1) {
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
        case .evergreen: return Color(kalakiHex: 0x0E6B4E)
        case .ocean: return Color(kalakiHex: 0x0B6272)
        case .indigo: return Color(kalakiHex: 0x2F4E9E)
        case .plum: return Color(kalakiHex: 0x6D3F7A)
        case .ember: return Color(kalakiHex: 0xA8541B)
        case .graphite: return Color(kalakiHex: 0x4A4A4F)
        }
    }

    var dark: Color {
        switch self {
        case .evergreen: return Color(kalakiHex: 0x0A523C)
        case .ocean: return Color(kalakiHex: 0x084B57)
        case .indigo: return Color(kalakiHex: 0x233C7B)
        case .plum: return Color(kalakiHex: 0x54305E)
        case .ember: return Color(kalakiHex: 0x853F12)
        case .graphite: return Color(kalakiHex: 0x343438)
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
    static let evergreen = Color(kalakiHex: 0x0E6B4E)
    /// Hover / pressed evergreen.
    static let evergreenDark = Color(kalakiHex: 0x0A523C)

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

    static let textPrimary = Color(kalakiHex: 0x1D1D1F)
    /// Second-level body text (`#3A3A3C`) — table cells, form labels' values.
    static let textPrimarySoft = Color(kalakiHex: 0x3A3A3C)
    static let textSecondary = Color(kalakiHex: 0x6E6E73)
    /// Softer secondary (`#8E8E93`) — mono URIs, muted numerics.
    static let textSecondarySoft = Color(kalakiHex: 0x8E8E93)
    static let textTertiary = Color(kalakiHex: 0x98989D)
    /// Inline shortcut hints (PRD §3.1 "mono 10px #A5A5AA").
    static let shortcutHint = Color(kalakiHex: 0xA5A5AA)
    /// Column type hints in table headers.
    static let textQuaternary = Color(kalakiHex: 0xB3B3B8)

    // MARK: Surfaces

    static let contentBackground = Color(kalakiHex: 0xFFFFFF)
    /// Filler below the last data row.
    static let contentBackgroundAlt = Color(kalakiHex: 0xFDFDFC)
    static let sidebarBackground = Color(kalakiHex: 0xEDECEA)
    /// Secondary rail inside sheets/managers.
    static let railBackground = Color(kalakiHex: 0xF4F3F1)
    static let toolbarBackground = Color(kalakiHex: 0xF7F6F5)
    static let tabStripBackground = Color(kalakiHex: 0xF1F0EE)
    static let tableHeaderBackground = Color(kalakiHex: 0xFAFAF8)
    /// Sheet body background (2d).
    static let sheetBackground = Color(kalakiHex: 0xF6F5F3)
    /// Sheet footer / dialog action bar.
    static let sheetFooterBackground = Color(kalakiHex: 0xECEAE7)
    /// Sidebar search field fill.
    static let sidebarFieldBackground = Color(kalakiHex: 0xE2E0DD)
    /// Segmented-control track.
    static let segmentedBackground = Color(kalakiHex: 0xE9E8E6)
    /// `{…}` / `[n]` chips in table cells.
    static let chipBackground = Color(kalakiHex: 0xF1F0EE)
    /// Backdrop behind a sheet.
    static let sheetScrim = Color(kalakiHex: 0xDCDAD6)
    /// Dimmed backdrop behind the command palette card — design 1c `rgba(24,24,22,.22)`.
    static let paletteScrim = Color(kalakiHex: 0x181816, opacity: 0.22)
    /// Command-palette card surface — design 1c `#FBFAF9`.
    static let paletteCardBackground = Color(kalakiHex: 0xFBFAF9)

    // MARK: Borders

    static let borderStrong = Color(kalakiHex: 0xDEDCD8)
    /// Strong border, warm variant used on toolbars/tab strips.
    static let borderStrongWarm = Color(kalakiHex: 0xE0DED9)
    static let borderMid = Color(kalakiHex: 0xE6E4E1)
    static let borderHairline = Color(kalakiHex: 0xF2F1EF)
    /// Hairline, warm variant used between stacked panels.
    static let borderHairlineWarm = Color(kalakiHex: 0xECEAE7)
    static let inputBorder = Color(kalakiHex: 0xD8D6D2)

    // MARK: Environment badges

    static let envProdBackground = Color(kalakiHex: 0x9A3412)
    static let envProdText = Color(kalakiHex: 0xFFFFFF)
    static let envStagingBackground = Color(kalakiHex: 0xFFF3D6)
    static let envStagingText = Color(kalakiHex: 0x8A6116)
    static let envStagingBorder = Color(kalakiHex: 0xE8D5A0)
    static let envDevBackground = Color(kalakiHex: 0xE4E7EC)
    static let envDevText = Color(kalakiHex: 0x55606E)

    // MARK: Status dots

    static let statusConnected = Color(kalakiHex: 0x28C840)
    static let statusIdle = Color(kalakiHex: 0xC9C7C3)
    static let statusActivity = Color(kalakiHex: 0xFEBC2E)

    // MARK: Success tone

    static let successText = Color(kalakiHex: 0x17603F)
    static let successBackground = Color(kalakiHex: 0xE8F2EC)
    static let successBorder = Color(kalakiHex: 0xBCD8C9)

    // MARK: Warning tone (amber)

    static let warningText = Color(kalakiHex: 0x8A6116)
    static let warningBackground = Color(kalakiHex: 0xFFF3D6)
    static let warningBorder = Color(kalakiHex: 0xE8D5A0)
    /// Amber accent dot — warning toasts, reconnect banner, stale-stats notes.
    static let warningDot = Color(kalakiHex: 0xFEBC2E)

    // MARK: Error tone (burnt orange — never red)

    static let errorText = Color(kalakiHex: 0x8A3D10)
    static let errorBackground = Color(kalakiHex: 0xFAF0E8)
    static let errorBorder = Color(kalakiHex: 0xECCDB2)
    /// Secondary line inside an error panel (2e).
    static let errorTextSoft = Color(kalakiHex: 0xA56A42)

    // MARK: Destructive (red — destructive intent ONLY)

    static let destructive = Color(kalakiHex: 0xC92C1E)
    static let destructiveBorder = Color(kalakiHex: 0xECC8C3)
    static let destructiveText = Color(kalakiHex: 0xFFFFFF)

    // MARK: Brand panel (welcome, 2a/2b)

    static let brandGradientTop = Color(kalakiHex: 0xEEF4F1)
    static let brandGradientBottom = Color(kalakiHex: 0xE2ECE7)
    static let brandBorder = Color(kalakiHex: 0xDBE4DF)
    static let brandSubtitle = Color(kalakiHex: 0x5F7269)
    static let brandFootnote = Color(kalakiHex: 0x8BA095)

    // MARK: BSON type colours

    static let bsonObjectID = Color(kalakiHex: 0x6D4FC4)
    static let bsonString = Color(kalakiHex: 0x9A4D0E)
    static let bsonNumber = Color(kalakiHex: 0x1A5FB4)
    static let bsonDate = Color(kalakiHex: 0x0D7377)
    static let bsonBoolean = Color(kalakiHex: 0xB0508A)
    static let bsonNull = Color(kalakiHex: 0x98989D)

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
    /// colour. Views call this rather than reaching for `Color(kalakiHex:)` themselves.
    static func color(for tag: ConnectionColorTag) -> Color {
        Color(kalakiHex: tag.hexValue)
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
    @MainActor static var brandGlyph: Font { ui(26, .bold) }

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

    // Spacing scale.
    static let spacing2: CGFloat = 2
    static let spacing4: CGFloat = 4
    static let spacing6: CGFloat = 6
    static let spacing8: CGFloat = 8
    static let spacing10: CGFloat = 10
    static let spacing12: CGFloat = 12
    static let spacing14: CGFloat = 14
    static let spacing16: CGFloat = 16
    static let spacing20: CGFloat = 20

    /// Hairline thickness.
    static let hairline: CGFloat = 1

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
    static let welcomeWidth: CGFloat = 680
    static let welcomeHeight: CGFloat = 470
    static let connectionsWidth: CGFloat = 880
    static let connectionsHeight: CGFloat = 580
    static let workspaceWidth: CGFloat = 1240
    static let workspaceHeight: CGFloat = 760
    /// Smallest window the components are laid out for (task wire-up checklist).
    static let minWindowWidth: CGFloat = 680
    static let minWindowHeight: CGFloat = 470

    // MARK: - Shadows

    /// Sheet drop shadow (2d).
    static let sheetShadow = (color: Color.black.opacity(0.28), radius: CGFloat(20), y: CGFloat(16))
    /// Toast / popover shadow.
    static let floatingShadow = (color: Color.black.opacity(0.16), radius: CGFloat(12), y: CGFloat(4))

    // MARK: - Motion (NFR-2)

    /// Wraps a decorative animation so Reduce Motion collapses it to an instant change.
    /// Read `@Environment(\.accessibilityReduceMotion)` at the call site and pass it in — every
    /// `withAnimation` / `.animation` in the app must go through here or guard the flag itself.
    static func motion(_ animation: Animation, reduced: Bool) -> Animation? {
        reduced ? nil : animation
    }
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

    /// SF Symbol shown at the leading edge of banners and toasts.
    var symbol: String {
        switch self {
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "exclamationmark.octagon.fill"
        case .neutral: return "info.circle.fill"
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
