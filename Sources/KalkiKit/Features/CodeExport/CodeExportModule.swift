import AppKit
import SwiftUI

/// The launch seam for "Export to code" — the whole API a caller needs.
///
/// Every entry point is a one-liner that takes what the caller already has: the query bar has a
/// ``QuerySpec``, the aggregation builder has a compiled pipeline, and both have the profile the
/// tab belongs to. Nothing here reaches back into either feature, so wiring the button up is an
/// edit to the caller alone.
///
/// ```swift
/// CodeExportModule.present(find: model.querySpec, profile: profile)
/// CodeExportModule.present(pipeline: stages, db: target.database, coll: coll, profile: profile)
/// ```
@MainActor
enum CodeExportModule {

    /// Raises the sheet for a find.
    static func present(
        find spec: QuerySpec,
        profile: ConnectionProfile,
        language: CodeLanguage = .mongosh,
        toasts: ToastCenter? = nil
    ) {
        present(source: .find(spec), profile: profile, language: language, toasts: toasts)
    }

    /// Raises the sheet for an aggregation pipeline.
    static func present(
        pipeline: [BSONDocument],
        db: String,
        coll: String,
        profile: ConnectionProfile,
        language: CodeLanguage = .mongosh,
        toasts: ToastCenter? = nil
    ) {
        present(
            source: .aggregate(db: db, coll: coll, pipeline: pipeline),
            profile: profile,
            language: language,
            toasts: toasts
        )
    }

    /// The general form. `profile.uriString` is the *stored* URI, which never holds a password —
    /// and ``CodeExporter/redactedURI(_:)`` runs over it again anyway (NFR-4).
    static func present(
        source: CodeExportSource,
        profile: ConnectionProfile,
        language: CodeLanguage = .mongosh,
        toasts: ToastCenter? = nil
    ) {
        let model = CodeExportModel(
            source: source,
            connectionURI: profile.uriString,
            language: language,
            toasts: toasts
        )
        CodeExportPresenter.shared.present(model)
    }
}

/// Puts the card on screen as a real macOS sheet.
///
/// An `NSWindow` sheet rather than a `.sheet` modifier, for the same reason the import/export
/// cards use one: this is raised from a toolbar, a context menu and the command palette, none of
/// which share a SwiftUI ancestor with the tab the query belongs to.
@MainActor
final class CodeExportPresenter: ObservableObject {

    static let shared = CodeExportPresenter()

    /// `true` while the sheet is up, so a second request does not stack a second sheet.
    @Published private(set) var isPresenting = false

    private var sheetWindow: NSWindow?
    private weak var parentWindow: NSWindow?
    private let toasts: ToastCenter

    init(toasts: ToastCenter? = nil) {
        self.toasts = toasts ?? .shared
    }

    func present(_ model: CodeExportModel) {
        dismiss()
        guard let parent = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible) else {
            // Reported rather than dropped: the caller's control is enabled because a window
            // normally exists, so silence here would be a lie.
            toasts.error("Open a workspace window first — a sheet needs a window to attach to.")
            return
        }

        let controller = NSHostingController(
            rootView: AnyView(CodeExportSheet(model: model) { [weak self] in self?.dismiss() })
        )
        controller.view.layoutSubtreeIfNeeded()
        let size = controller.view.fittingSize
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.setContentSize(
            CGSize(
                width: max(size.width, ImportExportMetrics.sheetWidth),
                height: max(size.height, 320)
            )
        )

        sheetWindow = window
        parentWindow = parent
        isPresenting = true
        parent.beginSheet(window) { [weak self] _ in
            self?.sheetWindow = nil
            self?.parentWindow = nil
            self?.isPresenting = false
        }
    }

    /// Closes whatever is up. Safe to call when nothing is.
    func dismiss() {
        guard let sheetWindow else {
            isPresenting = false
            return
        }
        parentWindow?.endSheet(sheetWindow)
        self.sheetWindow = nil
        parentWindow = nil
        isPresenting = false
    }
}
