import AppKit
import Combine
import Foundation
import MongoKitten

/// The Validation tab's view model (VALID-1/2).
///
/// Everything it shows comes from the collection's own `listCollections` options; saving goes
/// through `collMod` and the tab then re-reads the server rather than trusting its own copy, so
/// what the editor shows is always what MongoDB actually stores.
@MainActor
final class ValidationModel: ObservableObject, TabActions {

    // MARK: - Phase

    enum Phase: Equatable {
        /// Nothing requested yet — the view kicks off `load()` on appear.
        case idle
        /// STATE-2 while the options are read.
        case loading
        /// The collection has a validator and the editor holds it.
        case loaded
        /// STATE-1: no validator on this collection yet.
        case noValidator
        /// STATE-3: the read failed; the message is already classified.
        case failed(String)

        var isLoading: Bool { self == .loading }

        /// The STATE-3 banner's text, when the read failed.
        var failureText: String? {
            if case .failed(let message) = self { return message }
            return nil
        }
    }

    // MARK: - Identity

    let session: MongoSession
    let profile: ConnectionProfile
    let target: TabTarget
    let database: String
    let collection: String
    let tabID: UUID?

    private let actions: TabActionHub?
    private let toasts: ToastCenter
    private let confirms: ConfirmCenter
    private weak var coordinator: (any WorkspaceCoordinating)?
    private let drafts: ValidationDraftStore

    // MARK: - Published state

    @Published private(set) var phase: Phase = .idle
    /// The editable state (STATE-9 compares this against ``baseline``).
    @Published var draft: ValidationDraft = .none
    /// What the server last told us — the dirty baseline and the Revert target.
    @Published private(set) var baseline: ValidationDraft = .none
    @Published private(set) var loadedAt: Date?
    /// Sticky failure of the last save, shown verbatim above the editor (STATE-3).
    @Published private(set) var saveError: String?
    /// The server's own words behind "Details ⌄".
    @Published private(set) var saveErrorDetail: String?
    @Published private(set) var isSaving = false
    /// Result of the last "Show matching" / "Show failing" run, echoed under the buttons.
    @Published private(set) var sampleCheck: SampleCheck?
    /// `true` while a sample check counts documents on the server.
    @Published private(set) var isCheckingSample = false
    /// Caret jump requested by the parse-status line.
    @Published var caretRequest: Int?

    private var loadTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var checkTask: Task<Void, Never>?
    private var templateTask: Task<Void, Never>?
    private var hasStarted = false

    // MARK: - Sample check result

    /// What the last VALID-2 run found, so the buttons report a real number rather than just
    /// navigating away.
    struct SampleCheck: Equatable {
        let kind: ValidationQueryHandoff.Request.Kind
        let count: Int64
        let isEstimate: Bool
        let filterText: String
        /// `true` when a live Documents module took the filter; `false` when it was queued and
        /// copied to the clipboard instead.
        let delivered: Bool

        var countText: String {
            (isEstimate ? "~" : "") + ExplainFormat.count(count)
        }

        var summary: String {
            switch kind {
            case .matching:
                return "\(countText) document(s) satisfy these rules."
            case .failing:
                return count == 0
                    ? "No stored document violates these rules."
                    : "\(countText) stored document(s) violate these rules."
            }
        }
    }

    // MARK: - Init

    init(
        session: MongoSession,
        profile: ConnectionProfile,
        target: TabTarget,
        database: String,
        collection: String,
        tabID: UUID? = nil,
        actions: TabActionHub? = nil,
        coordinator: (any WorkspaceCoordinating)? = nil,
        toasts: ToastCenter? = nil,
        confirms: ConfirmCenter? = nil,
        drafts: ValidationDraftStore? = nil
    ) {
        self.session = session
        self.profile = profile
        self.target = target
        self.database = database
        self.collection = collection
        self.tabID = tabID
        self.actions = actions
        self.coordinator = coordinator
        self.toasts = toasts ?? .shared
        self.confirms = confirms ?? .shared
        self.drafts = drafts ?? .shared
    }

    convenience init(
        context: TabContext,
        toasts: ToastCenter? = nil,
        confirms: ConfirmCenter? = nil,
        drafts: ValidationDraftStore? = nil
    ) {
        self.init(
            session: context.session,
            profile: context.profile,
            target: context.target,
            database: context.target.database ?? "",
            collection: context.target.collection ?? "",
            tabID: context.tabID,
            actions: context.actions,
            coordinator: context.coordinator,
            toasts: toasts,
            confirms: confirms,
            drafts: drafts
        )
    }

    // MARK: - Derived

    var namespace: String { database + "." + collection }

    /// CONN-8: read-only profiles keep the editor visible but cannot apply anything.
    var canMutate: Bool { !profile.isReadOnly }

    var readOnlyHelp: String {
        "“\(profile.name)” is marked read-only in its connection settings. "
        + "Validation rules cannot be changed."
    }

    /// STATE-9: the editor differs from what the server holds.
    var isDirty: Bool { draft != baseline }

    var parseStatus: BSONParseStatus { draft.parsed }

    /// Save is offered only for a draft that parses, differs, and may be written.
    var canSave: Bool { canMutate && isDirty && parseStatus.isValid && !isSaving }

    /// `nil` when Save is enabled; otherwise why it is not.
    var saveBlockedReason: String? {
        if !canMutate { return readOnlyHelp }
        if isSaving { return "The previous change is still being applied." }
        if !parseStatus.isValid { return "The validator does not parse yet: \(parseStatus.message)" }
        if !isDirty { return "The editor matches what the server already stores." }
        return nil
    }

    /// The VALID-2 buttons need a parseable, non-empty validator to run as a filter.
    var canRunSampleCheck: Bool {
        parseStatus.isValid && !draft.isEmptyValidator && !isCheckingSample
    }

    var sampleCheckBlockedReason: String? {
        if draft.isEmptyValidator { return "There is no validator to run as a filter." }
        if !parseStatus.isValid { return "The validator does not parse yet: \(parseStatus.message)" }
        if isCheckingSample { return "A sample check is already running." }
        return nil
    }

    var stalenessText: String? { RelativeTime.text(since: loadedAt) }

    /// The key this tab's unsaved draft is parked under (STATE-9).
    var draftKey: String {
        ValidationDraftStore.key(connectionID: profile.id, database: database, collection: collection)
    }

    /// Rendered `collMod` command, shown under the editor and copyable — the user can always see
    /// exactly what Save will run.
    var collModText: String {
        let validator = draft.validatorDocument ?? [:]
        var command: BSONDocument = ["collMod": collection]
        command["validator"] = validator
        command["validationLevel"] = draft.level.rawValue
        command["validationAction"] = draft.action.rawValue
        return "db.runCommand(" + BSONBridge.extendedJSON(command, flavor: .shell, pretty: false) + ")"
    }

    // MARK: - Loading (VALID-1)

    /// Reads the collection's current validator. A parked unsaved draft (STATE-9 "Cancel" on a
    /// tab close) is restored on top of the freshly-read baseline.
    func load(showsSkeleton: Bool = true) {
        loadTask?.cancel()
        if showsSkeleton { phase = .loading }

        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let spec = try await session.validation(db: database, coll: collection)
                if Task.isCancelled { return }
                apply(spec)
            } catch let error as KalakiError {
                if error == .cancelled || Task.isCancelled { return }
                phase = .failed(error.localizedDescription)
                syncChrome()
            } catch {
                if Task.isCancelled { return }
                phase = .failed(MongoErrorClassifier.classify(error).localizedDescription)
                syncChrome()
            }
        }
    }

    private func apply(_ spec: ValidationSpec) {
        let server = ValidationDraft(spec: spec)
        baseline = server
        if let parked = drafts.take(key: draftKey) {
            draft = parked
        } else {
            draft = server
        }
        loadedAt = Date()
        phase = server.isEmptyValidator && draft.isEmptyValidator ? .noValidator : .loaded
        saveError = nil
        saveErrorDetail = nil
        syncChrome()
    }

    /// Called from `onAppear`.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        if let tabID, let actions {
            actions.attach(self, to: tabID)
            // STATE-9: closing the tab with an edited validator asks first. Save runs the real
            // save (which raises its own destructive confirm), so the tab stays open until it
            // has finished; Discard drops the edit, which was never written anywhere.
            actions.registerCloseGuard(for: tabID) { [weak self] in
                guard let self, self.isDirty else { return .close }
                return .confirm(itemName: "the validation rules for \(self.namespace)") { [weak self] in
                    guard let self else { return true }
                    Task { await self.save() }
                    return false
                }
            }
        }
        load()
    }

    /// ⟳ / ⌘R. A dirty editor is protected by the STATE-9 guard first.
    func refresh() {
        guard isDirty else {
            load(showsSkeleton: false)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            switch await confirms.unsavedChanges(itemName: "the validation rules for \(namespace)") {
            case .save:
                await save()
            case .discard:
                load(showsSkeleton: false)
            case .cancel:
                break
            }
        }
    }

    // MARK: - Awaiting in-flight work
    //
    // The tab drives itself from `Task`s so the UI never blocks; the self-tests need to join
    // them. These are the only way in — the app never calls them.

    func awaitLoad() async { await loadTask?.value }
    func awaitSave() async { await saveTask?.value }
    func awaitSampleCheck() async { await checkTask?.value }
    func awaitTemplate() async { await templateTask?.value }

    /// Cancels every in-flight call. Called when the tab goes away.
    func cancelAll() {
        loadTask?.cancel()
        saveTask?.cancel()
        checkTask?.cancel()
        templateTask?.cancel()
        loadTask = nil
        saveTask = nil
        checkTask = nil
        templateTask = nil
    }

    // MARK: - Saving (VALID-1)

    /// ⌘S / Save: confirm, `collMod`, re-read.
    func requestSave() {
        guard canSave else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            await self?.save()
        }
    }

    /// The confirmed save. Separated so the STATE-9 guard can await it directly.
    func save() async {
        guard canMutate else {
            surfaceSaveFailure(.readOnlyProfile)
            return
        }
        guard let spec = draft.spec else { return }

        let confirmed = await confirms.destructive(
            title: draft.isEmptyValidator
                ? "Remove validation from \(collection)?"
                : "Apply validation rules to \(collection)?",
            message: confirmationMessage,
            confirmLabel: draft.isEmptyValidator ? "Remove Rules" : "Apply Rules",
            countText: "\(namespace) · level \(draft.level.rawValue) · action \(draft.action.rawValue)",
            typeToConfirm: profile.environment == .prod ? collection : nil,
            prodWeight: profile.environment == .prod
        )
        guard confirmed, !Task.isCancelled else { return }

        isSaving = true
        defer { isSaving = false }
        do {
            try await session.collMod(db: database, coll: collection, validation: spec)
            saveError = nil
            saveErrorDetail = nil
            drafts.clear(key: draftKey)
            toasts.success(
                draft.isEmptyValidator
                    ? "Removed the validator from \(namespace)."
                    : "Applied validation rules to \(namespace)."
            )
            load(showsSkeleton: false)
            await loadTask?.value
        } catch let error as KalakiError {
            guard error != .cancelled else { return }
            surfaceSaveFailure(error)
        } catch {
            surfaceSaveFailure(MongoErrorClassifier.classify(error))
        }
    }

    /// The confirmation body — spells out that only future writes are affected (VALID-1).
    private var confirmationMessage: String {
        var text = "Validation applies to future writes. Documents already stored in \(namespace) "
            + "are never re-checked and are never modified."
        switch draft.level {
        case .off:
            text += " Level off means the rules are stored but never enforced."
        case .moderate:
            text += " Level moderate checks inserts and updates to documents that already satisfy "
                + "the rules; existing violators can still be updated."
        case .strict:
            text += " Level strict checks every insert and update, so an update to a document that "
                + "already violates the rules will be rejected."
        }
        if draft.action == .warn {
            text += " Action warn lets failing writes through and logs them on the server."
        }
        return text
    }

    /// STATE-3/5: the failure lands on the editor's own banner and nowhere else. The editor is
    /// on screen whenever a save can fail, so also firing a sticky toast reported one failure
    /// twice and left the user two things to dismiss.
    private func surfaceSaveFailure(_ error: KalakiError) {
        saveError = "Could not apply the validation rules. " + error.localizedDescription
        saveErrorDetail = ExplainModel.rawDetail(of: error)
        syncChrome()
    }

    func dismissSaveError() {
        saveError = nil
        saveErrorDetail = nil
    }

    /// Revert to what the server holds, guarded because it destroys the user's edits (STATE-9).
    func requestRevert() {
        guard isDirty else { return }
        Task { [weak self] in
            guard let self else { return }
            switch await confirms.unsavedChanges(itemName: "the validation rules for \(namespace)") {
            case .save:
                await save()
            case .discard:
                draft = baseline
                drafts.clear(key: draftKey)
                saveError = nil
                saveErrorDetail = nil
            case .cancel:
                break
            }
        }
    }

    // MARK: - Starter template (VALID-1 empty state)

    /// Seeds the editor with a `$jsonSchema` built from a live `$sample` of the collection.
    func seedStarterTemplate() {
        guard canMutate else { return }
        templateTask?.cancel()
        templateTask = Task { [weak self] in
            guard let self else { return }
            do {
                let documents = try await session.sampleDocuments(
                    db: database,
                    coll: collection,
                    n: Self.templateSampleSize
                )
                if Task.isCancelled { return }
                let schema = documents.isEmpty
                    ? ValidationTemplate.bareSchema
                    : ValidationTemplate.schema(from: documents)
                draft.text = ValidationText.pretty(schema)
                draft.level = .moderate
                draft.action = .error
                phase = .loaded
                park()
                if documents.isEmpty {
                    toasts.warning(
                        "\(namespace) is empty, so the starter schema only requires documents to be "
                        + "objects. Add the fields you want to enforce, then Save."
                    )
                } else {
                    toasts.success(
                        "Drafted a schema from \(documents.count) sampled document(s). "
                        + "Review it, then Save to apply."
                    )
                }
            } catch let error as KalakiError {
                guard error != .cancelled, !Task.isCancelled else { return }
                surfaceSaveFailure(error)
            } catch {
                guard !Task.isCancelled else { return }
                surfaceSaveFailure(MongoErrorClassifier.classify(error))
            }
        }
    }

    /// Documents sampled to draft the starter schema.
    static let templateSampleSize = 50

    // MARK: - Sample check (VALID-2)

    /// Runs the validator (or its complement) as a filter: counts the matches on the server, then
    /// seeds the filter into the Documents tab and opens it.
    func showDocuments(_ kind: ValidationQueryHandoff.Request.Kind) {
        guard canRunSampleCheck, let validator = draft.validatorDocument else { return }
        let filter = kind == .matching
            ? ValidationFilters.matching(validator)
            : ValidationFilters.failing(validator)

        checkTask?.cancel()
        isCheckingSample = true
        checkTask = Task { [weak self] in
            guard let self else { return }
            defer { isCheckingSample = false }
            do {
                let count = try await session.countDocuments(
                    db: database,
                    coll: collection,
                    filter: filter,
                    timeoutMS: Self.sampleCheckTimeoutMS
                )
                if Task.isCancelled { return }

                let request = ValidationQueryHandoff.Request(
                    connectionID: profile.id,
                    database: database,
                    collection: collection,
                    kind: kind,
                    filter: filter
                )
                let delivered = ValidationQueryHandoff.send(request)
                if !delivered {
                    // The filter is still handed over — to the clipboard — so the button did
                    // something real and the user can paste it into the query bar.
                    Pasteboard.copy(request.filterText)
                }
                sampleCheck = SampleCheck(
                    kind: kind,
                    count: count.value,
                    isEstimate: count.isEstimate,
                    filterText: request.filterText,
                    delivered: delivered
                )
                coordinator?.openTab(kind: .documents, target: target, inNewTab: false)
                if delivered {
                    toasts.success("\(request.bannerText) — \(sampleCheck?.countText ?? "") match(es).")
                } else {
                    toasts.warning(
                        "Copied the filter to the clipboard — this build's Documents tab does not "
                        + "accept a seeded filter yet. Paste it into the query bar."
                    )
                }
            } catch let error as KalakiError {
                guard error != .cancelled, !Task.isCancelled else { return }
                surfaceSaveFailure(error)
            } catch {
                guard !Task.isCancelled else { return }
                surfaceSaveFailure(MongoErrorClassifier.classify(error))
            }
        }
    }

    /// Counting violators of a `$nor` filter is a collection scan; give it a real budget and let
    /// QRY-4's capped strategy produce a `~` figure rather than hanging.
    static let sampleCheckTimeoutMS = 8_000

    // MARK: - Copy

    func copyCollModCommand() {
        Pasteboard.copy(collModText)
        toasts.success("Copied the collMod command.")
    }

    // MARK: - STATE-9 close guard

    /// Parks the current draft so it survives the tab closing.
    func park() {
        guard isDirty else {
            drafts.clear(key: draftKey)
            return
        }
        drafts.park(draft, key: draftKey)
    }

    /// The tab is going away with unsaved edits.
    ///
    /// The workspace removes a tab before its content can veto, so "Cancel" is honoured by
    /// re-opening the tab — the draft is parked first, so it comes back exactly as it was.
    func handleClose() {
        guard isDirty else {
            drafts.clear(key: draftKey)
            cancelAll()
            return
        }
        park()
        let target = self.target
        let coordinator = self.coordinator
        Task { [weak self] in
            guard let self else { return }
            switch await confirms.unsavedChanges(itemName: "the validation rules for \(namespace)") {
            case .save:
                await save()
                drafts.clear(key: draftKey)
            case .discard:
                drafts.clear(key: draftKey)
            case .cancel:
                coordinator?.openTab(kind: .validation, target: target, inNewTab: false)
            }
        }
    }

    // MARK: - Snapshot seam

    /// Installs a state directly. `ImageRenderer` cannot await a server, so this is the only way
    /// to rasterise every state the tab owns; the app never calls it.
    func installFixture(
        draft fixture: ValidationDraft,
        baseline fixtureBaseline: ValidationDraft? = nil,
        phase fixturePhase: Phase,
        loadedAt date: Date? = Date(timeIntervalSinceNow: -90),
        saveError error: String? = nil,
        saveErrorDetail detail: String? = nil,
        sampleCheck check: SampleCheck? = nil,
        isSaving saving: Bool = false
    ) {
        draft = fixture
        baseline = fixtureBaseline ?? fixture
        phase = fixturePhase
        loadedAt = date
        saveError = error
        saveErrorDetail = detail
        sampleCheck = check
        isSaving = saving
        hasStarted = true
    }

    // MARK: - TabActions

    var tabStatusText: String? {
        switch phase {
        case .idle: return nil
        case .loading: return "Reading validation rules for \(namespace)…"
        case .failed(let message): return message
        case .noValidator: return "No validation rules on \(namespace)"
        case .loaded:
            var parts = ["level \(draft.level.rawValue)", "action \(draft.action.rawValue)"]
            if isDirty { parts.append("unsaved changes") }
            if let check = sampleCheck { parts.append(check.summary) }
            return parts.joined(separator: " · ")
        }
    }

    func supportedTabActions() -> Set<TabAction> { [.refresh] }

    func performTabAction(_ action: TabAction) {
        guard action == .refresh else { return }
        refresh()
    }

    private func syncChrome() {
        guard let tabID, let actions else { return }
        actions.synchronize(tab: tabID)
    }
}
