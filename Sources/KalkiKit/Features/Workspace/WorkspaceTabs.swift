import SwiftUI

// MARK: - Tab kind

/// The typed tab vocabulary of a workspace window (SHELL-2).
///
/// # Extension point
///
/// Adding a new kind of tab is a **two-line diff to this enum plus one registration call** — no
/// tab-strip, sidebar, toolbar or status-bar code changes:
///
/// 1. Add a case here and give it a `title`, `scope` and `symbol`.
/// 2. In the feature's own file, register the content view:
///
/// ```swift
/// // Sources/KalkiKit/Features/Aggregation/AggregationModule.swift  (T20)
/// enum AggregationModule {
///     @MainActor static func install() {
///         TabContentRegistry.register(.aggregation) { context in
///             AnyView(AggregationView(context: context))
///         }
///     }
/// }
/// ```
///
/// `TabContentRegistry` is what the tab-content host renders, what decides whether
/// "Open Aggregation" appears in a sidebar context menu, and what `TabKind.isAvailable`
/// answers. A kind nobody has registered never appears in any menu and can never be opened
/// (the shell refuses to create a tab it cannot fill), so there are no placeholder tabs.
///
/// The two navigation kinds — ``documents`` and ``overview`` — are exempt from that rule: NAV-3
/// makes clicking a collection or a database open them, so the shell always offers them and the
/// content host renders an honest "module not installed in this build" state until T14 / T18
/// register their views.
enum TabKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case documents
    case overview
    case aggregation
    case schema
    case indexes
    case validation
    case explain
    case monitoring
    case liveTail
    case profiler

    var id: String { rawValue }

    /// What a tab of this kind is anchored to.
    enum Scope: Sendable {
        case connection
        case database
        case collection
    }

    var scope: Scope {
        switch self {
        case .monitoring: return .connection
        case .overview, .profiler: return .database
        case .documents, .aggregation, .schema, .indexes, .validation, .explain, .liveTail:
            return .collection
        }
    }

    /// Menu wording, e.g. "Open Aggregation".
    var menuTitle: String {
        switch self {
        case .documents: return "Open"
        case .overview: return "Open Overview"
        case .aggregation: return "Open Aggregation"
        case .schema: return "Open Schema"
        case .indexes: return "Open Indexes"
        case .validation: return "Open Validation"
        case .explain: return "Open Explain"
        case .monitoring: return "New Tab: Monitoring"
        case .liveTail: return "Open Live Tail"
        case .profiler: return "Open Profiler"
        }
    }

    /// Human name of the tab type, used in tooltips and the unavailable state.
    var displayName: String {
        switch self {
        case .documents: return "Documents"
        case .overview: return "Database overview"
        case .aggregation: return "Aggregation"
        case .schema: return "Schema"
        case .indexes: return "Indexes"
        case .validation: return "Validation"
        case .explain: return "Explain"
        case .monitoring: return "Monitoring"
        case .liveTail: return "Live Tail"
        case .profiler: return "Profiler"
        }
    }

    /// The task that owns this kind's content view — named in the honest unavailable state so a
    /// reader of an unfinished build knows exactly what is missing.
    var owningModule: String {
        switch self {
        case .documents: return "Documents"
        case .overview: return "Database overview"
        case .aggregation: return "Aggregation builder"
        case .schema: return "Schema analysis"
        case .indexes: return "Index management"
        case .validation: return "Validation rules"
        case .explain: return "Explain plan"
        case .monitoring: return "Server monitoring"
        case .liveTail: return "Live tail"
        case .profiler: return "Query profiler"
        }
    }

    /// Glyph shown in the tab and in the unavailable state. These are visual.html §6's
    /// "Modules" group, which exists precisely for this strip: a module tab pairs a glyph with
    /// its word, because the glyph is what you find at a glance on the fifth visit and the word
    /// is what you need on the first.
    var icon: Icon {
        switch self {
        case .documents: return .doc
        case .overview: return .db
        case .aggregation: return .aggregate
        case .schema: return .schema
        case .indexes: return .index
        case .validation: return .validation
        case .explain: return .explain
        case .monitoring: return .monitor
        case .liveTail: return .live
        case .profiler: return .profiler
        }
    }

    /// Kinds the shell offers even before their content module is installed, because NAV-3
    /// navigation depends on them.
    static let navigationKinds: Set<TabKind> = [.documents, .overview]

    /// visual.html §9's module band, in its order: the seven things you can do *to one
    /// collection*. Written out rather than derived from `scope == .collection` because the band
    /// is an ordered strip a reader compares against the spec left to right, and `allCases` order
    /// is an implementation detail that would silently reorder it.
    static let collectionModules: [TabKind] = [
        .documents, .aggregation, .schema, .indexes, .validation, .explain, .liveTail,
    ]

    /// The band's label, which is not always ``displayName``: §9 writes the live-tail module as
    /// "Live", because the band is a row of seven and the one two-word entry is what makes it
    /// wrap on a narrow window.
    var bandTitle: String {
        self == .liveTail ? "Live" : displayName
    }

    /// `true` when a menu may offer this kind right now.
    @MainActor
    var isOfferable: Bool {
        TabKind.navigationKinds.contains(self) || TabContentRegistry.isRegistered(self)
    }
}

// MARK: - Tab target

/// The namespace a tab is bound to. `database`/`collection` are populated according to
/// ``TabKind/scope``.
struct TabTarget: Hashable, Codable, Sendable {
    var connectionID: UUID
    var database: String?
    var collection: String?

    init(connectionID: UUID, database: String? = nil, collection: String? = nil) {
        self.connectionID = connectionID
        self.database = database
        self.collection = collection
    }

    /// `shop.orders`, `shop`, or "" for a connection-scoped target.
    var namespace: String {
        switch (database, collection) {
        case let (db?, coll?): return db + "." + coll
        case let (db?, nil): return db
        default: return ""
        }
    }

    /// Trims the target down to what its kind actually addresses, so two tabs of the same kind
    /// on the same namespace always compare equal.
    func normalised(for kind: TabKind) -> TabTarget {
        switch kind.scope {
        case .connection: return TabTarget(connectionID: connectionID)
        case .database: return TabTarget(connectionID: connectionID, database: database)
        case .collection: return TabTarget(connectionID: connectionID, database: database, collection: collection)
        }
    }

    /// `true` when the target carries everything its kind needs.
    func isComplete(for kind: TabKind) -> Bool {
        switch kind.scope {
        case .connection: return true
        case .database: return database?.isEmpty == false
        case .collection: return database?.isEmpty == false && collection?.isEmpty == false
        }
    }
}

// MARK: - Tab

/// One open tab in a workspace window (SHELL-2).
struct WorkspaceTab: Identifiable, Hashable, Codable, Sendable {
    var id: UUID
    var kind: TabKind
    var target: TabTarget
    /// `true` for MongoDB views, so the tab can carry the VIEW marker.
    var isView: Bool

    init(id: UUID = UUID(), kind: TabKind, target: TabTarget, isView: Bool = false) {
        self.id = id
        self.kind = kind
        self.target = target.normalised(for: kind)
        self.isView = isView
    }

    /// Tab-strip label: the collection, the database, or the tab type.
    var title: String {
        switch kind.scope {
        case .collection: return target.collection ?? kind.displayName
        case .database: return target.database ?? kind.displayName
        case .connection: return kind.displayName
        }
    }

    /// Longer label for the tooltip and VoiceOver.
    var subtitle: String {
        switch kind.scope {
        case .collection, .database: return "\(kind.displayName) · \(target.namespace)"
        case .connection: return kind.displayName
        }
    }

    /// Two tabs are "the same tab" when kind and normalised target match — that is what makes
    /// clicking a collection focus its existing Documents tab instead of opening a second one.
    func matches(kind: TabKind, target: TabTarget) -> Bool {
        self.kind == kind && self.target == target.normalised(for: kind)
    }
}

// MARK: - Tab actions (the toolbar / status-bar seam)

/// Chrome actions the shell's toolbar owns but the *active tab* performs (SHELL-1).
///
/// The toolbar's ＋ Insert / Export / ⟳ buttons and the ⌘I / ⌘E / ⌘R menu items dispatch through
/// ``TabActionHub``; a tab that has not registered a handler leaves its button disabled with a
/// tooltip saying which module supplies it.
enum TabAction: String, CaseIterable, Sendable {
    case insert
    case export
    case importData
    case refresh

    var title: String {
        switch self {
        case .insert: return "Insert"
        case .export: return "Export"
        case .importData: return "Import"
        case .refresh: return "Refresh"
        }
    }

    /// Tooltip shown while no tab supplies the action.
    var unavailableHelp: String {
        switch self {
        case .insert: return "Insert is available once a Documents tab is open (document editing module)."
        case .export: return "Export is available once the import/export module is installed."
        case .importData: return "Import is available once the import/export module is installed."
        case .refresh: return "Refresh reloads the sidebar counts for the current namespace."
        }
    }

    var appCommand: AppCommand? {
        switch self {
        case .insert: return .insertDocument
        case .export: return .exportData
        case .importData: return .importData
        case .refresh: return .refresh
        }
    }
}

/// The protocol a tab-content view model adopts to drive the shell chrome (SHELL-1/SHELL-3).
///
/// Implementers attach themselves with `hub.attach(self, to: tabID)` when their view appears and
/// call `hub.synchronize(tab:)` whenever `tabStatusText` or `supportedTabActions()` changes.
@MainActor
protocol TabActions: AnyObject {
    /// Right-hand status-bar text for this tab, e.g. `1–50 of ~1,248,003 · 24 ms` (SHELL-3).
    var tabStatusText: String? { get }
    /// The toolbar actions this tab can service right now.
    func supportedTabActions() -> Set<TabAction>
    /// Runs one of ``supportedTabActions()``.
    func performTabAction(_ action: TabAction)
}

/// The registry the shell chrome reads and tab content writes.
///
/// Kept separate from ``WorkspaceModel`` so a content module can be built and tested without the
/// whole workspace, and so the shell never has to know a content view model's concrete type.
@MainActor
final class TabActionHub: ObservableObject {

    /// Status text per tab, mirrored out of the attached ``TabActions``.
    @Published private(set) var statusText: [UUID: String] = [:]

    /// Which actions each tab can currently service.
    @Published private(set) var availableActions: [UUID: Set<TabAction>] = [:]

    private struct WeakActions {
        weak var value: AnyObject?
        var actions: TabActions? { value as? TabActions }
    }

    private var attached: [UUID: WeakActions] = [:]
    /// Closure-based handlers, for content that would rather not adopt the protocol.
    private var handlers: [UUID: [TabAction: () -> Void]] = [:]

    init() {}

    // MARK: Attaching

    /// Registers a content view model as the source of chrome state for `tab`.
    func attach(_ actions: TabActions, to tab: UUID) {
        attached[tab] = WeakActions(value: actions)
        synchronize(tab: tab)
    }

    /// Registers a single closure handler for one action (alternative to ``attach(_:to:)``).
    func register(_ action: TabAction, for tab: UUID, run: @escaping () -> Void) {
        handlers[tab, default: [:]][action] = run
        availableActions[tab, default: []].insert(action)
    }

    /// Pushes a status line without adopting ``TabActions``.
    func setStatusText(_ text: String?, for tab: UUID) {
        if let text, !text.isEmpty {
            statusText[tab] = text
        } else {
            statusText[tab] = nil
        }
    }

    /// Re-reads the attached object. Content calls this when its status text or capabilities
    /// change; the shell calls it when the active tab changes.
    func synchronize(tab: UUID) {
        guard let actions = attached[tab]?.actions else { return }
        setStatusText(actions.tabStatusText, for: tab)
        var available = actions.supportedTabActions()
        available.formUnion(handlers[tab]?.keys ?? [:].keys)
        availableActions[tab] = available
    }

    /// Forgets everything a closed tab registered.
    func detach(tab: UUID) {
        attached[tab] = nil
        handlers[tab] = nil
        statusText[tab] = nil
        availableActions[tab] = nil
        closeGuards[tab] = nil
    }

    // MARK: Close guards (STATE-9)

    /// What a tab wants to happen when the user closes it with unsaved work.
    enum CloseGuardOutcome {
        /// Nothing is dirty — close without asking.
        case close
        /// Ask "Save changes to `itemName`?" first. `save` runs when the user picks Save and
        /// returns `true` when the tab may close immediately; a tab that has to raise its own
        /// naming sheet returns `false` and stays open until that sheet is done.
        case confirm(itemName: String, save: () -> Bool)
    }

    private var closeGuards: [UUID: () -> CloseGuardOutcome] = [:]

    /// Lets tab content veto its own close (STATE-9).
    ///
    /// `.appAction(.closeTab)` cannot serve this: inactive tabs render at opacity 0 and stay
    /// "appeared", so every materialised background tab would answer for the close button. A tab
    /// registers here and ``WorkspaceModel/closeTab(id:)`` asks only the tab actually being closed.
    func registerCloseGuard(for tab: UUID, guard body: @escaping () -> CloseGuardOutcome) {
        closeGuards[tab] = body
    }

    /// What should happen before `tab` is removed. `.close` when no guard is registered.
    func closeGuardOutcome(for tab: UUID) -> CloseGuardOutcome {
        closeGuards[tab]?() ?? .close
    }

    /// `true` when `tab` has registered a guard that is currently dirty — used to put the
    /// "unsaved" dot on the tab and to skip the dialog in the bulk close commands.
    func hasUnsavedWork(tab: UUID) -> Bool {
        if case .confirm = closeGuardOutcome(for: tab) { return true }
        return false
    }

    // MARK: Dispatch

    func canPerform(_ action: TabAction, tab: UUID?) -> Bool {
        guard let tab else { return false }
        if handlers[tab]?[action] != nil { return true }
        return availableActions[tab]?.contains(action) ?? false
    }

    func perform(_ action: TabAction, tab: UUID?) {
        guard let tab else { return }
        if let handler = handlers[tab]?[action] {
            handler()
            return
        }
        guard availableActions[tab]?.contains(action) == true else { return }
        attached[tab]?.actions?.performTabAction(action)
    }

    func statusText(for tab: UUID?) -> String? {
        guard let tab else { return nil }
        return statusText[tab]
    }
}

// MARK: - Tab content registry

/// Everything a tab-content view is handed by the shell.
struct TabContext: Identifiable {
    let tabID: UUID
    let kind: TabKind
    let target: TabTarget
    /// The live connection this tab reads through. Never `nil` — the shell only builds a context
    /// for a connection it has an open session for.
    let session: MongoSession
    let profile: ConnectionProfile
    /// Where the content publishes its status text and toolbar handlers.
    let actions: TabActionHub
    /// Navigation back into the shell (open another tab, refresh the sidebar, close this tab).
    let coordinator: WorkspaceCoordinating

    var id: UUID { tabID }
}

/// The narrow slice of the workspace a content module is allowed to drive.
@MainActor
protocol WorkspaceCoordinating: AnyObject {
    /// Opens (or focuses) a tab. `inNewTab` forces a second tab for the same namespace.
    func openTab(kind: TabKind, target: TabTarget, inNewTab: Bool)
    /// NAV-5: re-reads collection stats after a mutation changed them.
    func refreshCollections(connectionID: UUID, database: String)
    func closeTab(id: UUID)
}

/// Where feature modules plug their tab content in (see ``TabKind`` for the worked example).
@MainActor
enum TabContentRegistry {

    private static var providers: [TabKind: (TabContext) -> AnyView] = [:]

    /// Installs the content view for `kind`. Later registrations replace earlier ones.
    static func register(_ kind: TabKind, view: @escaping (TabContext) -> AnyView) {
        providers[kind] = view
    }

    static func isRegistered(_ kind: TabKind) -> Bool { providers[kind] != nil }

    /// Every kind that has content today — the set the sidebar's context menus offer.
    static var registeredKinds: Set<TabKind> { Set(providers.keys) }

    /// Builds the content view, or `nil` when nothing is registered for the kind.
    static func makeView(for context: TabContext) -> AnyView? {
        providers[context.kind].map { $0(context) }
    }

    /// Test/self-test isolation: forgets every registration.
    static func reset() { providers.removeAll() }
}
