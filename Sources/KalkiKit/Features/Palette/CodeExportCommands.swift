import SwiftUI

// MARK: - Offer

/// What one tab can hand to "Export to language", and why it cannot right now.
///
/// The aggregation builder and the query bar both end up with a ``CodeExportSource``, but they
/// build it out of completely different state — a compiled stage list on one side, a validated
/// ``QueryDraft`` on the other. Neither the command palette nor a context menu can assemble that
/// itself, so each tab publishes this value instead: the source when it has an executable one,
/// otherwise the sentence that goes in the disabled item's tooltip. That is what keeps CTX honest
/// — the item is always drawn, and it always says why it cannot run.
@MainActor
struct CodeExportOffer {

    /// Which of the two exports this is. The palette registers one command per kind so the row
    /// reads "Export the shop.orders **pipeline**…" rather than something generic.
    enum Kind {
        case find
        case pipeline
    }

    let kind: Kind

    /// `shop.orders` — the namespace the export names, for menu and palette titles.
    let namespace: String

    let profile: ConnectionProfile

    /// The query exactly as this tab would execute it, or `nil` when it is not executable.
    let source: CodeExportSource?

    /// `nil` when the export is ready; otherwise why it is not, in the tab's own words.
    let blockedReason: String?

    /// Where a clipboard or file-write failure inside the sheet surfaces. Passed through rather
    /// than defaulted so a self-test's isolated centre sees its own toasts.
    let toasts: ToastCenter

    var isReady: Bool { source != nil && blockedReason == nil }

    /// Tooltip for the control that raises this offer — the reason when blocked, the promise
    /// when not.
    var helpText: String {
        if let blockedReason { return blockedReason }
        switch kind {
        case .find:
            return "Export this find as mongosh, Node.js, Python, Java, Go or Swift"
        case .pipeline:
            return "Export this pipeline as mongosh, Node.js, Python, Java, Go or Swift"
        }
    }

    /// Raises the sheet.
    ///
    /// A no-op when the offer is not ready: every surface disables its control first, so this is
    /// only reachable by a keystroke that raced an edit.
    func present() {
        guard isReady, let source else { return }
        CodeExportModule.present(source: source, profile: profile, toasts: toasts)
    }
}

// MARK: - Registry

/// Where a live tab publishes its ``CodeExportOffer`` so surfaces outside the tab can reach it.
///
/// The command palette has a tab id and nothing else; it cannot see a `DocumentsModel` or an
/// `AggregationModel`. This is the same shape ``DocumentCRUDActions/model(forTab:)`` gives the
/// bulk-edit commands, generalised over the two tab kinds that can export code.
///
/// Providers capture their model weakly and are dropped when the tab's view disappears, so a
/// closed tab can never answer for a live one.
@MainActor
enum CodeExportTargets {

    private static var providers: [UUID: () -> CodeExportOffer?] = [:]

    /// Publishes `tab`'s offer. Registering twice for the same tab replaces the provider.
    static func register(tab: UUID, provider: @escaping () -> CodeExportOffer?) {
        providers[tab] = provider
    }

    static func forget(tab: UUID) {
        providers[tab] = nil
    }

    /// The offer for `tab`, recomputed on every call — the pipeline it describes changes on every
    /// keystroke, so a cached value would export something the user is no longer looking at.
    static func offer(tab: UUID?) -> CodeExportOffer? {
        guard let tab else { return nil }
        return providers[tab]?()
    }

    /// `true` when some tab is currently offering an export. Test/self-test introspection.
    static var isEmpty: Bool { providers.isEmpty }

    /// Test/self-test isolation.
    static func reset() { providers.removeAll() }
}

// MARK: - Target publication

extension View {

    /// Publishes `offer` for `tab` while this view is on screen (see ``CodeExportTargets``).
    func codeExportTarget(tab: UUID, offer: @escaping () -> CodeExportOffer?) -> some View {
        onAppear { CodeExportTargets.register(tab: tab, provider: offer) }
            .onDisappear { CodeExportTargets.forget(tab: tab) }
    }
}

// MARK: - Palette commands (PAL-1)

/// The two palette rows that reach the export sheet.
///
/// Registered from this file rather than from `PaletteDefaultCommands`' own lists because the
/// availability of both depends on the *active tab's* live state, which is the extension point
/// ``PaletteCommand`` documents. Following the palette's own rule, a command that cannot run does
/// not appear at all — the palette has no disabled rows, so "the pipeline does not parse" is told
/// by the toolbar button's tooltip, not by a dead row here.
@MainActor
enum CodeExportPaletteCommands {

    static func install() {
        PaletteCommandRegistry.register([pipelineCommand, findCommand])
    }

    /// The active tab's offer, when it is of `kind` and ready to run.
    static func offer(_ context: PaletteContext, kind: CodeExportOffer.Kind) -> CodeExportOffer? {
        guard let offer = CodeExportTargets.offer(tab: context.workspace?.activeTabID),
              offer.kind == kind,
              offer.isReady else { return nil }
        return offer
    }

    static var pipelineCommand: PaletteCommand {
        PaletteCommand(
            id: "codeexport.pipeline",
            title: { context in
                let namespace = offer(context, kind: .pipeline)?.namespace
                    ?? context.namespace
                    ?? "this collection"
                return "Export the \(namespace) pipeline to a language…"
            },
            symbol: "chevron.left.forwardslash.chevron.right",
            shortcutHint: Shortcuts.display(for: .exportCode),
            // The primary thing a user comes to an aggregation builder's palette for, after
            // running it — same nudge "Open <coll> in new tab" gets in design 1c.
            priority: 10,
            isAvailable: { offer($0, kind: .pipeline) != nil },
            run: { offer($0, kind: .pipeline)?.present() }
        )
    }

    static var findCommand: PaletteCommand {
        PaletteCommand(
            id: "codeexport.find",
            title: { context in
                let namespace = offer(context, kind: .find)?.namespace
                    ?? context.namespace
                    ?? "this collection"
                return "Export the \(namespace) query to a language…"
            },
            symbol: "chevron.left.forwardslash.chevron.right",
            shortcutHint: Shortcuts.display(for: .exportCode),
            priority: 10,
            isAvailable: { offer($0, kind: .find) != nil },
            run: { offer($0, kind: .find)?.present() }
        )
    }
}
