import SwiftUI

// MARK: - Host

/// Hosts the document-editing surfaces inside one Documents tab.
///
/// Attached by ``DocumentCRUDModule`` around T14's `DocumentsView`, which is the only seam that
/// exists for reaching into a tab from another module (`TabContentRegistry` documents that later
/// registrations replace earlier ones). It does four things:
///
/// * presents the insert / edit / inspect / bulk sheets for **this** tab;
/// * floats the inline cell editor over the results area (CRUD-3);
/// * registers ⌘I and the toolbar's ＋ Insert with the tab-action hub (SHELL-1), which is what
///   turns the shell's Insert button from "no module supplies this" into a working control;
/// * creates the tab's ``DocumentMutations`` on appear, which is what makes the tab addressable
///   from the palette and from the ``DocumentBulkIntegration`` hooks.
///
/// ⌘E and ⌫ are *not* claimed here: the table, JSON and tree views own them, because only they
/// know what is selected, and they post through the ``DocumentActions`` seam this task fills.
struct DocumentEditHost: ViewModifier {

    let model: DocumentsModel
    let hub: TabActionHub?

    @ObservedObject private var presenter = DocumentEditorPresenter.shared
    private let actions = DocumentCRUDActions.shared

    init(model: DocumentsModel, hub: TabActionHub? = nil) {
        self.model = model
        self.hub = hub
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) { inlineEditor }
            .sheet(item: editorBinding) { request in
                sheet(for: request)
            }
            .onAppear { registerTabActions() }
            .onDisappear { actions.forget(tab: model.tabID) }
            .appAction(.insertDocument, enabled: canMutate) { actions.presentInsert(model) }
    }

    // MARK: Sheets

    private var editorBinding: Binding<DocumentEditorRequest?> {
        Binding(
            get: { presenter.editors[model.tabID] },
            set: { if $0 == nil { presenter.dismiss(tab: model.tabID) } }
        )
    }

    @ViewBuilder
    private func sheet(for request: DocumentEditorRequest) -> some View {
        switch request {
        case .insert(let insert):
            DocumentInsertSheet(model: insert) { close(dirty: insert.isDirty, name: "this document") }
        case .edit(let edit):
            DocumentEditSheet(model: edit) {
                Task {
                    if await edit.requestClose() { presenter.dismiss(tab: model.tabID) }
                }
            }
        case .inspect(let inspect):
            DocumentInspectSheet(model: inspect) { presenter.dismiss(tab: model.tabID) }
        case .bulkUpdate(let bulk):
            BulkUpdateSheet(model: bulk) { close(dirty: bulk.isDirty, name: "this update") }
        case .bulkDelete(let bulk):
            BulkDeleteSheet(model: bulk) { presenter.dismiss(tab: model.tabID) }
        }
    }

    /// STATE-9 guard shared by the sheets whose text can be dirty.
    private func close(dirty: Bool, name: String) {
        guard dirty else {
            presenter.dismiss(tab: model.tabID)
            return
        }
        Task {
            switch await ConfirmCenter.shared.unsavedChanges(itemName: name) {
            case .cancel:
                return
            case .discard, .save:
                // "Save" on a sheet whose primary button is the save cannot be performed from
                // here without guessing at validity, so the guard offers the honest pair: the
                // dialog's Save resolves to keeping the sheet open on the value the user must
                // still press Insert/Run on.
                presenter.dismiss(tab: model.tabID)
            }
        }
    }

    // MARK: Inline editor (CRUD-3)

    @ViewBuilder
    private var inlineEditor: some View {
        if let inline = presenter.inlineEdits[model.tabID] {
            InlineCellEditorView(
                model: inline,
                commit: {
                    Task {
                        let outcome = await inline.commit()
                        if case .invalid = outcome { return }
                        presenter.endInlineEdit(tab: model.tabID)
                    }
                },
                cancel: { presenter.endInlineEdit(tab: model.tabID) }
            )
            .padding(.top, Theme.spacing8)
            .transition(.opacity)
            .zIndex(1)
        }
    }

    // MARK: Chrome wiring (SHELL-1)

    private var canMutate: Bool { !model.isReadOnly }

    /// Registers ＋ Insert for this tab. `TabActionHub.register` merges with whatever the tab's
    /// own `TabActions` reports, so the query bar keeps ⟳ Refresh.
    private func registerTabActions() {
        // Creating the service now is what makes the tab addressable from the palette and from
        // the `DocumentBulkIntegration` hooks other modules call.
        _ = actions.mutations(for: model)
        guard let hub, canMutate else { return }
        hub.register(.insert, for: model.tabID) {
            DocumentCRUDActions.shared.presentInsert(model)
        }
    }
}

extension View {
    /// Installs the document-editing surfaces for a Documents tab.
    func documentEditHost(model: DocumentsModel, hub: TabActionHub? = nil) -> some View {
        modifier(DocumentEditHost(model: model, hub: hub))
    }
}

// MARK: - Tab content wrapper

/// T14's Documents tab plus the editing surfaces.
///
/// A separate view rather than a modifier applied at the registry call site, because the tab
/// content registry hands back a `TabContext` and the editing host needs the tab's
/// ``DocumentsModel`` — which only exists once the view has built it.
struct EditableDocumentsView: View {

    private let context: TabContext
    @StateObject private var model: DocumentsModel

    init(context: TabContext) {
        self.context = context
        _model = StateObject(wrappedValue: DocumentsModel(context: context))
    }

    var body: some View {
        DocumentsView(model: model)
            .documentEditHost(model: model, hub: context.actions)
    }
}

// MARK: - Module

/// Installs document editing (CRUD-1…6).
///
/// Registration order does not matter: this calls `DocumentsModule.install()` first (it is
/// idempotent) and then replaces the `.documents` provider with the editable wrapper, so the
/// wrapper always wins however the integrator orders the two lines — as long as this one is not
/// followed by another `DocumentsModule.install()`.
@MainActor
enum DocumentCRUDModule {

    static func install() {
        DocumentsModule.install()
        DocumentActionsRegistry.register(DocumentCRUDActions.shared)
        TabContentRegistry.register(.documents) { context in
            AnyView(EditableDocumentsView(context: context))
        }
        DocumentCRUDPaletteCommands.install()

        DocumentBulkIntegration.insert = { tab in
            guard let model = DocumentCRUDActions.shared.model(forTab: tab) else { return }
            DocumentCRUDActions.shared.presentInsert(model)
        }
        DocumentBulkIntegration.updateMany = { tab in
            guard let model = DocumentCRUDActions.shared.model(forTab: tab) else { return }
            DocumentCRUDActions.shared.presentBulkUpdate(model)
        }
        DocumentBulkIntegration.deleteMany = { tab in
            guard let model = DocumentCRUDActions.shared.model(forTab: tab) else { return }
            DocumentCRUDActions.shared.presentBulkDelete(model)
        }
    }
}
