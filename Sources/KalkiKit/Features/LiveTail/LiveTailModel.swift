import AppKit
import Foundation
import MongoKitten

/// The Live Tail tab's view model: one change stream per tab, a bounded ring buffer in front of
/// it, and a status line that is never allowed to lie about which of those two things is true.
///
/// # Why the buffering is shaped the way it is
///
/// A change stream on a busy collection delivers faster than a `List` can diff. Publishing every
/// event as it arrives would repaint the window thousands of times a second and drop frames; an
/// unbounded array would run the process out of memory. So arrivals go into ``LiveTailRing`` —
/// bounded, oldest-dropping — and the published ``events`` snapshot is refreshed on a coalescing
/// beat (``displayFlushInterval``). The ring's drop count is surfaced verbatim rather than hidden,
/// because a monitoring surface that quietly discards data is worse than no monitoring surface.
///
/// # Cancellation
///
/// A leaked change-stream cursor on a customer's production server is a serious bug, so every
/// exit path closes one: ``stop()``, ``deinit``, the view's `onDisappear`, and
/// `MongoSession.disconnect()` (which cancels live tails for exactly this reason). Cancelling the
/// consuming task releases the `AsyncThrowingStream`, whose termination handler kills the cursor
/// and closes the tail's private connection. `--selftest live-tail` proves it against the server's
/// own `metrics.cursor.open.total`.
@MainActor
final class LiveTailModel: ObservableObject, TabActions {

    // MARK: - Phase

    /// The tab's state machine. Stopped is the initial state: a tab existing is not a reason to
    /// open a server cursor.
    enum Phase: Equatable {
        /// No cursor, by default or because the user pressed Stop.
        case stopped
        /// `watch` is in flight — the topology check and the connection are being taken.
        case starting
        /// The cursor is open and events are being delivered.
        case streaming
        /// The cursor is still open and still consuming; the *display* is frozen.
        case paused
        /// The watched namespace was dropped or renamed. The `invalidate` event is the last one.
        case ended(reason: String)
        /// The stream failed. The fault carries its own copy and its own retry affordance.
        case failed(LiveTailFault)

        var isRunning: Bool {
            switch self {
            case .starting, .streaming, .paused: return true
            case .stopped, .ended, .failed: return false
            }
        }

        var fault: LiveTailFault? {
            if case .failed(let fault) = self { return fault }
            return nil
        }
    }

    // MARK: - Tuning

    /// How often the published snapshot is refreshed while events are arriving.
    ///
    /// Fifteen repaints a second is smooth to the eye and leaves the other 45 frames of a 60 Hz
    /// budget to scrolling and the rest of the window. Coalescing here is what keeps a 5 000
    /// events/second collection from turning into a slideshow.
    static let displayFlushInterval: TimeInterval = 1.0 / 15.0

    /// How long the server may hold an idle `getMore` open.
    ///
    /// This is *not* the polling loop PRD §4 puts a 2 s floor under: the request blocks
    /// server-side and returns the instant a change happens, so a larger value costs nothing in
    /// latency and strictly less in wakeups. Two seconds keeps an idle tail down to one wakeup
    /// every two seconds, which is the same budget.
    static let awaitMilliseconds = 2_000

    /// Events per `getMore` reply.
    static let batchSize = 200

    // MARK: - Identity

    let session: MongoSession
    let profile: ConnectionProfile
    let target: TabTarget
    let tabID: UUID?

    private let actions: TabActionHub?
    private let toasts: ToastCenter
    private let settings: SettingsStore

    let database: String
    let collection: String

    var namespace: String { database + "." + collection }

    // MARK: - Published state

    @Published private(set) var phase: Phase = .stopped

    /// Newest first. Refreshed from the ring on the coalescing beat, never per event.
    @Published private(set) var events: [ChangeEvent] = []

    /// The row whose full event document is open in the inspector.
    @Published var selectedEventID: String?

    /// Ring-buffer accounting, mirrored out so the view never reaches into the buffer itself.
    @Published private(set) var bufferedCount = 0
    @Published private(set) var droppedCount = 0
    @Published private(set) var bufferCapacity = LiveTailRing.defaultCapacity

    /// Events over the last completed second — the events-per-second indicator.
    @Published private(set) var eventsPerSecond: Double = 0

    /// Every event this tail has delivered since ``start()``, including dropped ones.
    @Published private(set) var eventsSinceStart = 0

    /// Events that arrived while the display was paused, so resuming can say how much moved.
    @Published private(set) var eventsWhilePaused = 0

    /// Server-side filter (`$match` + operation types).
    @Published var filter = LiveTailFilter() {
        didSet {
            guard filter != oldValue else { return }
            revalidateFilter()
        }
    }

    /// Inline parse error under the filter field (burnt orange, QRY-3 house style).
    @Published private(set) var filterError: String?

    /// The filter the *running* cursor was opened with, so the UI can say "these changes apply
    /// when you restart" instead of implying the server picked them up mid-stream. `nil` when
    /// nothing is running.
    @Published private(set) var runningFilter: LiveTailFilter?
    @Published private(set) var runningLooksUpFullDocument = false

    /// FULL DOC toggle — `fullDocument: updateLookup`. Off by default because it costs the server
    /// one read per update event.
    @Published var looksUpFullDocument = false

    @Published private(set) var startedAt: Date?
    @Published private(set) var lastEventAt: Date?
    @Published private(set) var clearedAt: Date?

    /// Ticker clock, so the relative ages in the rows advance without touching the network.
    @Published private(set) var now = Date()

    /// `true` once the buffer has been explicitly emptied and nothing has arrived since.
    var wasCleared: Bool { clearedAt != nil && bufferedCount == 0 }

    // MARK: - Private state

    private var ring = LiveTailRing()
    private var streamTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var flushTask: Task<Void, Never>?

    /// Position the next resume starts from. Kept across a failure so "Reconnect" is a real
    /// resume rather than a restart wearing a friendlier label.
    private var lastResumeToken: ResumeToken?
    private var sawInvalidate = false
    private var eventsThisSecond = 0
    /// `true` when the user asked for the stop, so a finishing stream is not reported as a fault.
    private var stopRequested = false
    /// Set by ``installFixture(_:)`` so a snapshot render never dials a server.
    private var isFixture = false

    // MARK: - Init

    init(
        session: MongoSession,
        profile: ConnectionProfile,
        target: TabTarget,
        tabID: UUID? = nil,
        actions: TabActionHub? = nil,
        toasts: ToastCenter? = nil,
        settings: SettingsStore? = nil
    ) {
        self.session = session
        self.profile = profile
        self.target = target
        self.tabID = tabID
        self.actions = actions
        self.toasts = toasts ?? .shared
        self.settings = settings ?? .shared
        self.database = target.database ?? ""
        self.collection = target.collection ?? ""
    }

    convenience init(context: TabContext, toasts: ToastCenter? = nil, settings: SettingsStore? = nil) {
        self.init(
            session: context.session,
            profile: context.profile,
            target: context.target,
            tabID: context.tabID,
            actions: context.actions,
            toasts: toasts,
            settings: settings
        )
    }

    deinit {
        // The cursor must not outlive the tab. `stop()` is main-actor isolated and a deinit is
        // not, so cancelling the tasks directly is the part that has to happen here; the stream's
        // termination handler does the rest (kill cursor, close the private connection).
        streamTask?.cancel()
        tickTask?.cancel()
        flushTask?.cancel()
    }

    // MARK: - Derived text

    var displaySettings: DisplaySettings { settings.displaySettings }

    /// Stopped / Starting / Streaming / Paused / Ended / Cleared / Error. Always the truth.
    var statusLabel: String {
        switch phase {
        case .stopped: return wasCleared ? "Cleared" : "Stopped"
        case .starting: return "Starting"
        case .streaming: return "Streaming"
        case .paused: return "Paused"
        case .ended: return "Ended"
        case .failed: return "Error"
        }
    }

    var statusState: StatusState {
        switch phase {
        case .stopped: return .idle
        case .starting: return .connecting
        case .streaming: return .connected
        case .paused: return .activity
        case .ended: return .idle
        case .failed: return .error
        }
    }

    /// The second line of the status pill.
    var statusDetail: String {
        switch phase {
        case .stopped:
            return wasCleared
                ? "Buffer cleared. No cursor is open."
                : "No cursor is open on the server."
        case .starting:
            return "Opening a change stream on \(namespace)…"
        case .streaming:
            let buffered = "\(LiveTailFormat.count(bufferedCount)) of \(LiveTailFormat.count(bufferCapacity)) buffered"
            return buffered + " · " + LiveTailFormat.rate(eventsPerSecond)
        case .paused:
            guard eventsWhilePaused > 0 else {
                return "The cursor is still open. Nothing has arrived since you paused."
            }
            return "The cursor is still open. \(LiveTailFormat.count(eventsWhilePaused)) "
                + "event\(eventsWhilePaused == 1 ? "" : "s") arrived while paused."
        case .ended(let reason):
            return reason
        case .failed(let fault):
            return fault.title
        }
    }

    /// `4s ago` under the newest row, or `nil` before the first event.
    var lastEventAgeText: String? {
        LiveTailFormat.age(of: lastEventAt, now: now)
    }

    /// The ring-buffer overflow notice. `nil` when nothing has been dropped.
    var dropNotice: String? {
        guard droppedCount > 0 else { return nil }
        return "\(LiveTailFormat.count(droppedCount)) event"
            + (droppedCount == 1 ? "" : "s")
            + " dropped — the buffer holds the newest \(LiveTailFormat.count(bufferCapacity))."
    }

    /// `true` when Start would do something.
    var canStart: Bool { !phase.isRunning && filterError == nil }

    var canStop: Bool { phase.isRunning }

    var canPause: Bool { phase == .streaming || phase == .paused }

    var canClear: Bool { bufferedCount > 0 }

    var startHelp: String {
        if phase.isRunning { return "This tail is already running." }
        if let filterError { return "Fix the filter first: \(filterError)" }
        return "Open a change stream on \(namespace) and show every change as it happens."
    }

    /// CONN-8: watching is a read, so a read-only connection may do it. Said out loud rather than
    /// left for the user to discover, because every other tab disables things in this state.
    var readOnlyNote: String? {
        guard profile.isReadOnly else { return nil }
        return "Read-only connection — a live tail only reads the oplog, so it is allowed here."
    }

    /// The retry the current failure supports, if any.
    var retryAffordance: LiveTailRetry? {
        phase.fault?.retry(hasResumeToken: lastResumeToken != nil)
    }

    /// The event the inspector is showing.
    var selectedEvent: ChangeEvent? {
        guard let selectedEventID else { return nil }
        return events.first { $0.id == selectedEventID }
    }

    // MARK: - Lifecycle

    /// Called from `onAppear`. Deliberately does **not** start the tail (see ``start()``).
    func onAppear() {
        guard !isFixture else { return }
        actions.map { hub in tabID.map { hub.attach(self, to: $0) } }
        startTicker()
        syncChrome()
    }

    /// Called from `onDisappear` and when the tab closes. Kills the cursor and every task.
    func stop() {
        stopRequested = true
        streamTask?.cancel()
        streamTask = nil
        flushTask?.cancel()
        flushTask = nil
        tickTask?.cancel()
        tickTask = nil
        if phase.isRunning { phase = .stopped }
        eventsPerSecond = 0
        eventsThisSecond = 0
        eventsWhilePaused = 0
        runningFilter = nil
        syncChrome()
    }

    // MARK: - Start / stop the stream

    /// Opens a change stream from now.
    func start() {
        guard canStart else { return }
        beginStream(resuming: false)
    }

    /// Opens a change stream, optionally from the last token this tab saw.
    private func beginStream(resuming: Bool) {
        guard !isFixture else { return }
        revalidateFilter()
        guard filterError == nil else { return }

        let pipeline: [BSONDocument]
        do {
            pipeline = try filter.pipeline()
        } catch {
            // Cannot happen — `revalidateFilter` already parsed the same text — but a silently
            // swallowed throw here would be a filter the server never sees.
            filterError = (error as? KalkiError)?.errorDescription ?? String(describing: error)
            return
        }

        streamTask?.cancel()
        stopRequested = false
        sawInvalidate = false
        phase = .starting
        startedAt = Date()
        eventsSinceStart = 0
        eventsThisSecond = 0
        eventsWhilePaused = 0
        eventsPerSecond = 0
        if !resuming { lastResumeToken = nil }
        runningFilter = filter
        runningLooksUpFullDocument = looksUpFullDocument
        startTicker()
        syncChrome()

        let options = watchOptions(resuming: resuming)
        let database = self.database
        let collection = self.collection
        streamTask = Task { [weak self] in
            await self?.consume(database: database, collection: collection, pipeline: pipeline, options: options)
        }
    }

    private func watchOptions(resuming: Bool) -> ChangeStreamWatchOptions {
        ChangeStreamWatchOptions(
            start: (resuming ? lastResumeToken : nil).map { ChangeStreamStart.resumeAfter($0) } ?? .now,
            fullDocument: looksUpFullDocument ? .updateLookup : .default,
            batchSize: Self.batchSize,
            maxAwaitTimeMS: Self.awaitMilliseconds,
            maximumResumeAttempts: 5,
            // The service layer's own buffer sits in front of this model's ring. Sizing it to the
            // ring means a burst is absorbed once rather than twice, and the drop accounting the
            // user sees stays the ring's.
            bufferedEventLimit: min(4_096, max(512, bufferCapacity)),
            showExpandedEvents: false
        )
    }

    /// The consuming loop. The stream is a local, so when this function returns the last strong
    /// reference to it is gone and its termination handler kills the cursor.
    private func consume(
        database: String,
        collection: String,
        pipeline: [BSONDocument],
        options: ChangeStreamWatchOptions
    ) async {
        do {
            let stream = try await session.watch(
                db: database,
                coll: collection,
                pipeline: pipeline,
                options: options
            )
            if Task.isCancelled { return }
            // `watch` has done the topology check and taken the tail's own connection; the
            // aggregate is on the wire. "Streaming" from here is the honest reading — a server
            // that then refuses (permissions, a bad `$match`) moves this to `.failed` below.
            phase = .streaming
            syncChrome()

            for try await event in stream {
                if Task.isCancelled { return }
                ingest(event)
            }
            if Task.isCancelled { return }
            finishWithoutError()
        } catch let error as KalkiError {
            if error == .cancelled || Task.isCancelled { return }
            fail(error)
        } catch {
            if Task.isCancelled { return }
            fail(MongoErrorClassifier.classify(error))
        }
    }

    /// The stream ended without throwing.
    ///
    /// Two very different things look the same from here, and conflating them would be a lie:
    /// an `invalidate` means the namespace went away (a clean end), while a stream that simply
    /// stops is a cursor that was closed underneath us — a dropped connection or a session that
    /// disconnected — and that is a failure the user must be told about.
    private func finishWithoutError() {
        flushNow()
        if sawInvalidate {
            phase = .ended(
                reason: "\(namespace) was dropped or renamed, so the change stream ended."
            )
        } else if stopRequested {
            phase = .stopped
        } else {
            phase = .failed(
                .connectionLost("The server closed the change-stream cursor without an error.")
            )
        }
        eventsPerSecond = 0
        syncChrome()
    }

    private func fail(_ error: KalkiError) {
        flushNow()
        phase = .failed(LiveTailFault.classify(error))
        eventsPerSecond = 0
        syncChrome()
    }

    /// The failure banner's button. Resumes from the last token where that is possible, and
    /// starts clean where it is not — the two are never silently swapped.
    func retry() {
        guard let affordance = retryAffordance else { return }
        switch affordance {
        case .resume:
            beginStream(resuming: true)
        case .restart:
            lastResumeToken = nil
            ring.clear()
            publishBufferCounters()
            events = []
            selectedEventID = nil
            beginStream(resuming: false)
        }
    }

    // MARK: - Pause / resume / clear

    /// Pause freezes the *display*; the cursor stays open and events keep filling the ring. Stop
    /// is the one that closes the cursor.
    func togglePause() {
        switch phase {
        case .streaming:
            phase = .paused
            eventsWhilePaused = 0
        case .paused:
            phase = .streaming
            eventsWhilePaused = 0
            flushNow()
        default:
            return
        }
        syncChrome()
    }

    /// Empties the buffer. Does not touch the cursor.
    func clear() {
        ring.clear()
        events = []
        selectedEventID = nil
        eventsWhilePaused = 0
        clearedAt = Date()
        publishBufferCounters()
        syncChrome()
    }

    /// Resizes the ring. Shrinking counts what it discards as dropped (see ``LiveTailRing``).
    func setBufferCapacity(_ capacity: Int) {
        ring.setCapacity(capacity)
        publishBufferCounters()
        flushNow()
        syncChrome()
    }

    // MARK: - Ingest

    private func ingest(_ event: ChangeEvent) {
        lastResumeToken = event.resumeToken
        ring.append(event)
        eventsSinceStart += 1
        eventsThisSecond += 1
        lastEventAt = Date()
        if event.operation.endsTheStream { sawInvalidate = true }

        if phase == .paused {
            // The ring still advances — pausing the display must not make the tail miss changes —
            // but nothing is republished, so the list the user is reading holds still.
            eventsWhilePaused += 1
            publishBufferCounters()
            return
        }
        scheduleFlush()
    }

    /// Coalesces republication onto ``displayFlushInterval``.
    private func scheduleFlush() {
        guard flushTask == nil else { return }
        let interval = Self.displayFlushInterval
        guard interval > 0 else {
            flushNow()
            return
        }
        flushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.flushTask = nil
            self.flushNow()
        }
    }

    /// Republishes the ring. Also the seam the self-tests use to read the buffer deterministically
    /// rather than racing the beat.
    func flushNow() {
        flushTask?.cancel()
        flushTask = nil
        events = ring.newestFirst
        publishBufferCounters()
        if let selectedEventID, !events.contains(where: { $0.id == selectedEventID }) {
            // The inspected event fell out of the ring. Closing the pane is the truthful move —
            // holding a copy on screen would claim it is still in the buffer.
            self.selectedEventID = nil
        }
        syncChrome()
    }

    private func publishBufferCounters() {
        bufferedCount = ring.count
        droppedCount = ring.droppedCount
        bufferCapacity = ring.capacity
    }

    // MARK: - Ticker

    /// One-hertz clock: advances the relative ages in the rows and closes each events-per-second
    /// bucket. Never touches the network.
    private func startTicker() {
        guard tickTask == nil, !isFixture else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        now = Date()
        eventsPerSecond = phase.isRunning ? Double(eventsThisSecond) : 0
        eventsThisSecond = 0
    }

    // MARK: - Filter

    private func revalidateFilter() {
        do {
            _ = try filter.pipeline()
            filterError = nil
        } catch let error as KalkiError {
            filterError = error.errorDescription
        } catch {
            filterError = String(describing: error)
        }
        syncChrome()
    }

    func toggleOperation(_ operation: ChangeOperation) {
        filter.toggle(operation)
    }

    /// A filter change only reaches the server on the next cursor, so the UI has to say so rather
    /// than pretending the running tail picked it up.
    var filterAppliesOnNextStart: Bool {
        guard phase.isRunning, let runningFilter else { return false }
        return runningFilter != filter || runningLooksUpFullDocument != looksUpFullDocument
    }

    // MARK: - Copy

    func copySelectedEvent() {
        guard let event = selectedEvent else { return }
        Pasteboard.copy(BSONBridge.extendedJSON(event.raw, flavor: .relaxed, pretty: true))
        toasts.success("Copied the change event.")
    }

    /// The `db.<coll>.watch(...)` this tab is running, pasteable into `mongosh` (QRY-7 house rule).
    var mongoshText: String {
        var text = "db.getSiblingDB(\"\(database)\").\(collection).watch("
        let stages = (try? filter.pipeline()) ?? []
        if stages.isEmpty {
            text += "[]"
        } else {
            text += "[" + stages.map { BSONBridge.extendedJSON($0, flavor: .shell, pretty: false) }
                .joined(separator: ", ") + "]"
        }
        if looksUpFullDocument { text += ", { fullDocument: \"updateLookup\" }" }
        return text + ")"
    }

    func copyCommand() {
        // The button is disabled while `filterError` is set (LiveTailView), but the guard stays
        // here too: `mongoshText`'s `try?` is a display fallback for an unparseable filter, not
        // permission to copy a watch() that silently drops the $match and the operation filter
        // while claiming success.
        if let filterError {
            toasts.error("Can't copy the watch command — fix the filter first: \(filterError)")
            return
        }
        Pasteboard.copy(mongoshText)
        toasts.success("Copied the mongosh watch command.")
    }

    // MARK: - Selection

    func select(_ event: ChangeEvent) {
        selectedEventID = selectedEventID == event.id ? nil : event.id
    }

    /// The selected event rendered by the JSON view's own renderer (VIEW-3), so a change event
    /// looks exactly like a document does everywhere else in the app.
    func selectedEventJSON() -> RenderedJSON {
        guard let event = selectedEvent else { return .empty }
        return JSONSyntaxRenderer.render(
            document: event.raw,
            settings: displaySettings,
            characterBudget: Self.inspectorCharacterBudget
        )
    }

    /// A single event carrying a `fullDocument` can be megabytes. The inspector renders a slice
    /// and says so, exactly like the JSON view's VIEW-6 gate.
    static let inspectorCharacterBudget = 40_000

    // MARK: - Snapshot seam

    /// Everything a rasterised state needs, installed without a server.
    struct Fixture {
        var phase: Phase = .stopped
        var events: [ChangeEvent] = []
        /// How many events the ring holds, when that is more than the snapshot pass can draw.
        /// `nil` means "exactly the rows listed", which is true of every state but the overflow
        /// one — a full 2 000-event buffer cannot be rasterised, and claiming 20 next to a drop
        /// count of eighteen thousand would be the kind of quiet contradiction this tab exists
        /// to avoid.
        var bufferedCount: Int?
        var droppedCount = 0
        var bufferCapacity = LiveTailRing.defaultCapacity
        var eventsPerSecond: Double = 0
        var eventsSinceStart = 0
        var eventsWhilePaused = 0
        var filter = LiveTailFilter()
        var filterError: String?
        /// The filter the running cursor was opened with. Defaults to ``filter`` while running,
        /// so the "applies when you restart" note only appears where a state means to show it.
        var runningFilter: LiveTailFilter?
        var selectedEventID: String?
        var startedAt: Date?
        var lastEventAt: Date?
        var clearedAt: Date?
        var now = Date()
        var hasResumeToken = false
    }

    /// Installs a state directly. `ImageRenderer` is synchronous and cannot await a server, so
    /// this is the only way to rasterise the tab's states; the running app never calls it.
    func installFixture(_ fixture: Fixture) {
        isFixture = true
        phase = fixture.phase
        events = fixture.events
        bufferedCount = fixture.bufferedCount ?? fixture.events.count
        droppedCount = fixture.droppedCount
        bufferCapacity = fixture.bufferCapacity
        eventsPerSecond = fixture.eventsPerSecond
        eventsSinceStart = fixture.eventsSinceStart
        eventsWhilePaused = fixture.eventsWhilePaused
        filter = fixture.filter
        filterError = fixture.filterError
        runningFilter = fixture.runningFilter ?? (fixture.phase.isRunning ? fixture.filter : nil)
        runningLooksUpFullDocument = looksUpFullDocument
        selectedEventID = fixture.selectedEventID
        startedAt = fixture.startedAt
        lastEventAt = fixture.lastEventAt
        clearedAt = fixture.clearedAt
        now = fixture.now
        lastResumeToken = fixture.hasResumeToken ? fixture.events.first?.resumeToken : nil
    }

    // MARK: - TabActions

    var tabStatusText: String? {
        switch phase {
        case .stopped:
            return wasCleared ? "Live tail stopped · buffer cleared" : "Live tail stopped"
        case .starting:
            return "Live tail starting on \(namespace)…"
        case .streaming, .paused:
            var parts = [
                statusLabel.lowercased() + " · " + namespace,
                "\(LiveTailFormat.count(bufferedCount))/\(LiveTailFormat.count(bufferCapacity))",
                LiveTailFormat.rate(eventsPerSecond),
            ]
            if droppedCount > 0 { parts.append("\(LiveTailFormat.count(droppedCount)) dropped") }
            return parts.joined(separator: " · ")
        case .ended(let reason):
            return reason
        case .failed(let fault):
            return fault.title
        }
    }

    func supportedTabActions() -> Set<TabAction> { [.refresh] }

    /// ⟳ restarts the tail — the only "refresh" a live view has.
    func performTabAction(_ action: TabAction) {
        guard action == .refresh else { return }
        if phase.isRunning { stop() }
        start()
    }

    private func syncChrome() {
        guard let tabID, let actions else { return }
        actions.synchronize(tab: tabID)
    }
}
