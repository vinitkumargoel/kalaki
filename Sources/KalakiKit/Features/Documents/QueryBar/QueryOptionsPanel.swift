import SwiftUI

/// QRY-2 options expansion under the query bar: projection, sort, skip, limit, collation and
/// max time, each a labelled mono field with its own inline validation.
///
/// Laid out in the established language of the designed screens — 11 pt secondary labels above
/// 12 pt mono inputs, hairline separator, 12 pt gutters — because 1a shows the disclosure but
/// not the expanded panel.
struct QueryOptionsPanel: View {

    @ObservedObject var model: DocumentsModel

    @Environment(\.documentsStaticRendering) private var staticRendering

    private let documentFields: [QueryField] = [.projection, .sort, .collation]
    private let numberFields: [QueryField] = [.skip, .limit, .maxTimeMS]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing10) {
            HStack(alignment: .top, spacing: Theme.spacing12) {
                ForEach(documentFields) { field in
                    documentField(field)
                }
            }
            HStack(alignment: .top, spacing: Theme.spacing12) {
                ForEach(numberFields) { field in
                    numberField(field)
                }
                Spacer(minLength: Theme.spacing12)
                explainButton
            }
        }
        .padding(.horizontal, Theme.spacing12)
        .padding(.top, Theme.spacing2)
        .padding(.bottom, Theme.spacing12)
        .background(Theme.contentBackgroundAlt)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.borderHairline).frame(height: Theme.hairline)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Query options")
    }

    // MARK: Fields

    private func documentField(_ field: QueryField) -> some View {
        VStack(alignment: .leading, spacing: Theme.spacing4) {
            label(field)
            QueryEditorField(
                text: binding(for: field),
                caret: nil,
                placeholder: field.placeholder,
                accessibilityLabel: field.label,
                isInvalid: model.issues[field] != nil,
                onSubmit: { if model.draft.isRunnable { model.run() } }
            )
            issueText(field)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func numberField(_ field: QueryField) -> some View {
        VStack(alignment: .leading, spacing: Theme.spacing4) {
            label(field)
            if staticRendering {
                // `ImageRenderer` cannot rasterise an editor; the snapshot shows the same chrome
                // around static text. See `EnvironmentValues.documentsStaticRendering`.
                Text(model.draft.text(for: field))
                    .frame(width: 96, alignment: .leading)
                    .kalakiField(mono: true, invalid: model.issues[field] != nil)
                    .accessibilityLabel(field.label)
            } else {
                TextField(field.placeholder, text: binding(for: field))
                    .kalakiField(mono: true, invalid: model.issues[field] != nil)
                    .frame(width: 96)
                    .onSubmit { if model.draft.isRunnable { model.run() } }
                    .accessibilityLabel(field.label)
            }
            issueText(field)
        }
    }

    private func label(_ field: QueryField) -> some View {
        Text(field.label.uppercased())
            .font(Theme.uiFixed(9.5, .semibold))
            .kerning(0.4)
            .foregroundColor(Theme.textSecondarySoft)
    }

    @ViewBuilder
    private func issueText(_ field: QueryField) -> some View {
        if let issue = model.issues[field] {
            Text(issue.displayText)
                .font(Theme.monoTiny)
                .foregroundColor(Theme.errorText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("\(field.label) error: \(issue.displayText)")
        }
    }

    private func binding(for field: QueryField) -> Binding<String> {
        Binding(
            get: { model.draft.text(for: field) },
            set: { model.draft.setText($0, for: field) }
        )
    }

    // MARK: Explain (EXPLAIN-1 hand-off)

    private var explainButton: some View {
        SecondaryButton(
            "Explain",
            help: model.canExplain
                ? "Open this query's execution plan in an Explain tab"
                : "Explain opens in the explain-plan tab, which is not installed in this build."
        ) {
            model.explain()
        }
        .disabled(!model.canExplain || !model.draft.isRunnable)
    }
}

#Preview("Query options") {
    QueryOptionsPanel(model: DocumentsPreviewFixtures.model())
        .frame(width: 760)
        .background(Theme.contentBackground)
}
