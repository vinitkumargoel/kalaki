import SwiftUI

/// Fixed geometry for the code-export sheet. The card itself borrows the import/export shell, so
/// only the split between the controls and the preview is decided here.
enum CodeExportMetrics {
    /// Language picker + toggle row.
    static let controlsHeight: CGFloat = 24
    /// Six segments, the longest of which is `mongosh` — narrower and the label truncates.
    static let pickerWidth: CGFloat = 430
    /// Preview when nothing is warning about a lossy export.
    static let previewHeight: CGFloat = 300
    /// What one warning banner costs the preview: two wrapped lines plus the stack spacing.
    static let noteHeight: CGFloat = 60
    /// The preview never collapses past this, however many gaps a driver has.
    static let minimumPreviewHeight: CGFloat = 90
}

/// "Export to code" (GAPS §3): the query the user is looking at, as source they can run.
///
/// The preview is deliberately syntax-neutral. Six languages' worth of highlighting is six
/// tokenisers to get wrong, and a mis-coloured keyword would imply Kalki understands the snippet
/// better than it does; monospaced text at one weight says exactly as much as it should.
struct CodeExportSheet: View {

    @ObservedObject var model: CodeExportModel
    var close: () -> Void

    @Environment(\.documentsStaticRendering) private var staticRendering

    var body: some View {
        ImportExportSheetCard(
            title: "Export to code",
            subtitle: "\(model.source.namespace) · \(model.source.kindText)",
            trailingBadge: (
                text: model.language.title,
                spoken: "Target language \(model.language.title)",
                help: model.language.driverNote
            )
        ) {
            content
        } footer: {
            footer
        }
    }

    // MARK: - Body

    private var content: some View {
        VStack(alignment: .leading, spacing: Theme.spacing10) {
            HStack(spacing: Theme.spacing12) {
                SegmentedChoice(
                    title: "Target language",
                    selection: $model.language,
                    options: CodeLanguage.allCases.map { (value: $0, title: $0.title) },
                    width: CodeExportMetrics.pickerWidth,
                    help: "Which driver the snippet is written against"
                )

                Spacer(minLength: Theme.spacing8)

                Toggle("Imports and connection", isOn: $model.includeBoilerplate)
                    .toggleStyle(.checkbox)
                    .font(Theme.control)
                    .foregroundColor(Theme.textPrimary)
                    .help("Off: just the query expression, to paste into code you already have")
            }
            .frame(height: CodeExportMetrics.controlsHeight)

            Text(model.language.driverNote)
                .font(Theme.caption)
                .foregroundColor(Theme.textSecondary)

            ForEach(model.notes, id: \.self) { note in
                MessageBanner(tone: .warning, text: note)
            }

            ImportExportPanel(height: previewHeight, background: Theme.contentBackgroundAlt) {
                preview
            }
        }
    }

    /// The preview shrinks by one banner's worth for every driver gap being reported, so a lossy
    /// export never pushes the code out of the card.
    private var previewHeight: CGFloat {
        max(
            CodeExportMetrics.minimumPreviewHeight,
            CodeExportMetrics.previewHeight - CGFloat(model.notes.count) * CodeExportMetrics.noteHeight
        )
    }

    @ViewBuilder
    private var preview: some View {
        let text = Text(model.code)
            .font(Theme.monoField)
            .foregroundColor(Theme.textPrimary)
            .lineSpacing(Theme.spacing2)
            .textSelection(.enabled)

        if staticRendering {
            // `ImageRenderer` never lays out a scroll view's content, so the harness gets the
            // text flat and clipped rather than an empty rectangle.
            text
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollView(.horizontal, showsIndicators: true) {
                text.fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: Theme.spacing8) {
            Text(model.sizeText)
                .font(Theme.caption)
                .foregroundColor(Theme.textSecondary)

            Spacer(minLength: Theme.spacing8)

            SecondaryButton("Close", shortcutText: "esc", action: close)
                .keyboardShortcut(.cancelAction)

            // There is nothing worth copying when the source is empty, and an enabled button that
            // hands over a comment would be a small lie.
            SecondaryButton("Save to file…", help: "Write the snippet as \(model.suggestedFileName)") {
                model.chooseDestinationAndSave()
            }
            .disabled(model.source.isEmpty)

            AccentButton(
                "Copy",
                shortcutText: "⌘C",
                prominent: true,
                help: "Copy the snippet to the clipboard"
            ) {
                model.copy()
            }
            .keyboardShortcut("c", modifiers: .command)
            .disabled(model.source.isEmpty)
        }
    }
}

#Preview("Code export") {
    CodeExportSheet(
        model: CodeExportModel(
            source: .find(
                QuerySpec(
                    db: "shop",
                    coll: "orders",
                    filter: ["status": "pending"],
                    sort: ["placedAt": -1],
                    limit: 20
                )
            ),
            connectionURI: "mongodb://kalki:hunter2@127.0.0.1:27017",
            language: .swift
        ),
        close: {}
    )
}
