import Foundation

// MARK: - Sections

/// The four result groups (PAL-1: "grouped results"), drawn in relevance order with at most
/// ``PaletteTheme/sectionLimit`` rows each.
enum PaletteSection: String, CaseIterable, Identifiable, Sendable {
    case collections
    case databases
    case connections
    case commands

    var id: String { rawValue }

    /// Uppercase group header, exactly as in design 1c.
    var title: String {
        switch self {
        case .collections: return "COLLECTIONS"
        case .databases: return "DATABASES"
        case .connections: return "CONNECTIONS"
        case .commands: return "COMMANDS"
        }
    }

    /// Dense index into the filter's per-section shortlists — cheaper than hashing the enum once
    /// per indexed row per keystroke.
    var slot: Int {
        switch self {
        case .collections: return 0
        case .databases: return 1
        case .connections: return 2
        case .commands: return 3
        }
    }

    /// Tie-breaker when two sections' best entries score the same. Design 1c orders
    /// COLLECTIONS above COMMANDS for a namespace-shaped query.
    var tieBreak: Int {
        switch self {
        case .collections: return 3
        case .databases: return 2
        case .connections: return 1
        case .commands: return 0
        }
    }

    /// Nudge applied to every entry in the section, so a collection outranks the command that
    /// merely mentions it when both match equally well.
    var weight: Int {
        switch self {
        case .collections: return 40
        case .databases: return 30
        case .connections: return 20
        case .commands: return 0
        }
    }
}

// MARK: - Badges

/// The small pill a row can carry at the end of its label.
enum PaletteBadge: Equatable, Sendable {
    /// MongoDB view (design 1c draws `VIEW` on `analytics.orders_daily`).
    case view
    /// Time-series collection.
    case timeSeries
    /// PROD / STG / DEV, from the connection's environment.
    case environment(EnvBadge.Tone)
    /// Profile is marked read-only (CONN-1).
    case readOnly

    var text: String {
        switch self {
        case .view: return "VIEW"
        case .timeSeries: return "TS"
        case .environment(let tone): return tone.label
        case .readOnly: return "RO"
        }
    }
}

// MARK: - Payload

/// What activating a row does. Every case is serviced by ``PaletteModel``; there is no case that
/// cannot be performed, so no row is ever inert.
enum PalettePayload {
    /// A collection or view of a connected session.
    case collection(TabTarget, isView: Bool)
    /// A database of a connected session.
    case database(TabTarget)
    /// A saved connection — connected or not (T27: disconnected rows connect, then open).
    case connection(UUID)
    /// A registered command.
    case command(PaletteCommand)

    var supportsNewTab: Bool {
        switch self {
        case .collection, .database: return true
        case .connection: return false
        case .command(let command): return command.supportsNewTab
        }
    }
}

// MARK: - Entry

/// One indexed, pre-tokenized row.
///
/// Tokenizing at build time (not per keystroke) is what keeps filtering inside the 16 ms budget;
/// see ``PaletteFuzzy``.
struct PaletteEntry: Identifiable {

    /// Stable identity — also the MRU key, so a namespace keeps its recency across relaunch.
    let id: String
    let section: PaletteSection
    /// The text the matcher runs on and the row renders, e.g. `shop.orders`.
    let title: String
    /// Trailing mono detail, e.g. `1.2M docs`.
    let detail: String?
    let badges: [PaletteBadge]
    /// SF Symbol drawn at the leading edge.
    let symbol: String
    /// Inline shortcut hint, e.g. `⌘T`. Must name a shortcut that is really registered.
    let shortcutHint: String?
    /// Spoken description for VoiceOver (NFR-2).
    let accessibilityLabel: String
    let payload: PalettePayload
    /// Extra ranking points this row carries inside its section — a command's declared
    /// ``PaletteCommand/priority``. Zero for everything the index reads off a server.
    let bias: Int
    /// Folded haystack, computed once.
    let tokens: PaletteFuzzy.Tokens

    init(
        id: String,
        section: PaletteSection,
        title: String,
        detail: String? = nil,
        badges: [PaletteBadge] = [],
        symbol: String,
        shortcutHint: String? = nil,
        accessibilityLabel: String? = nil,
        bias: Int = 0,
        payload: PalettePayload
    ) {
        self.id = id
        self.section = section
        self.title = title
        self.detail = detail
        self.badges = badges
        self.symbol = symbol
        self.shortcutHint = shortcutHint
        self.accessibilityLabel = accessibilityLabel ?? title
        self.bias = bias
        self.payload = payload
        self.tokens = PaletteFuzzy.tokenize(title)
    }
}

// MARK: - Scored result

/// An entry that survived the current query, with the highlight the row draws.
struct PaletteResult: Identifiable {
    let entry: PaletteEntry
    let score: Int
    /// Unicode-scalar indices of `entry.title` to draw bold.
    let highlight: [Int]

    var id: String { entry.id }
}

/// One rendered group: a header plus up to ``PaletteTheme/sectionLimit`` rows.
struct PaletteGroup: Identifiable {
    let section: PaletteSection
    let results: [PaletteResult]

    var id: String { section.rawValue }
}
