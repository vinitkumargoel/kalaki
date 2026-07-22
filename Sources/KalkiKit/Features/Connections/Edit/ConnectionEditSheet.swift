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

    /// Sheet body width from the design (720 pt card minus its 30 pt scrim padding).
    static let width: CGFloat = 660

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
            tabStrip
            formSection
            testSection
            duplicateSection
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
        HStack(spacing: Theme.spacing10) {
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

            Spacer(minLength: Theme.spacing8)

            if let hint = Shortcuts.display(for: .closeTab) {
                Text("\(hint) to cancel")
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                    .accessibilityLabel("Press \(KeyHint.spoken(hint)) to cancel")
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
    }

    // MARK: Connection string

    private var stringSection: some View {
        ConnectionStringField(
            text: model.connectionStringBinding,
            errorMessage: model.connectionStringError?.message,
            caretOffset: model.connectionStringErrorPosition
        )
        .padding(.horizontal, 18)
        .padding(.top, 12)
    }

    // MARK: Tabs

    private var tabStrip: some View {
        ConnectionEditTabStrip(selection: $model.tab)
            .padding(.horizontal, 18)
            .padding(.top, 14)
    }

    @ViewBuilder
    private var formSection: some View {
        let form = ConnectionEditTabContent(model: model)
            .padding(.horizontal, 18)
            .padding(.vertical, 16)

        if isStatic {
            // `ImageRenderer` rasterises a `ScrollView` as an empty box, so snapshots lay the
            // same content out directly. Nothing else about the section changes.
            form.frame(minHeight: 208, alignment: .topLeading)
        } else {
            ScrollView(.vertical) { form }
                .frame(minHeight: 208, maxHeight: 320)
        }
    }

    // MARK: Test row

    private var testSection: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
            ConnectionTestRow(
                state: model.test,
                isEnabled: model.canTest,
                disabledReason: model.testBlockedReason,
                run: { model.runTest() },
                cancel: { model.cancelTest() },
                detailsExpanded: detailsExpanded
            )
            .padding(.vertical, 12)
        }
        .padding(.horizontal, 18)
    }

    // MARK: Duplicates (CONN-1)

    /// Advisory only — neither notice disables Save.
    ///
    /// A duplicate endpoint is usually a mistake (you saved the same server twice because you
    /// could not see the first one) but sometimes deliberate (read-only beside read-write), so it
    /// warns and steps aside. A name collision is resolved automatically; this says so up front,
    /// because a rename the user only discovers afterwards in the sidebar is worse than the
    /// collision.
    @ViewBuilder
    private var duplicateSection: some View {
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
        VStack(spacing: 0) {
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
            MessageBanner(
                tone: tone,
                text: text,
                retryTitle: action?.title ?? "",
                retry: action?.run
            )
            .padding(.vertical, 10)
        }
        .padding(.horizontal, 18)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: Theme.spacing8) {
            Spacer(minLength: 0)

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
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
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

    private func staticButton(_ title: String, accent: Bool, hint: String? = nil) -> some View {
        HStack(spacing: Theme.spacing6) {
            Text(title)
                .font(accent ? Theme.controlStrong : Theme.control)
                .foregroundColor(accent ? .white : Theme.textPrimarySoft)
            if let hint {
                Text(hint)
                    .font(Theme.keyHintFont)
                    .foregroundColor(Color.white.opacity(0.75))
            }
        }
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
        .padding(20)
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
    .padding(26)
    .background(Theme.sheetScrim)
}
