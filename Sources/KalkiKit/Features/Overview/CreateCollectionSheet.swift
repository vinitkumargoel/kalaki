import SwiftUI

// MARK: - Option vocabularies

/// `timeseries.granularity` values the server accepts.
enum TimeSeriesGranularity: String, CaseIterable, Identifiable, Sendable {
    case seconds, minutes, hours

    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

/// ICU locales offered by the collation picker. `simple` is MongoDB's binary comparison — the
/// server rejects `strength` alongside it, which is why the case-insensitive shortcut promotes
/// the locale to ``CollationLocale/defaultLanguage``.
struct CollationLocale: Identifiable, Hashable, Sendable {
    let id: String
    let label: String

    static let simple = CollationLocale(id: "simple", label: "Simple (binary)")
    static let defaultLanguage = CollationLocale(id: "en", label: "English (en)")

    static let all: [CollationLocale] = [
        .simple,
        .defaultLanguage,
        CollationLocale(id: "en_US", label: "English — United States (en_US)"),
        CollationLocale(id: "de", label: "German (de)"),
        CollationLocale(id: "fr", label: "French (fr)"),
        CollationLocale(id: "es", label: "Spanish (es)"),
        CollationLocale(id: "it", label: "Italian (it)"),
        CollationLocale(id: "nl", label: "Dutch (nl)"),
        CollationLocale(id: "pt", label: "Portuguese (pt)"),
        CollationLocale(id: "sv", label: "Swedish (sv)"),
        CollationLocale(id: "tr", label: "Turkish (tr)"),
        CollationLocale(id: "ru", label: "Russian (ru)"),
        CollationLocale(id: "ja", label: "Japanese (ja)"),
        CollationLocale(id: "ko", label: "Korean (ko)"),
        CollationLocale(id: "zh", label: "Chinese (zh)"),
    ]
}

// MARK: - Draft

/// The Create Collection form as plain data, so every DBOV-4 rule can be unit-tested without
/// rendering SwiftUI.
struct CreateCollectionDraft: Equatable {
    var name = ""
    var capped = false
    var cappedSizeMB = "16"
    var cappedMaxDocuments = ""
    var timeSeries = false
    var timeField = ""
    var metaField = ""
    var granularity = TimeSeriesGranularity.seconds
    var clustered = false
    var collationLocale = CollationLocale.simple.id
    var caseInsensitive = false
    var addsValidator = false
    var validatorText = CreateCollectionDraft.validatorSeed
    var validationLevel = "strict"
    var validationAction = "error"

    /// The `$jsonSchema` skeleton the validator editor opens with (DBOV-4 "validator seed").
    static let validatorSeed = """
    {
      $jsonSchema: {
        bsonType: "object",
        required: ["_id"],
        properties: {
          _id: { bsonType: "objectId" }
        }
      }
    }
    """

    var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }

    /// Inline error under the name field, or `nil` when the name is usable.
    func nameError(existing: [String], database: String) -> String? {
        if let error = MongoNameRules.collectionError(name) { return error }
        if existing.contains(trimmedName) {
            return "A collection with that name already exists in \(database)."
        }
        return nil
    }

    /// Inline error under the options block.
    var optionError: String? {
        if capped {
            guard let megabytes = Int(cappedSizeMB.trimmingCharacters(in: .whitespaces)), megabytes > 0 else {
                return "Capped size must be a positive whole number of megabytes."
            }
            let maximum = cappedMaxDocuments.trimmingCharacters(in: .whitespaces)
            if !maximum.isEmpty, Int64(maximum) == nil || (Int64(maximum) ?? 0) <= 0 {
                return "Max documents must be a positive whole number, or empty for no limit."
            }
        }
        if timeSeries, timeField.trimmingCharacters(in: .whitespaces).isEmpty {
            return "A time-series collection needs a time field."
        }
        if timeSeries, metaField.trimmingCharacters(in: .whitespaces) == timeField.trimmingCharacters(in: .whitespaces),
           !metaField.trimmingCharacters(in: .whitespaces).isEmpty {
            return "The meta field must differ from the time field."
        }
        if addsValidator, validatorDocument == nil { return validatorError }
        return nil
    }

    /// Parsed validator, or `nil` when the editor does not hold a valid document.
    var validatorDocument: BSONDocument? {
        guard addsValidator else { return nil }
        return try? BSONBridge.parseRelaxed(validatorText)
    }

    /// Burnt-orange parse message for the validator editor (STATE-3).
    var validatorError: String? {
        guard addsValidator else { return nil }
        do {
            _ = try BSONBridge.parseRelaxed(validatorText)
            return nil
        } catch let error as KalkiError {
            return error.errorDescription ?? error.headline
        } catch {
            return error.localizedDescription
        }
    }

    var isValid: Bool {
        MongoNameRules.collectionError(name) == nil && optionError == nil
    }

    /// Renders the draft into the `create` command options (DBOV-4).
    func options() -> CreateCollectionOptions {
        var options = CreateCollectionOptions()
        if capped {
            options.capped = true
            let megabytes = Int(cappedSizeMB.trimmingCharacters(in: .whitespaces)) ?? 16
            options.cappedSizeBytes = Int64(megabytes) * 1_048_576
            if let maximum = Int64(cappedMaxDocuments.trimmingCharacters(in: .whitespaces)), maximum > 0 {
                options.cappedMaxDocuments = maximum
            }
        }
        if timeSeries {
            options.timeSeriesField = timeField.trimmingCharacters(in: .whitespaces)
            let meta = metaField.trimmingCharacters(in: .whitespaces)
            if !meta.isEmpty { options.timeSeriesMetaField = meta }
            options.timeSeriesGranularity = granularity.rawValue
        }
        if clustered, !capped, !timeSeries { options.clusteredIndex = true }
        if let collation = collationDocument() { options.collation = collation }
        if let validator = validatorDocument {
            options.validator = validator
            options.validationLevel = validationLevel
            options.validationAction = validationAction
        }
        return options
    }

    /// `nil` when the user left the picker on Simple with no case-insensitive shortcut, which is
    /// the server's own default — sending it would only add noise to `listCollections.options`.
    func collationDocument() -> BSONDocument? {
        let locale = effectiveCollationLocale
        if locale == CollationLocale.simple.id, !caseInsensitive { return nil }
        var document: BSONDocument = ["locale": locale]
        if caseInsensitive {
            document["strength"] = 2
        }
        return document
    }

    /// The case-insensitive shortcut needs a real ICU locale; `simple` cannot carry a strength.
    var effectiveCollationLocale: String {
        if caseInsensitive, collationLocale == CollationLocale.simple.id {
            return CollationLocale.defaultLanguage.id
        }
        return collationLocale
    }

    /// Options that cannot be combined, so the UI can disable rather than let the server refuse.
    var cappedAvailable: Bool { !timeSeries && !clustered }
    var timeSeriesAvailable: Bool { !capped && !clustered }
    var clusteredAvailable: Bool { !capped && !timeSeries }
    var validatorAvailable: Bool { !timeSeries }
}

// MARK: - Sheet (DBOV-4)

/// Create Collection (DBOV-4 / ⌘⇧N in a database context).
///
/// Every option here is one the running server accepts on `create`; there are no aspirational
/// switches. Mutually exclusive options disable each other with a tooltip saying why.
struct CreateCollectionSheet: View {

    let database: String
    let existingNames: [String]
    let create: (String, CreateCollectionOptions) -> Void
    let cancel: () -> Void
    private let staticRendering: Bool

    @State private var draft: CreateCollectionDraft
    @State private var showsOptions: Bool

    /// - Parameters:
    ///   - initialDraft: seeds the form. Only the snapshot harness passes anything but a fresh
    ///     draft, so a rendered case can show the filled-in variants.
    ///   - startsExpanded: seeds the options disclosure, for the same reason.
    ///   - staticRendering: `ImageRenderer` gives a `ScrollView` no viewport, so the snapshot pass
    ///     stacks the option sections eagerly instead.
    init(
        database: String,
        existingNames: [String],
        create: @escaping (String, CreateCollectionOptions) -> Void,
        cancel: @escaping () -> Void,
        initialDraft: CreateCollectionDraft = CreateCollectionDraft(),
        startsExpanded: Bool = false,
        staticRendering: Bool = false
    ) {
        self.database = database
        self.existingNames = existingNames
        self.create = create
        self.cancel = cancel
        self.staticRendering = staticRendering
        _draft = State(initialValue: initialDraft)
        _showsOptions = State(initialValue: startsExpanded)
    }

    private var nameError: String? { draft.nameError(existing: existingNames, database: database) }

    private var canCreate: Bool { nameError == nil && draft.optionError == nil }

    var body: some View {
        WorkspaceSheetFrame(
            title: "New collection in \(database)",
            subtitle: "Options are applied by the server's `create` command when the collection is made.",
            confirmTitle: "Create Collection",
            confirmEnabled: canCreate,
            confirm: { create(draft.trimmedName, draft.options()) },
            cancel: cancel
        ) {
            FormRow(label: "Name") {
                editor("events", text: $draft.name)
            }
            OverviewValidationLine(message: draft.name.isEmpty ? nil : nameError)

            DisclosureGroup(isExpanded: $showsOptions) {
                if staticRendering {
                    optionSections
                } else {
                    ScrollView { optionSections }
                        .frame(maxHeight: 340)
                }
            } label: {
                Text("Options")
                    .font(Theme.controlStrong)
                    .foregroundColor(Theme.textPrimary)
            }
            .accessibilityHint("Capped, time series, clustered index, collation and validator options")

            OverviewValidationLine(message: draft.optionError)
        }
    }

    private var optionSections: some View {
        // A divider already separates each section, so these read as form rows sharing one list
        // rather than as the free-standing sections ``Theme/gapSection`` is for.
        VStack(alignment: .leading, spacing: Theme.gapRow) {
            cappedSection
            Divider().overlay(Theme.borderHairline)
            timeSeriesSection
            Divider().overlay(Theme.borderHairline)
            clusteredSection
            Divider().overlay(Theme.borderHairline)
            collationSection
            Divider().overlay(Theme.borderHairline)
            validatorSection
        }
        .padding(.top, Theme.gapInline)
        .padding(.trailing, Theme.gapInline)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Static-rendering seams

    /// `ImageRenderer` cannot rasterise AppKit-backed editors or segmented controls — they come
    /// out as a hazard bar — so the snapshot pass draws the same chrome around the same values.
    @ViewBuilder
    private func editor(_ placeholder: String, text: Binding<String>, width: CGFloat? = nil) -> some View {
        if staticRendering {
            Text(text.wrappedValue.isEmpty ? placeholder : text.wrappedValue)
                .foregroundColor(text.wrappedValue.isEmpty ? Theme.textTertiary : Theme.textPrimarySoft)
                .frame(maxWidth: .infinity, alignment: .leading)
                .kalkiField()
                .frame(width: width)
        } else {
            TextField(placeholder, text: text)
                .kalkiField()
                .frame(width: width)
        }
    }

    @ViewBuilder
    private func segmented<Value: Hashable>(
        selection: Binding<Value>,
        width: CGFloat,
        help: String,
        options: [(value: Value, label: String)]
    ) -> some View {
        if staticRendering {
            HStack(spacing: 0) {
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                    Text(option.label)
                        .font(Theme.control)
                        .foregroundColor(option.value == selection.wrappedValue
                                         ? Theme.textPrimary
                                         : Theme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 3)
                        .background(option.value == selection.wrappedValue
                                    ? Theme.contentBackground
                                    : Color.clear)
                }
            }
            .frame(width: width)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                    .fill(Theme.tabStripBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                    .strokeBorder(Theme.inputBorder, lineWidth: Theme.hairline)
            )
            .help(help)
        } else {
            Picker("", selection: selection) {
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                    Text(option.label).tag(option.value)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: width)
            .help(help)
        }
    }

    // MARK: Sections

    private var cappedSection: some View {
        VStack(alignment: .leading, spacing: Theme.gapInline) {
            Toggle("Capped collection", isOn: $draft.capped)
                .font(Theme.control)
                .disabled(!draft.cappedAvailable)
                .help(draft.cappedAvailable
                      ? "A fixed-size collection that overwrites its oldest documents"
                      : "Capped collections cannot also be time-series or clustered")
            if draft.capped {
                FormRow(label: "Size (MB)") {
                    editor("16", text: $draft.cappedSizeMB, width: 120)
                }
                FormRow(label: "Max documents") {
                    editor("no limit", text: $draft.cappedMaxDocuments, width: 120)
                }
            }
        }
    }

    private var timeSeriesSection: some View {
        VStack(alignment: .leading, spacing: Theme.gapInline) {
            Toggle("Time-series collection", isOn: $draft.timeSeries)
                .font(Theme.control)
                .disabled(!draft.timeSeriesAvailable)
                .help(draft.timeSeriesAvailable
                      ? "Optimised storage for measurements recorded over time"
                      : "Time-series collections cannot also be capped or clustered")
            if draft.timeSeries {
                FormRow(label: "Time field") {
                    editor("timestamp", text: $draft.timeField)
                }
                FormRow(label: "Meta field") {
                    editor("optional", text: $draft.metaField)
                }
                FormRow(label: "Granularity") {
                    segmented(
                        selection: $draft.granularity,
                        width: 240,
                        help: "How far apart consecutive measurements typically are",
                        options: TimeSeriesGranularity.allCases.map { ($0, $0.label) }
                    )
                }
            }
        }
    }

    private var clusteredSection: some View {
        Toggle("Clustered index on _id", isOn: $draft.clustered)
            .font(Theme.control)
            .disabled(!draft.clusteredAvailable)
            .help(draft.clusteredAvailable
                  ? "Stores documents in _id order — no secondary _id index is built"
                  : "A clustered collection cannot also be capped or time-series")
    }

    private var collationSection: some View {
        VStack(alignment: .leading, spacing: Theme.gapInline) {
            FormRow(label: "Collation") {
                Picker("", selection: $draft.collationLocale) {
                    ForEach(CollationLocale.all) { locale in
                        Text(locale.label).tag(locale.id)
                    }
                }
                .labelsHidden()
                .frame(width: 260)
                .help("Default string comparison rules for this collection")
            }
            Toggle("Case-insensitive comparisons", isOn: $draft.caseInsensitive)
                .font(Theme.control)
                .help("Shortcut for strength 2 — “Ada” and “ada” compare equal")
            if draft.caseInsensitive, draft.collationLocale == CollationLocale.simple.id {
                Text("Case-insensitive comparison needs a language; “\(CollationLocale.defaultLanguage.label)” "
                     + "will be used.")
                    .font(Theme.caption)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var validatorSection: some View {
        VStack(alignment: .leading, spacing: Theme.gapInline) {
            Toggle("Add a JSON Schema validator", isOn: $draft.addsValidator)
                .font(Theme.control)
                .disabled(!draft.validatorAvailable)
                .help(draft.validatorAvailable
                      ? "Documents are checked against this schema on write"
                      : "Time-series collections do not support validators")
            if draft.addsValidator {
                BSONSeedEditor(text: $draft.validatorText, error: draft.validatorError)
                FormRow(label: "Level") {
                    segmented(
                        selection: $draft.validationLevel,
                        width: 240,
                        help: "Which documents the validator is applied to",
                        options: [("off", "Off"), ("moderate", "Moderate"), ("strict", "Strict")]
                    )
                }
                FormRow(label: "Action") {
                    segmented(
                        selection: $draft.validationAction,
                        width: 160,
                        help: "Whether a failing write is rejected or only logged",
                        options: [("warn", "Warn"), ("error", "Error")]
                    )
                }
            }
        }
    }
}

// MARK: - Shared small views

/// Inline burnt-orange validation line under a field (STATE-3).
struct OverviewValidationLine: View {
    let message: String?

    var body: some View {
        if let message {
            Text(message)
                .font(Theme.caption)
                .foregroundColor(Theme.errorText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Error: \(message)")
        }
    }
}

/// Mono BSON editor used for the validator seed: live parse, burnt-orange error, no fake
/// syntax colouring it cannot deliver.
struct BSONSeedEditor: View {
    @Binding var text: String
    let error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapLabel) {
            TextEditor(text: $text)
                .font(Theme.monoField)
                .foregroundColor(Theme.textPrimary)
                .scrollContentBackground(.hidden)
                .background(Theme.contentBackground)
                .frame(height: 150)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                        .strokeBorder(error == nil ? Theme.inputBorder : Theme.errorBorder, lineWidth: Theme.hairline)
                )
                .accessibilityLabel("Validator document")
            OverviewValidationLine(message: error)
        }
    }
}

// MARK: - Previews

#Preview("Create collection") {
    CreateCollectionSheet(
        database: "shop",
        existingNames: ["orders", "customers"],
        create: { _, _ in },
        cancel: {}
    )
}
