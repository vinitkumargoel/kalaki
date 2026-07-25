import SwiftUI

// MARK: - Layout

/// Layout constants for the Live Tail tab. Colours, fonts and row heights stay in ``Theme``.
///
/// Spacing is not decided here. Every band in this file — the header, the filter strip, the table
/// header and the event rows — insets by ``Theme/gutter``, so they share one left edge down the
/// window (visual.html §2.2). The table used to inset by 10 while the strips above it used 16,
/// which is exactly the wobbling edge that token exists to prevent.
enum LiveTailLayout {
    /// Age column. Four characters of mono (`59m`, `now`) plus breathing room.
    static let ageColumnWidth: CGFloat = 40
    /// Operation-badge column, sized for the widest pill (`INVALIDATE`).
    static let badgeColumnWidth: CGFloat = 84
    /// Document-key column. A 24-character ObjectId in mono measures about 166 pt, so this holds
    /// one whole and still leaves the change column — the one carrying `old → new`, and the only
    /// column whose content has no upper bound — the rest of the row (visual.html §7.1).
    static let keyColumnWidth: CGFloat = 190
    /// Buffer-fill meter.
    static let meterWidth: CGFloat = 68
    static let meterHeight: CGFloat = 5
    /// Height the event inspector occupies under the list.
    static let inspectorHeight: CGFloat = 240
    /// Rows drawn eagerly by the snapshot pass, which has no scroll viewport.
    static let staticRowLimit = 14
}

/// How each operation is coloured.
///
/// Burnt orange carries removals (`delete`, `drop`, `dropDatabase`). That is the app's error and
/// attention tone (PRD §3.1); it is deliberately **not** the destructive red, which stays reserved
/// for buttons that are about to destroy data. Reporting that somebody else deleted a document is
/// attention, not intent.
enum LiveTailOperationStyle {

    @MainActor
    static func colors(for operation: ChangeOperation) -> (foreground: Color, background: Color, border: Color) {
        switch operation {
        case .insert:
            return (Theme.successText, Theme.successBackground, Theme.successBorder)
        case .update:
            return (Theme.accentDark, Theme.accentTint, Theme.accentRowBorder)
        case .replace, .rename, .invalidate:
            return (Theme.warningText, Theme.warningBackground, Theme.warningBorder)
        case .delete, .drop, .dropDatabase:
            return (Theme.errorText, Theme.errorBackground, Theme.errorBorder)
        case .other:
            // An event type newer than this build. Neutral rather than guessed at.
            return (Theme.textSecondary, Theme.chipBackground, Theme.borderMid)
        }
    }
}

/// The operation pill.
///
/// Shaped exactly like ``OutlineBadge`` — same font, padding and radius — but tinted per
/// operation, which that component does not offer. See the handoff note in the module header.
struct LiveTailOperationBadge: View {

    let operation: ChangeOperation
    /// Renders unselected filter chips flat, so a toggled-off type reads as off at a glance.
    var muted = false

    var body: some View {
        let colors = LiveTailOperationStyle.colors(for: operation)
        Text(LiveTailOperationLabel.badge(operation))
            .font(Theme.badgeSmall)
            .foregroundColor(muted ? Theme.textTertiary : colors.foreground)
            .lineLimit(1)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusBadgeSmall, style: .continuous)
                    .fill(muted ? Theme.chipBackground : colors.background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusBadgeSmall, style: .continuous)
                    .strokeBorder(muted ? Theme.borderMid : colors.border, lineWidth: Theme.hairline)
            )
            .accessibilityLabel(LiveTailOperationLabel.spoken(operation))
    }
}

// MARK: - Tab

/// The Live Tail tab: a change stream on one collection, rendered newest-first through a bounded
/// ring buffer (GAPS §4a).
struct LiveTailView: View {

    @StateObject private var model: LiveTailModel

    /// `ImageRenderer` gives a `ScrollView` no viewport and rasterises AppKit editors as a hazard
    /// bar, so the snapshot pass stacks the same sections eagerly and draws fields as static text.
    /// Only the containers differ; every pixel of chrome is the same code.
    private let staticRendering: Bool

    init(context: TabContext) {
        _model = StateObject(wrappedValue: LiveTailModel(context: context))
        staticRendering = false
    }

    /// Direct initialiser for snapshots, previews and self-tests.
    init(model: LiveTailModel, staticRendering: Bool = false) {
        _model = StateObject(wrappedValue: model)
        self.staticRendering = staticRendering
    }

    var body: some View {
        VStack(spacing: 0) {
            LiveTailHeaderView(model: model)
            Divider().overlay(Theme.borderStrong)
            LiveTailFilterBar(model: model, staticRendering: staticRendering)
            Divider().overlay(Theme.borderStrong)
            notices
            content
                // A floor under the list so opening the inspector at the window's minimum size
                // (Theme.minWindowWidth x Theme.minWindowHeight) squeezes the inspector first,
                // not the list the user was just reading down to nothing.
                .frame(minHeight: Theme.rowHeight * 3)
            if model.selectedEvent != nil {
                Divider().overlay(Theme.borderStrong)
                LiveTailInspector(model: model, staticRendering: staticRendering)
            }
        }
        .background(Theme.contentBackground)
        .onAppear { model.onAppear() }
        .onDisappear { model.stop() }
        .appAction(.refresh, enabled: !model.phase.isRunning || model.canStop) {
            model.performTabAction(.refresh)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Live tail of \(model.namespace), \(model.statusLabel)")
    }

    // MARK: Notices

    @ViewBuilder
    private var notices: some View {
        let hasNotice = model.dropNotice != nil
            || model.readOnlyNote != nil
            || model.filterAppliesOnNextStart
            || model.phase.fault != nil
            || model.endedReason != nil

        if hasNotice {
            VStack(alignment: .leading, spacing: Theme.gapInline) {
                if let fault = model.phase.fault {
                    LiveTailFaultBanner(model: model, fault: fault)
                }
                if let reason = model.endedReason {
                    MessageBanner(
                        tone: .warning,
                        text: reason,
                        retryTitle: "Start a new tail",
                        retry: { model.start() }
                    )
                }
                if let drop = model.dropNotice {
                    MessageBanner(
                        tone: .warning,
                        text: drop,
                        detail: "Kalki keeps a fixed number of events so a busy collection cannot "
                            + "exhaust memory. Raise the buffer size, or narrow the filter so "
                            + "fewer events arrive."
                    )
                }
                if model.filterAppliesOnNextStart {
                    MessageBanner(
                        tone: .neutral,
                        text: "The filter changed. The running tail still uses the one it was "
                            + "started with — stop and start it to apply the new filter."
                    )
                }
                if let note = model.readOnlyNote {
                    MessageBanner(tone: .neutral, text: note)
                }
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.vertical, Theme.gapInline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.contentBackgroundAlt)
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .stopped where model.events.isEmpty:
            EmptyStateView(
                icon: "dot.radiowaves.left.and.right",
                title: model.wasCleared ? "Buffer cleared" : "Live Tail is stopped",
                message: model.wasCleared
                    ? "Nothing is buffered and no cursor is open. Start the tail to watch "
                        + "\(model.namespace) again."
                    : "Start the tail to watch every insert, update, replace and delete on "
                        + "\(model.namespace) as it happens. Nothing is read from the server "
                        + "until you do.",
                cta: .init("Start Live Tail") { model.start() },
                footnote: model.filter.summary.map { "Filter: \($0)" }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .starting where model.events.isEmpty:
            VStack(alignment: .leading, spacing: Theme.gapRow) {
                Text("Opening a change stream on \(model.namespace)…")
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondary)
                SkeletonRows(shape: .list, rows: 6)
            }
            .padding(Theme.gutter)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

        case .streaming where model.events.isEmpty, .paused where model.events.isEmpty:
            EmptyStateView(
                icon: "waveform",
                title: "Waiting for the first change",
                message: "The change stream is open on \(model.namespace). Nothing has been "
                    + "written since it started — a change stream only reports what happens from "
                    + "now on.",
                footnote: model.filter.summary.map { "Filter: \($0)" }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .failed where model.events.isEmpty:
            // The fault banner above already carries the message and the retry; a second copy
            // here would be noise, so the space says what state the buffer is in instead.
            EmptyStateView(
                icon: "exclamationmark.triangle",
                title: "No changes were captured",
                message: "The tail stopped before it delivered any events."
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        default:
            LiveTailEventList(model: model, staticRendering: staticRendering)
        }
    }
}

// MARK: - Header

/// Namespace, status, throughput, buffer meter and the Start / Pause / Clear controls.
private struct LiveTailHeaderView: View {

    @ObservedObject var model: LiveTailModel

    var body: some View {
        // The status line belongs to the title row above it rather than being a second band, so
        // it sits a `gapLabel` under it — clearly tighter than the gap between any two controls.
        VStack(alignment: .leading, spacing: Theme.gapLabel) {
            HStack(spacing: Theme.gapInline) {
                Text(model.namespace)
                    .font(Theme.title)
                    .foregroundColor(Theme.textPrimary)

                if let badge = EnvBadge(rawEnvironment: model.profile.environment.rawValue) {
                    badge
                }
                if model.profile.isReadOnly { ReadOnlyBadge() }

                statusPill

                Spacer(minLength: Theme.gapInline)

                bufferMeter

                Button("Copy watch") { model.copyCommand() }
                    .buttonStyle(.kalkiQuiet)
                    .disabled(model.filterError != nil)
                    .help(
                        model.filterError.map { "Fix the filter first: \($0)" }
                            ?? "Copy the mongosh watch() command this tab is running"
                    )

                Button("Clear") { model.clear() }
                    .buttonStyle(.kalkiQuiet)
                    .disabled(!model.canClear)
                    .help(
                        model.canClear
                            ? "Empty the buffer. The cursor stays open."
                            : "There is nothing buffered to clear."
                    )

                Button(model.phase == .paused ? "Resume" : "Pause") { model.togglePause() }
                    .buttonStyle(.kalkiSecondary)
                    .disabled(!model.canPause)
                    .help(
                        model.canPause
                            ? "Freeze the list without closing the cursor. Events keep arriving "
                                + "into the buffer."
                            : "Pause is available while the tail is streaming."
                    )

                startStopButton
            }

            HStack(spacing: Theme.gapLabel) {
                Text(model.statusDetail)
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let age = model.lastEventAgeText {
                    Text("· last change \(age)")
                        .font(Theme.caption)
                        .foregroundColor(Theme.textTertiary)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, Theme.gutter)
        .padding(.vertical, Theme.gapInline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.toolbarBackground)
    }

    private var statusPill: some View {
        HStack(spacing: Theme.gapTight) {
            StatusDot(model.statusState, size: Theme.statusDotSizeSmall)
            Text(model.statusLabel)
                .font(Theme.badge)
                .foregroundColor(Theme.textSecondary)
            if model.phase.isRunning {
                Text(LiveTailFormat.rate(model.eventsPerSecond))
                    .font(Theme.monoTiny)
                    .foregroundColor(Theme.textSecondarySoft)
            }
        }
        .padding(.horizontal, Theme.stepChip)
        .padding(.vertical, Theme.stepMicro)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusBadge, style: .continuous)
                .fill(Theme.chipBackground)
        )
        .help("\(model.statusLabel). \(model.statusDetail)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Status: \(model.statusLabel). \(model.statusDetail)")
    }

    private var bufferMeter: some View {
        VStack(alignment: .trailing, spacing: Theme.stepMicro) {
            Text("\(LiveTailFormat.count(model.bufferedCount)) / \(LiveTailFormat.count(model.bufferCapacity))")
                .font(Theme.monoTiny)
                .foregroundColor(model.droppedCount > 0 ? Theme.warningText : Theme.textSecondarySoft)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.segmentedBackground)
                    Capsule()
                        .fill(model.droppedCount > 0 ? Theme.warningDot : Theme.accent)
                        .frame(width: proxy.size.width * fillFraction)
                }
            }
            .frame(width: LiveTailLayout.meterWidth, height: LiveTailLayout.meterHeight)
        }
        .frame(width: LiveTailLayout.meterWidth)
        .help(
            model.droppedCount > 0
                ? "\(LiveTailFormat.count(model.droppedCount)) events have been dropped to keep "
                    + "the buffer at \(LiveTailFormat.count(model.bufferCapacity))."
                : "Events buffered out of the \(LiveTailFormat.count(model.bufferCapacity)) cap."
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Buffer \(LiveTailFormat.count(model.bufferedCount)) of "
            + "\(LiveTailFormat.count(model.bufferCapacity))"
        )
    }

    private var fillFraction: CGFloat {
        guard model.bufferCapacity > 0 else { return 0 }
        return min(1, CGFloat(model.bufferedCount) / CGFloat(model.bufferCapacity))
    }

    @ViewBuilder
    private var startStopButton: some View {
        if model.canStop {
            Button("Stop") { model.stop() }
                .buttonStyle(.kalkiSecondary)
                .help("Close the change stream and release its cursor on the server.")
        } else {
            Button("Start Live Tail") { model.start() }
                .buttonStyle(.kalkiAccent)
                .disabled(!model.canStart)
                .help(model.startHelp)
        }
    }
}

// MARK: - Filter bar

/// The server-side `$match` and the operation-type toggles.
private struct LiveTailFilterBar: View {

    @ObservedObject var model: LiveTailModel
    let staticRendering: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapInline) {
            HStack(spacing: Theme.gapInline) {
                SectionLabel("FILTER", trailingNote: "— applied by the server, not by Kalki")

                matchField
                    .frame(maxWidth: .infinity)

                Toggle("Full document", isOn: $model.looksUpFullDocument)
                    .toggleStyle(.checkbox)
                    .font(Theme.control)
                    .help(
                        "Ask the server to attach the whole document to update events "
                        + "(fullDocument: \"updateLookup\"). Costs one extra read per update."
                    )

                bufferPicker
            }

            HStack(spacing: Theme.gapInline) {
                ForEach(ChangeOperation.filterable, id: \.serverValue) { operation in
                    Button {
                        model.toggleOperation(operation)
                    } label: {
                        LiveTailOperationBadge(
                            operation: operation,
                            muted: !model.filter.operations.contains(operation)
                        )
                    }
                    .buttonStyle(.plain)
                    .help(
                        model.filter.operations.contains(operation)
                            ? "\(LiveTailOperationLabel.spoken(operation)) events are reported. "
                                + "Click to exclude them server-side."
                            : "\(LiveTailOperationLabel.spoken(operation)) events are excluded by "
                                + "the server. Click to include them."
                    )
                    .accessibilityLabel(
                        "\(LiveTailOperationLabel.spoken(operation)) events, "
                        + (model.filter.operations.contains(operation) ? "included" : "excluded")
                    )
                }
                Spacer(minLength: 0)
            }

            if let error = model.filterError {
                Text(error)
                    .font(Theme.caption)
                    .foregroundColor(Theme.errorText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Theme.gutter)
        .padding(.vertical, Theme.gapInline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.tabStripBackground)
    }

    @ViewBuilder
    private var matchField: some View {
        if staticRendering {
            // `ImageRenderer` cannot rasterise an AppKit field editor, so the snapshot draws the
            // chrome around static text. It goes through `kalkiField` rather than restating the
            // field's insets, so the snapshot cannot drift away from the editor it stands in for.
            Text(model.filter.matchText.isEmpty ? Self.placeholder : model.filter.matchText)
                .foregroundColor(model.filter.matchText.isEmpty ? Theme.textTertiary : Theme.textPrimarySoft)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .kalkiField(mono: true, invalid: model.filterError != nil)
        } else {
            TextField(Self.placeholder, text: $model.filter.matchText)
                .kalkiField(mono: true, invalid: model.filterError != nil)
                .accessibilityLabel("Change-stream match filter")
                .help(
                    "A $match applied to the change *event*, so the fields available are "
                    + "fullDocument.*, updateDescription.updatedFields.*, documentKey.* and ns.*."
                )
        }
    }

    private static let placeholder = "{ \"fullDocument.status\": \"paid\" }"

    private var bufferPicker: some View {
        Picker("", selection: bufferBinding) {
            ForEach(LiveTailRing.offeredCapacities, id: \.self) { capacity in
                Text("\(LiveTailFormat.count(capacity)) events").tag(capacity)
            }
        }
        .labelsHidden()
        .frame(width: 132)
        .font(Theme.control)
        .help(
            "How many events the ring buffer holds. Once it is full the oldest are dropped and "
            + "the count of dropped events is shown."
        )
        .accessibilityLabel("Buffer size")
    }

    private var bufferBinding: Binding<Int> {
        Binding(
            get: { model.bufferCapacity },
            set: { model.setBufferCapacity($0) }
        )
    }
}

// MARK: - Failure banner

/// The four failures a live tail has to speak about, each with the retry that actually helps.
private struct LiveTailFaultBanner: View {

    @ObservedObject var model: LiveTailModel
    let fault: LiveTailFault

    /// `nil` where retrying could only fail the same way — a tail against a standalone will never
    /// work, and a button that cannot help is the hanging spinner wearing a different hat.
    private var retryAction: (() -> Void)? {
        guard model.retryAffordance != nil else { return nil }
        return { model.retry() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapInline) {
            MessageBanner(
                tone: .error,
                text: fault.title,
                detail: fault.detail,
                retryTitle: model.retryAffordance?.title ?? "Retry",
                retry: retryAction
            )
            Text(fault.message)
                .font(Theme.caption)
                .foregroundColor(Theme.errorTextSoft)
                .fixedSize(horizontal: false, vertical: true)
                // Indented to the banner's own text column, so the detail reads as belonging to
                // the failure above it rather than starting a new thought at the band edge.
                .padding(.leading, Theme.gutterTight)
        }
    }
}

// MARK: - Event list

/// Newest-first rows. Virtualised in the app; stacked and clipped for the snapshot pass.
private struct LiveTailEventList: View {

    @ObservedObject var model: LiveTailModel
    let staticRendering: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
            if staticRendering {
                // `ImageRenderer` gives this no scroll viewport, so the snapshot pass stacks a
                // bounded number of rows eagerly — a `VStack` is correct here, not a defect.
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .top) {
                        VStack(spacing: 0) { rowViews(limit: LiveTailLayout.staticRowLimit) }
                    }
                    .clipped()
            } else {
                // `rowViews` must be `LazyVStack`'s direct child. Wrapping it in another `VStack`
                // here (as the static branch above does on purpose) would make this whole list a
                // single eager child again, instantiating every buffered row — up to 50,000 of
                // them — on every render instead of just the ones in the viewport.
                ScrollView {
                    LazyVStack(spacing: 0) { rowViews(limit: nil) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Below the last row, the off-white empty tone rather than the rows' own white
        // (visual.html §8): a large field of pure #FFFFFF under a #FDFDFC-striped table reads as
        // a rendering fault, and a tail with four events in it is mostly that field.
        .background(Theme.contentBackgroundAlt)
    }

    private var header: some View {
        HStack(spacing: Theme.gapInline) {
            Text("AGE")
                .frame(width: LiveTailLayout.ageColumnWidth, alignment: .trailing)
            Text("OP")
                .frame(width: LiveTailLayout.badgeColumnWidth, alignment: .leading)
            Text("DOCUMENT")
                .frame(width: LiveTailLayout.keyColumnWidth, alignment: .leading)
            Text("WHAT CHANGED")
            Spacer(minLength: 0)
        }
        .font(Theme.sectionLabel)
        .foregroundColor(Theme.textTertiary)
        .padding(.horizontal, Theme.gutter)
        .frame(height: Theme.headerRowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.tableHeaderBackground)
        .accessibilityHidden(true)
    }

    /// A bare `ForEach` — deliberately not wrapped in a container of its own. `LazyVStack` only
    /// defers materialising subviews that are its *direct* children, so this must splice straight
    /// into whatever stack calls it (`LazyVStack` in the live path, `VStack` in the static one)
    /// rather than eagerly building every buffered row on every render.
    @ViewBuilder
    private func rowViews(limit: Int?) -> some View {
        let visible = limit.map { Array(model.events.prefix($0)) } ?? model.events
        ForEach(visible) { event in
            LiveTailEventRow(
                event: event,
                settings: model.displaySettings,
                now: model.now,
                isSelected: model.selectedEventID == event.id,
                isStriped: LiveTailBanding.isStriped(for: event)
            ) {
                model.select(event)
            }
            Rectangle()
                .fill(Theme.borderHairline)
                .frame(height: Theme.hairline)
        }
    }
}

/// One change: age, operation pill, document key, and one line of what changed.
private struct LiveTailEventRow: View {

    let event: ChangeEvent
    let settings: DisplaySettings
    let now: Date
    let isSelected: Bool
    let isStriped: Bool
    let select: () -> Void

    private var ageText: String {
        guard let moment = event.wallTime ?? event.clusterTime?.date else { return "—" }
        return LiveTailFormat.age(now.timeIntervalSince(moment))
    }

    private var keyText: String { LiveTailSummary.keyText(for: event, settings: settings) }
    private var summaryText: String { LiveTailSummary.text(for: event, settings: settings) }

    var body: some View {
        Button(action: select) {
            HStack(spacing: Theme.gapInline) {
                Text(ageText)
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.textTertiary)
                    .frame(width: LiveTailLayout.ageColumnWidth, alignment: .trailing)

                LiveTailOperationBadge(operation: event.operation)
                    .frame(width: LiveTailLayout.badgeColumnWidth, alignment: .leading)

                Text(keyText)
                    .font(Theme.dataFont())
                    .foregroundColor(Theme.color(for: LiveTailSummary.keyColorToken(for: event)))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: LiveTailLayout.keyColumnWidth, alignment: .leading)

                Text(summaryText)
                    .font(Theme.dataFont())
                    .foregroundColor(Theme.textPrimarySoft)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.gutter)
            .frame(height: Theme.rowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Click to show the whole change event as JSON.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(LiveTailOperationLabel.spoken(event.operation)) \(ageText), "
            + "\(keyText), \(summaryText)"
        )
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private var rowBackground: some View {
        if isSelected {
            Rectangle().fill(Theme.accentRowTint)
        } else if isStriped {
            Rectangle().fill(Theme.treeRowStripe)
        } else {
            Rectangle().fill(Theme.contentBackground)
        }
    }
}

// MARK: - Inspector

/// The selected event, rendered by the JSON view's own renderer rather than a second one.
private struct LiveTailInspector: View {

    @ObservedObject var model: LiveTailModel
    let staticRendering: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.gapInline) {
                SectionLabel("CHANGE EVENT")
                if let event = model.selectedEvent {
                    LiveTailOperationBadge(operation: event.operation)
                    Text(event.resumeToken.shortDescription)
                        .font(Theme.monoTiny)
                        .foregroundColor(Theme.textTertiary)
                        .help("The event's resume token — the position this tail can be re-opened at.")
                }
                Spacer(minLength: 0)
                Button("Copy") { model.copySelectedEvent() }
                    .buttonStyle(.kalkiQuiet)
                    .help("Copy the whole change event as extended JSON")
                Button {
                    model.selectedEventID = nil
                } label: {
                    Image(systemName: "xmark").font(Theme.monoTiny)
                }
                .buttonStyle(.kalkiQuiet)
                .help("Close the event inspector")
                .accessibilityLabel("Close the event inspector")
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.vertical, Theme.gapInline)
            .background(Theme.toolbarBackground)

            Group {
                if staticRendering {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay(alignment: .topLeading) { lines }
                        .clipped()
                } else {
                    ScrollView([.vertical, .horizontal]) { lines }
                }
            }
            // A cap, not a fixed size: at the app's minimum window size there is not always
            // 240 pt to give, and a rigid `height:` here used to win over the list's own
            // `maxHeight: .infinity`, squeezing it to zero (Finding: rigid inspector frame).
            // `maxHeight` lets the layout shrink this instead, once the list above has taken the
            // floor reserved for it.
            .frame(maxHeight: LiveTailLayout.inspectorHeight)
            .background(Theme.contentBackground)
        }
    }

    private var lines: some View {
        let rendered = model.selectedEventJSON()
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(rendered.lines) { line in
                JSONLineView(line: line, highlights: [])
            }
            if rendered.isTruncated {
                Text(
                    "Event truncated at \(LiveTailModel.inspectorCharacterBudget) characters — "
                    + "use Copy for the whole event."
                )
                .font(Theme.caption)
                .foregroundColor(Theme.textTertiary)
                .padding(.top, Theme.gapInline)
            }
        }
        // The JSON body takes the same edge as the inspector's own header strip, so the first
        // character of the event lines up with the CHANGE EVENT label above it.
        .padding(Theme.gutter)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}

// MARK: - Model conveniences used by the view

extension LiveTailModel {
    /// The `invalidate` reason, when the stream ended because the namespace went away.
    var endedReason: String? {
        if case .ended(let reason) = phase { return reason }
        return nil
    }
}
