import Foundation

// MARK: - Reachability for other modules

/// The seam other feature modules use to open a bulk sheet on a collection (CRUD-5).
///
/// The sidebar's CTX-3 menu and the DB overview's row menu live in T13/T18's files, which this
/// task does not own; they call these hooks instead of knowing about the sheets. Everything here
/// is a no-op until ``DocumentCRUDModule/install()`` fills it in, and the callers can ask
/// ``isAvailable`` before offering an item so nothing dead is ever drawn.
@MainActor
enum DocumentBulkIntegration {

    /// Opens Update Many… on the Documents tab identified by `tab`.
    static var updateMany: ((UUID) -> Void)?
    /// Opens Delete Many… on the Documents tab identified by `tab`.
    static var deleteMany: ((UUID) -> Void)?
    /// Opens the insert sheet on the Documents tab identified by `tab`.
    static var insert: ((UUID) -> Void)?

    static var isAvailable: Bool { updateMany != nil }

    static func reset() {
        updateMany = nil
        deleteMany = nil
        insert = nil
    }
}

// MARK: - Palette commands (PAL-1)

/// The palette rows that reach the bulk sheets.
///
/// The palette is the entry point that exists today for every collection-scoped action whose menu
/// lives in another task's file: it is context-aware (`isAvailable` sees the active tab), it
/// hides destructive rows on read-only profiles by construction, and registering from this file
/// needs no palette change.
@MainActor
enum DocumentCRUDPaletteCommands {

    static func install() {
        PaletteCommandRegistry.register([insertCommand, updateManyCommand, deleteManyCommand])
    }

    /// The Documents tab the palette would act on, when it is one and it can be written to.
    static func writableTab(_ context: PaletteContext) -> (tab: UUID, model: DocumentsModel)? {
        guard let tab = context.workspace?.activeTabID,
              let model = DocumentCRUDActions.shared.model(forTab: tab),
              !model.isReadOnly else { return nil }
        return (tab, model)
    }

    static var insertCommand: PaletteCommand {
        PaletteCommand(
            id: "crud.insert",
            title: { context in
                guard let collection = writableTab(context)?.model.collection else { return "Insert document…" }
                return "Insert document into \(collection)…"
            },
            symbol: "plus.rectangle",
            shortcutHint: Shortcuts.display(for: .insertDocument),
            priority: 20,
            isAvailable: { writableTab($0) != nil },
            run: { context in
                guard let model = writableTab(context)?.model else { return }
                DocumentCRUDActions.shared.presentInsert(model)
            }
        )
    }

    static var updateManyCommand: PaletteCommand {
        PaletteCommand(
            id: "crud.update-many",
            title: { context in
                guard let collection = writableTab(context)?.model.collection else { return "Update many…" }
                return "Update many in \(collection)…"
            },
            symbol: "square.and.pencil",
            isAvailable: { writableTab($0) != nil },
            run: { context in
                guard let model = writableTab(context)?.model else { return }
                DocumentCRUDActions.shared.presentBulkUpdate(model)
            }
        )
    }

    static var deleteManyCommand: PaletteCommand {
        PaletteCommand(
            id: "crud.delete-many",
            title: { context in
                guard let collection = writableTab(context)?.model.collection else { return "Delete many…" }
                return "Delete many in \(collection)…"
            },
            symbol: "trash",
            isDestructive: true,
            isAvailable: { writableTab($0) != nil },
            run: { context in
                guard let model = writableTab(context)?.model else { return }
                DocumentCRUDActions.shared.presentBulkDelete(model)
            }
        )
    }
}
