import AppKit
import Foundation
import MongoKitten

/// Sheet state for "Export to code".
///
/// Everything it shows is computed from the query it was handed, so there is nothing to load and
/// no failure mode until the user asks for the clipboard or a file. Rendering is cached rather
/// than computed in `body`: the seeded `playground` documents nest forty levels deep, and SwiftUI
/// reads a published value more than once per frame.
@MainActor
final class CodeExportModel: ObservableObject {

    let source: CodeExportSource

    /// The connection string the snippet names. Whatever arrives here is run through
    /// ``CodeExporter/redactedURI(_:)`` on every render, so a caller that hands over a URI with a
    /// live password in it still cannot leak one (NFR-4).
    let connectionURI: String

    private let toasts: ToastCenter

    @Published var language: CodeLanguage {
        didSet {
            guard oldValue != language else { return }
            refresh()
        }
    }

    @Published var includeBoilerplate: Bool {
        didSet {
            guard oldValue != includeBoilerplate else { return }
            refresh()
        }
    }

    @Published private(set) var result: CodeExportResult

    init(
        source: CodeExportSource,
        connectionURI: String,
        language: CodeLanguage = .mongosh,
        includeBoilerplate: Bool = true,
        toasts: ToastCenter? = nil
    ) {
        self.source = source
        self.connectionURI = connectionURI
        self.language = language
        self.includeBoilerplate = includeBoilerplate
        self.toasts = toasts ?? .shared
        result = CodeExporter.render(
            CodeExportRequest(
                source: source,
                language: language,
                includeBoilerplate: includeBoilerplate,
                connectionURI: connectionURI
            )
        )
    }

    // MARK: - Derived

    var request: CodeExportRequest {
        CodeExportRequest(
            source: source,
            language: language,
            includeBoilerplate: includeBoilerplate,
            connectionURI: connectionURI
        )
    }

    var code: String { result.code }

    /// Driver gaps this export could not express — shown as warning banners, never swallowed.
    var notes: [String] { result.notes }

    /// `true` when the rendered snippet actually carries the `<password>` placeholder.
    ///
    /// Read off the generated code rather than assumed, because ``CodeExporter/redactedURI(_:)``
    /// only has something to redact when the URI carries user info — and a note promising a
    /// redaction that never took place would be a reassurance about nothing. It is also false
    /// whenever ``includeBoilerplate`` is off, since the connection line is then absent entirely.
    var redactsPassword: Bool { code.contains("<password>") }

    var suggestedFileName: String { CodeExporter.suggestedFileName(for: request) }

    /// `48 lines · 1,204 characters`, the one honest measure of what is about to be pasted.
    var sizeText: String {
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false).count
        let characters = code.count
        return "\(lines) line\(lines == 1 ? "" : "s") · \(Self.grouped(characters)) characters"
    }

    /// Thousands separators pinned to `en_US_POSIX`, for the same reason the status bar's counts
    /// are: a size read off a generated file must look the same on every machine.
    private static func grouped(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.groupingSize = 3
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    private func refresh() {
        result = CodeExporter.render(request)
    }

    // MARK: - Actions

    func copy() {
        let board = NSPasteboard.general
        board.clearContents()
        guard board.setString(code, forType: .string) else {
            // `setString` returning false means the pasteboard refused the write; saying nothing
            // would leave the user pasting whatever was there before.
            toasts.error("The clipboard refused the snippet. Try again, or save it to a file.")
            return
        }
        toasts.success("\(language.title) snippet copied.")
    }

    /// Asks for a destination and writes the snippet there.
    func chooseDestinationAndSave() {
        let panel = NSSavePanel()
        panel.title = "Save \(language.title) snippet"
        panel.prompt = "Save"
        panel.nameFieldStringValue = suggestedFileName
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        save(to: url)
    }

    /// Separate from the panel so the self-tests can write a snippet without a modal.
    func save(to url: URL) {
        do {
            try code.write(to: url, atomically: true, encoding: .utf8)
            toasts.success("Saved \(url.lastPathComponent).")
        } catch {
            // A file-system failure is not a ``KalkiError`` — nothing here talks to MongoDB — but
            // it still has to reach the user rather than vanish into a `try?`.
            toasts.error("Could not write \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }
}
