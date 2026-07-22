import SwiftUI

/// SET-3 Query.
struct QuerySettingsPane: View {

    @ObservedObject var settings: SettingsStore
    @ObservedObject var history: HistoryStore

    /// Stores are injected rather than defaulted to `.shared`: a default argument is evaluated
    /// in the caller's isolation, and `SettingsStore.shared` is main-actor isolated.
    init(settings: SettingsStore, history: HistoryStore) {
        self.settings = settings
        self.history = history
    }

    /// Server-side time budget bounds. One second is the smallest value that is not simply a
    /// guaranteed failure; five minutes is past any interactive query.
    static let maxTimeRange = 1_000...300_000
    static let exactCountBudgetRange = 500...30_000

    var body: some View {
        SettingsPage(
            title: "Query",
            subtitle: "Execution limits, editor assistance and what Kalaki remembers."
        ) {
            executionGroup
            editorGroup
            historyGroup
        }
    }

    // MARK: Execution

    private var executionGroup: some View {
        SettingsGroup(title: "Execution") {
            SettingsRow(
                label: "Default maxTimeMS",
                caption: "Sent as `maxTimeMS` with every find, count and aggregate that does not "
                    + "override it. The server aborts the operation past this budget.",
                separated: false
            ) {
                KalakiStepper(
                    value: $settings.defaultMaxTimeMS,
                    range: Self.maxTimeRange,
                    step: 1_000,
                    format: { "\(SettingsActions.formatted($0)) ms" },
                    accessibilityName: "Default maxTimeMS"
                )
            }

            SettingsRow(
                label: "Count strategy",
                caption: countCaption
            ) {
                KalakiRadioGroup(
                    options: CountStrategySetting.allCases,
                    selection: $settings.countStrategy,
                    title: \.title,
                    detail: { strategy in
                        switch strategy {
                        case .exactThenEstimate:
                            return "Run countDocuments, and fall back to the metadata estimate if "
                                + "it has not answered in time."
                        case .alwaysEstimate:
                            return "Never run countDocuments. Counts are shown with a ~ prefix."
                        }
                    }
                )
            }

            if settings.countStrategy == .exactThenEstimate {
                SettingsRow(
                    label: "Exact count budget",
                    caption: "How long an exact count may run before Kalaki shows the estimate "
                        + "instead (QRY-4 ships 5 000 ms)."
                ) {
                    KalakiStepper(
                        value: $settings.exactCountBudgetMS,
                        range: Self.exactCountBudgetRange,
                        step: 500,
                        format: { "\(SettingsActions.formatted($0)) ms" },
                        accessibilityName: "Exact count budget"
                    )
                }
            }

            SettingsRow(
                label: "Aggregation preview sample",
                caption: "How many documents each aggregation stage samples for its live preview "
                    + "(AGG-2 ships 10). Lower it for heavy pipelines."
            ) {
                KalakiStepper(
                    value: $settings.aggregationPreviewSampleSize,
                    range: SettingsStore.aggregationPreviewSampleRange,
                    step: 1,
                    format: { "\($0) docs" },
                    accessibilityName: "Aggregation preview sample size"
                )
            }
        }
    }

    private var countCaption: String {
        switch settings.countStrategy {
        case .exactThenEstimate:
            return "Result counts read `1–50 of 1,248,003` when the exact count lands in time, "
                + "`1–50 of ~1,248,003` when it does not."
        case .alwaysEstimate:
            return "Result counts always read `1–50 of ~1,248,003`."
        }
    }

    // MARK: Editor

    private var editorGroup: some View {
        SettingsGroup(title: "Editor") {
            SettingsRow(
                label: "Autocomplete",
                caption: settings.autocompleteEnabled
                    ? "Field names from the sampled schema and Mongo operators are suggested "
                        + "under the caret; Tab or ↩ accepts."
                    : "The filter editor makes no suggestions.",
                separated: false
            ) {
                KalakiSwitch(
                    isOn: $settings.autocompleteEnabled,
                    label: "Suggest field names and operators",
                    help: "Show the autocomplete popover in the filter editor"
                )
            }
        }
    }

    // MARK: History

    private var historyGroup: some View {
        SettingsGroup(title: "History") {
            SettingsRow(
                label: "Retention",
                caption: retentionCaption,
                separated: false
            ) {
                KalakiPopup(
                    options: HistoryRetentionSetting.allCases,
                    selection: retentionBinding,
                    title: \.title,
                    width: 200,
                    accessibilityName: "History retention"
                )
            }

            SettingsBlock {
                HStack(spacing: Theme.spacing12) {
                    SettingsDangerButton(
                        title: "Clear history now…",
                        help: history.entries.isEmpty
                            ? "There is nothing in the query history to clear"
                            : "Delete every recorded query from this Mac",
                        isEnabled: !history.entries.isEmpty
                    ) {
                        Task { await SettingsActions.clearHistoryFlow(history: history) }
                    }
                    Text(historyStatus)
                        .font(Theme.caption)
                        .foregroundColor(Theme.textTertiary)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var retentionCaption: String {
        if let limit = settings.historyRetention.limit {
            return "Kalaki keeps the \(SettingsActions.formatted(limit)) most recent queries and "
                + "drops the rest. Saved queries are never trimmed."
        }
        return "Every executed query is kept until you clear it. Saved queries are never trimmed."
    }

    private var historyStatus: String {
        let count = history.entries.count
        let saved = history.savedQueries.count
        let stored = count == 1 ? "1 query stored" : "\(SettingsActions.formatted(count)) queries stored"
        let pinned = saved == 1 ? "1 saved query" : "\(SettingsActions.formatted(saved)) saved queries"
        return "\(stored) · \(pinned)"
    }

    /// Changing retention trims the existing history immediately — the number in the caption
    /// under this control is the live one.
    private var retentionBinding: Binding<HistoryRetentionSetting> {
        Binding(
            get: { settings.historyRetention },
            set: { value in
                settings.historyRetention = value
                history.applyRetention()
            }
        )
    }
}

#Preview("Query") {
    QuerySettingsPane(
        settings: SettingsStore(defaults: UserDefaults(suiteName: "app.kalaki.preview") ?? .standard),
        history: HistoryStore(directory: FileManager.default.temporaryDirectory, fileName: "preview-history.json")
    )
    .frame(width: 620, height: 620)
}
