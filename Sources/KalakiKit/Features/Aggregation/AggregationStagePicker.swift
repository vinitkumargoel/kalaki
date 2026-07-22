import SwiftUI

/// The searchable "＋ Add Stage" picker (AGG-1).
///
/// Lists the catalogue grouped by purpose, filters as you type, and — when the search box holds
/// something that looks like an operator Kalaki does not know — offers to insert it verbatim, so a
/// stage from a newer server release is one keystroke away instead of impossible.
struct AggregationStagePicker: View {

    @ObservedObject var model: AggregationModel
    let request: AggregationPickerRequest

    @State private var query: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.documentsStaticRendering) private var staticRendering

    /// - Parameter initialQuery: pre-fills the search box. The app always opens the picker empty;
    ///   the snapshot harness uses this to render the filtered and free-text states, which
    ///   `ImageRenderer` cannot reach by typing.
    init(model: AggregationModel, request: AggregationPickerRequest, initialQuery: String = "") {
        self.model = model
        self.request = request
        _query = State(initialValue: initialQuery)
    }

    private var matches: [AggregationOperator] { AggregationOperator.search(query) }
    private var freeform: AggregationOperator? { AggregationOperator.freeform(query) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Theme.borderMid)
            list
            footer
        }
        .frame(width: AggregationMetrics.pickerWidth, height: AggregationMetrics.pickerHeight)
        .background(Theme.sheetBackground)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Add a pipeline stage")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.spacing8) {
            Text("Add stage")
                .font(Theme.sheetTitle)
                .foregroundColor(Theme.textPrimary)

            SearchField(
                text: $query,
                placeholder: "Search operators, e.g. group",
                staticRendering: staticRendering
            )
        }
        .padding(Theme.spacing16)
    }

    private var list: some View {
        AggregationScroll {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                ForEach(AggregationOperator.Category.allCases) { category in
                    let items = matches.filter { $0.category == category }
                    if !items.isEmpty {
                        Section {
                            ForEach(items) { item in
                                row(item, isFreeform: false)
                            }
                        } header: {
                            SectionLabel(category.rawValue)
                                .padding(.horizontal, Theme.spacing16)
                                .padding(.top, Theme.spacing8)
                                .padding(.bottom, Theme.spacing4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Theme.sheetBackground)
                        }
                    }
                }

                if let freeform {
                    Section {
                        row(freeform, isFreeform: true)
                    } header: {
                        SectionLabel("Any operator")
                            .padding(.horizontal, Theme.spacing16)
                            .padding(.top, Theme.spacing8)
                            .padding(.bottom, Theme.spacing4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.sheetBackground)
                    }
                }

                if matches.isEmpty, freeform == nil {
                    Text("No operator matches “\(query)”.")
                        .font(Theme.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .padding(Theme.spacing16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.contentBackground)
    }

    private func row(_ item: AggregationOperator, isFreeform: Bool) -> some View {
        Button {
            model.addStage(item, after: request.afterStageID)
            dismiss()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Theme.spacing10) {
                Text(item.name)
                    .font(Theme.monoData)
                    .foregroundColor(item.writes ? Theme.warningText : Theme.bsonNumber)
                    .frame(width: 96, alignment: .leading)

                Text(item.summary)
                    .font(Theme.caption)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if item.writes {
                    OutlineBadge(
                        text: "WRITES",
                        accessibilityText: "Writes to the server",
                        help: "Running a pipeline with \(item.name) writes to a collection."
                    )
                }
            }
            .padding(.horizontal, Theme.spacing16)
            .padding(.vertical, Theme.spacing8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isFreeform
              ? "Insert \(item.name) as a free-text stage"
              : "\(item.name) — \(item.summary)")
        .accessibilityLabel("\(item.name). \(item.summary)")
    }

    private var footer: some View {
        HStack(spacing: Theme.spacing8) {
            Text("Stages are inserted with a template body you can edit.")
                .font(Theme.caption)
                .foregroundColor(Theme.textSecondary)
            Spacer()
            SecondaryButton("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(Theme.spacing16)
        .background(Theme.sheetFooterBackground)
    }
}
