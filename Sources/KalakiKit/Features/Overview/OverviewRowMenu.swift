import SwiftUI

/// CTX-9 — the context menu on a database-overview row.
///
/// It is the relevant subset of CTX-3: everything that makes sense from a stats table, with the
/// same wording and the same destructive treatment. Tool tabs only appear once their module has
/// registered content (SHELL-2), so no item here can be dead.
struct OverviewRowMenu: View {

    @ObservedObject var model: DatabaseOverviewModel
    let info: CollectionInfo

    private var target: TabTarget { model.target(for: info) }

    var body: some View {
        Button("Open") { model.open(info) }
        Button("Open in New Tab") { model.open(info, inNewTab: true) }

        toolKinds

        if !info.isView {
            Divider()
            Button("Rename…") { model.sheet = .rename(collection: info.name) }
                .disabled(model.isReadOnly)
                .help(model.mutationHelp("Rename this collection"))
            Button("Clone Collection…") { model.sheet = .clone(collection: info.name) }
                .disabled(model.isReadOnly)
                .help(model.mutationHelp("Server-side copy into a new collection"))
        }

        Divider()

        Button("Copy Name") { model.copyName(info) }
        Button("Copy Namespace") { model.copyNamespace(info) }

        Divider()

        Button("Export…") { WorkspaceIntegration.exportCollection?(target) }
            .disabled(WorkspaceIntegration.exportCollection == nil)
            .help(WorkspaceIntegration.exportCollection == nil
                  ? "Export is available once the import/export module is installed."
                  : "Export this collection")

        Button("Import…") { WorkspaceIntegration.importCollection?(target) }
            .disabled(WorkspaceIntegration.importCollection == nil || model.isReadOnly)
            .help(importHelp)

        Divider()

        if info.isView {
            Button("Drop View…", role: .destructive) { model.drop(info) }
                .disabled(model.isReadOnly)
                .help(model.mutationHelp("Delete this view definition"))
        } else {
            Button("Delete All Documents…", role: .destructive) { model.deleteAllDocuments(info) }
                .disabled(model.isReadOnly)
                .help(model.mutationHelp("Empty the collection, keeping its indexes"))
            Button("Drop Collection…", role: .destructive) { model.drop(info) }
                .disabled(model.isReadOnly)
                .help(model.mutationHelp("Delete the collection, its documents and its indexes"))
        }
    }

    /// Aggregation / Schema / Indexes / Validation — only the kinds a module has registered.
    /// A view offers the aggregation tab under its CTX-3 wording, "Edit Pipeline".
    @ViewBuilder
    private var toolKinds: some View {
        let kinds = OverviewRowMenu.toolOrder.filter { kind in
            TabContentRegistry.isRegistered(kind) && (!info.isView || kind == .aggregation)
        }
        if !kinds.isEmpty {
            Divider()
            ForEach(kinds) { kind in
                Button(info.isView && kind == .aggregation ? "Edit Pipeline" : kind.menuTitle) {
                    model.open(kind, for: info)
                }
            }
        }
    }

    static let toolOrder: [TabKind] = [.aggregation, .schema, .indexes, .validation]

    private var importHelp: String {
        if model.isReadOnly { return DatabaseOverviewModel.readOnlyHelp }
        return WorkspaceIntegration.importCollection == nil
            ? "Import is available once the import/export module is installed."
            : "Import documents into this collection"
    }
}
