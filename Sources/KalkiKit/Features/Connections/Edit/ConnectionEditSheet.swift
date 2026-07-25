import SwiftUI

// MARK: - Sheet

/// The new/edit connection sheet (CONN-4, design 2d).
///
/// Everything on screen is driven by ``ConnectionEditViewModel``: the connection string is the
/// form rendered, the form is the connection string parsed, and the Test Connection row shows the
/// result of a real probe against whatever is currently typed.
struct ConnectionEditSheet: View {

    @ObservedObject var model: ConnectionEditViewModel

    /// Called when the sheet should go away (already guarded — see ``ConnectionEditViewModel/requestClose()``).
    var dismiss: () -> Void

    /// Renders the failure panel's details disclosure open. Snapshot-only.
    var detailsExpanded: Bool = false

    @Environment(\.connectionEditorStaticRendering) private var isStatic

    /// Sheet width (visual.html §4).
    ///
    /// Narrow rather than wide, deliberately. At 660 the 132 pt label track plus a field column
    /// capped at 520 left ~150 pt of nothing down the right-hand side of every row, and a form that
    /// does not reach its own container's edge reads as broken. At 640 the field column resolves to
    /// 452 pt — inside the measure, with no slack to float in.
    static let width: CGFloat = ConnectionEditMetrics.sheetWidth

    var body: some View {
        stack
        .frame(width: Self.width)
        .background(Theme.sheetBackground)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSheet, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusSheet, style: .continuous)
                .strokeBorder(Color.black.opacity(0.1), lineWidth: Theme.hairline)
        )
        .shadow(
            color: Theme.sheetShadow.color,
            radius: Theme.sheetShadow.radius,
            y: Theme.sheetShadow.y
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.title)
    }

    @ViewBuilder
    private var stack: some View {
        let content = VStack(alignment: .leading, spacing: 0) {
            header
            stringSection
            noticeSection
            tabStrip
            formSection
            footer
        }

        if isStatic {
            // Snapshots take the sheet's ideal height so a tall tab is shown in full rather than
            // bleeding over the footer; on screen the form scrolls inside a fixed sheet instead.
            content.fixedSize(horizontal: false, vertical: true)
        } else {
            content
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: Theme.gapInline) {
            Text(model.title)
                .font(Theme.sheetTitle)
                .foregroundColor(Theme.textPrimary)

            Circle()
                .fill(Theme.color(for: model.form.colorTag))
                .frame(width: 9, height: 9)
                .accessibilityLabel("Color \(model.form.colorTag.title)")

            if let badge = EnvBadge(rawEnvironment: model.form.environment.rawValue) {
                badge
            }

            Spacer(minLength: Theme.gapInline)

            if let hint = Shortcuts.display(for: .closeTab) {
                Text("\(hint) to cancel")
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                    .accessibilityLabel("Press \(KeyHint.spoken(hint)) to cancel")
            }
        }
        .padding(.horizontal, Theme.padSheet)
        .padding(.top, Theme.padSheet)
    }

    // MARK: Connection string

    private var stringSection: some View {
        ConnectionStringField(
            text: model.connectionStringBinding,
            errorMessage: model.connectionStringError?.message,
            caretOffset: model.connectionStringErrorPosition
        )
        .padding(.horizontal, Theme.padSheet)
        .padding(.top, Theme.gapRow)
    }

    // MARK: Tabs

    private var tabStrip: some View {
        ConnectionEditTabStrip(selection: $model.tab)
            .padding(.horizontal, Theme.padSheet)
            .padding(.top, Theme.gapRow)
    }

    @ViewBuilder
    private var formSection: some View {
        let form = ConnectionEditTabContent(model: model)
            .padding(Theme.padSheet)

        if isStatic {
            // `ImageRenderer` rasterises a `ScrollView` as an empty box, so snapshots lay the
            // same content out directly. Nothing else about the section changes.
            form.frame(minHeight: ConnectionEditMetrics.tabBodyMinHeight, alignment: .topLeading)
        } else {
            ScrollView(.vertical) { form }
                .frame(
                    minHeight: ConnectionEditMetrics.tabBodyMinHeight,
                    maxHeight: ConnectionEditMetrics.tabBodyMaxHeight
                )
        }
    }

    // MARK: Notices (CONN-1)

    /// Advisory only — neither notice disables Save.
    ///
    /// A duplicate endpoint is usually a mistake (you saved the same server twice because you
    /// could not see the first one) but sometimes deliberate (read-only beside read-write), so it
    /// warns and steps aside. A name collision is resolved automatically; this says so up front,
    /// because a rename the user only discovers afterwards in the sidebar is worse than the
    /// collision.
    ///
    /// Sits under the connection string rather than in its own divided strip above the footer:
    /// both notices are about the connection as a whole, not about the tab you happen to be on,
    /// and the strip was one of the two false footers this sheet used to have.
    @ViewBuilder
    private var noticeSection: some View {
        if let existing = model.duplicateOfExistingProfile {
            banner(
                tone: .warning,
                text: "“\(existing.name)” already points at this server.",
                action: isStatic ? nil : ("Edit existing", { ConnectionEditorPresenter.shared.edit(existing) })
            )
        } else if let notice = model.nameCollisionNotice {
            banner(tone: .neutral, text: notice, action: nil)
        }
    }

    private func banner(
        tone: MessageTone,
        text: String,
        action: (title: String, run: () -> Void)?
    ) -> some View {
        MessageBanner(
            tone: tone,
            text: text,
            retryTitle: action?.title ?? "",
            retry: action?.run
        )
        .padding(.horizontal, Theme.padSheet)
        .padding(.top, Theme.gapRow)
    }

    // MARK: Footer

    /// One footer, not two (visual.html §4).
    ///
    /// *Test Connection* used to sit in its own divided strip directly above this bar, which read
    /// as a second footer and put the test's result a full band away from the button that produced
    /// it. Here the test is what it always was — a secondary action — so it takes the leading edge,
    /// its result lands immediately beside it, and Cancel/Save keep the trailing edge.
    private var footer: some View {
        VStack(alignment: .leading, spacing: Theme.gapRow) {
            // A failure is a wrapped paragraph with a disclosure and a Retry, not a badge. Squeezed
            // into the gap between Test Connection and Cancel it wraps to five lines; on its own
            // line it reads in two. This is still one footer — one band, one divider, the buttons
            // on the line they have always been on.
            if model.test.isFailure {
                ConnectionTestResultView(
                    state: model.test,
                    cancel: { model.cancelTest() },
                    retry: { model.runTest() },
                    detailsExpanded: detailsExpanded
                )
            }

            actionLine
        }
        .padding(.horizontal, Theme.padSheet)
        .padding(.vertical, Theme.gapRow)
        .frame(maxWidth: .infinity)
        .background(Theme.sheetFooterBackground)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.borderStrongWarm).frame(height: Theme.hairline)
        }
        .overlay(alignment: .leading) {
            // ⌘W closes the sheet through the same unsaved-changes guard as Cancel.
            if !isStatic {
                Button("Close") { dismiss() }
                    .keyboardShortcut("w", modifiers: .command)
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
    }

    /// Secondary action and its result on the left, primary actions on the right.
    private var actionLine: some View {
        HStack(spacing: Theme.gapInline) {
            ConnectionTestButton(
                isEnabled: model.canTest,
                disabledReason: model.testBlockedReason,
                run: { model.runTest() }
            )

            // Idle draws nothing, and the two compact outcomes — the in-flight chip and the success
            // pill — land right beside the button that produced them.
            if !model.test.isFailure {
                ConnectionTestResultView(
                    state: model.test,
                    cancel: { model.cancelTest() },
                    retry: { model.runTest() }
                )
            }

            Spacer(minLength: Theme.gapInline)

            if isStatic {
                staticButton("Cancel", accent: false)
                staticButton("Save", accent: true, hint: Shortcuts.display(for: .save))
            } else {
                Button("Cancel") { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .help("Close without saving")

                AccentButton("Save", command: .save, help: model.saveBlockedReason ?? "Save this connection") {
                    if model.save() { dismiss() }
                }
                .disabled(!model.canSave)
                .keyboardShortcut("s", modifiers: .command)
            }
        }
    }

    private func staticButton(_ title: String, accent: Bool, hint: String? = nil) -> some View {
        HStack(spacing: Theme.gapTight) {
            Text(title)
                .font(accent ? Theme.controlStrong : Theme.control)
                .foregroundColor(accent ? .white : Theme.textPrimarySoft)
            if let hint {
                Text(hint)
                    .font(Theme.keyHintFont)
                    .foregroundColor(Color.white.opacity(0.75))
            }
        }
        // Mirrors `AccentButton` / `SecondaryButtonStyle` so the snapshot buttons are the same
        // size as the live ones. `fixedSize` keeps them out of the footer's flexible middle.
        .fixedSize()
        .padding(.horizontal, accent ? 14 : 12)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                .fill(accent ? Theme.accent : Theme.contentBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                .strokeBorder(accent ? Color.clear : Theme.inputBorder, lineWidth: accent ? 0 : Theme.hairline)
        )
        .opacity(accent && !model.canSave ? 0.4 : 1)
    }
}

// MARK: - Host

/// Wraps the sheet in its presentation lifecycle: builds the view model once, routes every close
/// route (Cancel, Esc, ⌘W) through the unsaved-changes guard (STATE-9).
struct ConnectionEditSheetHost: View {

    let request: ConnectionEditRequest
    var onDismiss: () -> Void

    @StateObject private var model: ConnectionEditViewModel

    init(request: ConnectionEditRequest, onDismiss: @escaping () -> Void) {
        self.request = request
        self.onDismiss = onDismiss
        _model = StateObject(wrappedValue: ConnectionEditViewModel(request: request))
    }

    var body: some View {
        ConnectionEditSheet(model: model) {
            Task {
                if await model.requestClose() { onDismiss() }
            }
        }
        .padding(ConnectionEditMetrics.scrimInset)
        .background(Theme.sheetScrim.opacity(0.001))
    }
}

// MARK: - Presentation

private struct ConnectionEditSheetModifier: ViewModifier {

    @ObservedObject private var presenter = ConnectionEditorPresenter.shared

    /// Identity of this host, so exactly one window presents the shared request (the editor is a
    /// singleton presenter, and every Kalki window attaches this modifier).
    @State private var hostID = UUID()
    @State private var window: NSWindow?

    func body(content: Content) -> some View {
        content
            .background(WindowReader { window = $0 })
            .onAppear { presenter.registerHost(hostID) }
            .onDisappear { presenter.unregisterHost(hostID) }
            .onChange(of: presenter.request?.id) { _, _ in
                presenter.claim(host: hostID, isKeyWindow: window?.isKeyWindow ?? false)
            }
            .sheet(item: sheetItem) { request in
                ConnectionEditSheetHost(request: request) {
                    presenter.dismiss()
                }
            }
    }

    /// The request, but only for the window that claimed it.
    private var sheetItem: Binding<ConnectionEditRequest?> {
        Binding(
            get: { presenter.presentingHost == hostID ? presenter.request : nil },
            set: { if $0 == nil { presenter.dismiss() } }
        )
    }
}

/// Reads the `NSWindow` a SwiftUI view landed in — needed to tell which window is key when the
/// shared editor request appears.
private struct WindowReader: NSViewRepresentable {

    var onResolve: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { onResolve(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onResolve(nsView.window) }
    }
}

extension View {
    /// Hosts the connection editor for this window. Attach once per window root; every screen
    /// then opens it with `ConnectionEditorPresenter.shared.newConnection()` / `.edit(profile)`.
    func connectionEditSheet() -> some View {
        modifier(ConnectionEditSheetModifier())
    }
}

// MARK: - Previews

#Preview("Edit connection — Authentication") {
    let profile = ConnectionProfile(
        name: "acme-staging",
        uri: MongoURI.parse(
            "mongodb+srv://app_rw@db-stg.acme.io/?replicaSet=rs0&readPreference=secondaryPreferred"
        ) ?? ConnectionForm.defaultURI,
        environment: .staging
    )
    return ConnectionEditSheetHost(
        request: ConnectionEditRequest(profile: profile),
        onDismiss: {}
    )
    .padding(ConnectionEditMetrics.scrimInset)
    .background(Theme.sheetScrim)
}
