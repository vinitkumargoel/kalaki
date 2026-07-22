import SwiftUI

// MARK: - Text input

/// A Kalaki-chromed text input that can render statically.
///
/// `ImageRenderer` cannot rasterise AppKit-backed editors (they come out as a hazard bar), so the
/// snapshot cases render the same chrome around plain text. The app always uses the editor.
struct IndexTextField: View {

    let placeholder: String
    @Binding var text: String
    var mono: Bool = false
    var invalid: Bool = false
    var staticRendering: Bool = false
    var accessibilityName: String

    var body: some View {
        Group {
            if staticRendering {
                Text(text.isEmpty ? placeholder : text)
                    .font(mono ? Theme.monoData : Theme.body)
                    .foregroundColor(text.isEmpty ? Theme.textTertiary : Theme.textPrimarySoft)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                            .fill(Theme.contentBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                            .strokeBorder(
                                invalid ? Theme.errorBorder : Theme.inputBorder,
                                lineWidth: Theme.hairline
                            )
                    )
            } else {
                TextField(placeholder, text: $text)
                    .kalakiField(mono: mono, invalid: invalid)
            }
        }
        .accessibilityLabel(accessibilityName)
    }
}

// MARK: - Static segmented control

/// The snapshot stand-in for `.pickerStyle(.segmented)`, which is AppKit-backed and rasterises as
/// a hazard bar under `ImageRenderer`. The app always uses the real `Picker`.
struct StaticSegments: View {

    let titles: [String]
    let selected: Int
    var accessibilityName: String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(titles.enumerated()), id: \.offset) { offset, title in
                Text(title)
                    .font(Theme.body)
                    .foregroundColor(offset == selected ? Theme.textPrimary : Theme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                            .fill(offset == selected ? Theme.contentBackground : Color.clear)
                    )
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusField + 2, style: .continuous)
                .fill(Theme.segmentedBackground)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(accessibilityName): \(titles.indices.contains(selected) ? titles[selected] : "")")
    }
}

// MARK: - Create Index sheet (IDX-2)

/// Builds one `createIndexes` command. Every option maps 1:1 onto a server field; nothing here
/// is decorative, and a rejection from the server is shown in the sheet in the server's own words.
struct CreateIndexSheet: View {

    @ObservedObject var model: CreateIndexModel
    let collection: String
    /// Runs the create. Throws so the server's message reaches ``CreateIndexModel/serverError``.
    let create: (BSONDocument, CreateIndexOptions) async throws -> Void
    let dismiss: () -> Void
    /// Snapshot rendering: draw fields as static text (see ``IndexTextField``).
    var staticRendering: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerSection
            if staticRendering {
                // `ImageRenderer` gives a `ScrollView` no viewport and rasterises its content as an
                // empty band, so snapshots lay the same form out at its natural height.
                form
            } else {
                ScrollView { form }
            }
            footerSection
        }
        .frame(width: 560, height: staticRendering ? nil : 620)
        .background(Theme.sheetBackground)
        .onAppear { model.loadFieldSuggestions() }
        .onDisappear { model.cancelSampling() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Create index on \(collection)")
    }

    // MARK: Form

    private var form: some View {
        VStack(alignment: .leading, spacing: Theme.spacing12) {
            modePicker
            if model.mode == .fields { fieldRows } else { specialSection }
            Divider().overlay(Theme.borderHairlineWarm)
            optionsSection
            nameSection
            if let message = model.validationError, model.serverError == nil {
                inlineError(message)
            }
            if let message = model.serverError {
                ErrorBanner(
                    text: "The server rejected this index.",
                    detail: message,
                    initiallyExpanded: true
                )
            }
        }
        .padding(.horizontal, Theme.spacing20)
        .padding(.bottom, Theme.spacing16)
    }

    // MARK: Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: Theme.spacing4) {
            Text("New index on \(collection)")
                .font(Theme.sheetTitle)
                .foregroundColor(Theme.textPrimary)
            Text("The server builds the index as soon as this is submitted. "
                 + "Order matters: a compound index can only serve queries that use a prefix of its keys.")
                .font(Theme.footnote)
                .foregroundColor(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Theme.spacing20)
        .padding(.top, Theme.spacing20)
        .padding(.bottom, Theme.spacing14)
    }

    // MARK: Shape

    @ViewBuilder
    private var modePicker: some View {
        if staticRendering {
            StaticSegments(
                titles: CreateIndexModel.Mode.allCases.map(\.title),
                selected: CreateIndexModel.Mode.allCases.firstIndex(of: model.mode) ?? 0,
                accessibilityName: "Index shape"
            )
        } else {
            Picker("Index shape", selection: $model.mode) {
                ForEach(CreateIndexModel.Mode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Index shape")
        }
    }

    private var fieldRows: some View {
        VStack(alignment: .leading, spacing: Theme.spacing6) {
            SectionLabel("KEYS", trailingNote: model.isSamplingFields ? "sampling field names…" : nil)
            ForEach(model.rows) { row in
                fieldRow(row)
            }
            SecondaryButton("＋ Add Field", help: "Add another key to this compound index") {
                model.addRow()
            }
        }
    }

    private func fieldRow(_ row: CreateIndexModel.FieldRow) -> some View {
        let binding = Binding<CreateIndexModel.FieldRow>(
            get: { model.rows.first { $0.id == row.id } ?? row },
            set: { updated in
                guard let index = model.rows.firstIndex(where: { $0.id == row.id }) else { return }
                model.rows[index] = updated
            }
        )
        let suggestions = model.suggestions(for: row)

        return HStack(spacing: Theme.spacing6) {
            IndexTextField(
                placeholder: "field.path",
                text: binding.name,
                mono: true,
                staticRendering: staticRendering,
                accessibilityName: "Field name"
            )

            if !suggestions.isEmpty {
                Menu {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button(suggestion) { binding.wrappedValue.name = suggestion }
                    }
                } label: {
                    Image(systemName: "text.magnifyingglass")
                        .font(Theme.control)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 22)
                .help("Field names found in a live sample of \(collection)")
                .accessibilityLabel("Field name suggestions")
            }

            Button {
                binding.wrappedValue.descending.toggle()
            } label: {
                Text(binding.wrappedValue.descending ? "↓" : "↑")
                    .font(Theme.monoField)
                    .frame(width: 16)
            }
            .buttonStyle(SecondaryButtonStyle())
            .help(binding.wrappedValue.descending
                  ? "Descending (-1) — click for ascending"
                  : "Ascending (1) — click for descending")
            .accessibilityLabel(binding.wrappedValue.descending ? "Descending" : "Ascending")

            Button {
                model.move(row, by: -1)
            } label: {
                Image(systemName: "arrow.up")
            }
            .buttonStyle(IconButtonStyle())
            .disabled(!model.canMove(row, by: -1))
            .help("Move this key earlier in the index")
            .accessibilityLabel("Move key up")

            Button {
                model.move(row, by: 1)
            } label: {
                Image(systemName: "arrow.down")
            }
            .buttonStyle(IconButtonStyle())
            .disabled(!model.canMove(row, by: 1))
            .help("Move this key later in the index")
            .accessibilityLabel("Move key down")

            Button {
                model.removeRow(row)
            } label: {
                Image(systemName: "minus")
            }
            .buttonStyle(IconButtonStyle())
            .disabled(model.rows.count <= 1)
            .help(model.rows.count <= 1 ? "An index needs at least one key" : "Remove this key")
            .accessibilityLabel("Remove key")
        }
    }

    private var specialSection: some View {
        VStack(alignment: .leading, spacing: Theme.spacing8) {
            SectionLabel("SPECIAL TYPE")
            if staticRendering {
                StaticSegments(
                    titles: CreateIndexModel.SpecialType.allCases.map(\.title),
                    selected: CreateIndexModel.SpecialType.allCases.firstIndex(of: model.specialType) ?? 0,
                    accessibilityName: "Special index type"
                )
            } else {
                Picker("Type", selection: $model.specialType) {
                    ForEach(CreateIndexModel.SpecialType.allCases) { type in
                        Text(type.title).tag(type)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("Special index type")
            }

            Text(model.specialType.help)
                .font(Theme.caption)
                .foregroundColor(Theme.textTertiary)

            FormRow(label: model.specialType == .wildcard ? "Pattern" : "Field") {
                IndexTextField(
                    placeholder: model.specialType.fieldPrompt,
                    text: $model.specialField,
                    mono: true,
                    staticRendering: staticRendering,
                    accessibilityName: model.specialType == .wildcard ? "Wildcard pattern" : "Field name"
                )
            }
        }
    }

    // MARK: Options

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: Theme.spacing10) {
            SectionLabel("OPTIONS")

            Toggle("Unique — reject duplicate keys", isOn: $model.unique)
                .help("Adds unique: true. Creation fails if the collection already holds duplicates.")
            Toggle("Sparse — skip documents without the field", isOn: $model.sparse)
                .disabled(model.partialEnabled)
                .help(model.partialEnabled
                      ? "MongoDB does not allow sparse together with a partial filter expression — "
                        + "the filter already decides which documents are indexed."
                      : "Adds sparse: true. The index leaves out documents that lack the indexed field.")
            Toggle("Hidden — build it but keep it from the planner", isOn: $model.hidden)
                .help("Adds hidden: true. Useful to rehearse dropping an index without losing it.")

            HStack(spacing: Theme.spacing8) {
                Toggle("Expire documents after", isOn: $model.ttlEnabled)
                    .disabled(!model.ttlAvailable)
                    .help(model.ttlBlockedReason ?? "Adds expireAfterSeconds — the server deletes documents "
                          + "once the indexed date is older than this.")
                IndexTextField(
                    placeholder: "3600",
                    text: $model.ttlSecondsText,
                    mono: true,
                    staticRendering: staticRendering,
                    accessibilityName: "Seconds before documents expire"
                )
                .frame(width: 90)
                .disabled(!model.ttlEnabled || !model.ttlAvailable)
                Text("seconds")
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondary)
            }
            if let reason = model.ttlBlockedReason {
                Text(reason)
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Toggle("Partial filter expression", isOn: $model.partialEnabled)
                .help("Adds partialFilterExpression — only documents matching this filter are indexed.")
            if model.partialEnabled {
                IndexTextField(
                    placeholder: "{ \"status\": \"active\" }",
                    text: $model.partialText,
                    mono: true,
                    invalid: partialParseFailed,
                    staticRendering: staticRendering,
                    accessibilityName: "Partial filter expression"
                )
            }

            Toggle("Case-insensitive comparisons", isOn: $model.caseInsensitive)
                .disabled(model.showsFullCollation)
                .help(model.showsFullCollation
                      ? "Set the strength directly in the collation fields below."
                      : "Shortcut for collation { locale: \"en\", strength: 2 }.")

            DisclosureGroup(isExpanded: $model.showsFullCollation) {
                HStack(spacing: Theme.spacing8) {
                    IndexTextField(
                        placeholder: "en",
                        text: $model.collationLocale,
                        mono: true,
                        staticRendering: staticRendering,
                        accessibilityName: "Collation locale"
                    )
                    .frame(width: 120)
                    if staticRendering {
                        // `Stepper` is AppKit-backed and rasterises as a hazard bar.
                        HStack(spacing: Theme.spacing4) {
                            Text("Strength \(model.collationStrength)")
                                .font(Theme.body)
                                .foregroundColor(Theme.textPrimarySoft)
                            Text("－ ＋")
                                .font(Theme.monoField)
                                .foregroundColor(Theme.textTertiary)
                        }
                        .accessibilityLabel("Collation strength \(model.collationStrength)")
                    } else {
                        Stepper(
                            "Strength \(model.collationStrength)",
                            value: $model.collationStrength,
                            in: 1...5
                        )
                        .help("ICU collation strength: 1 base letters, 2 also accents (both ignore case), "
                              + "3 case-sensitive, 4 punctuation, 5 identical.")
                    }
                }
                .padding(.top, Theme.spacing6)
            } label: {
                Text("Full collation")
                    .font(Theme.body)
                    .foregroundColor(Theme.textSecondary)
            }
        }
    }

    private var partialParseFailed: Bool {
        guard model.partialEnabled else { return false }
        return (try? BSONBridge.parseRelaxed(model.partialText)) == nil
    }

    // MARK: Name

    private var nameSection: some View {
        FormRow(
            label: "Name",
            note: model.nameOverride.trimmingCharacters(in: .whitespaces).isEmpty
                ? "Auto-generated from the keys. Type here to override it."
                : nil
        ) {
            IndexTextField(
                placeholder: model.autoName.isEmpty ? "status_1_placedAt_-1" : model.autoName,
                text: $model.nameOverride,
                mono: true,
                staticRendering: staticRendering,
                accessibilityName: "Index name"
            )
        }
    }

    private func inlineError(_ message: String) -> some View {
        Text(message)
            .font(Theme.caption)
            .foregroundColor(Theme.errorText)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("Error: \(message)")
    }

    // MARK: Footer

    private var footerSection: some View {
        HStack(spacing: Theme.spacing8) {
            if model.isSubmitting {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text("Building on the server…")
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondary)
            } else if !model.effectiveName.isEmpty {
                MonoText(model.effectiveName, color: Theme.textTertiary, size: 10.5)
                    .fixedSize()
            }
            Spacer()
            SecondaryButton(
                "Cancel",
                help: model.isSubmitting
                    ? "The index is already being built on the server"
                    : "Close without creating an index"
            ) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(model.isSubmitting)
            AccentButton(
                "Create Index",
                help: model.isSubmitting
                    ? "Creating the index…"
                    : (model.validationError ?? "Build this index on the server")
            ) {
                Task {
                    if await model.submit(create) { dismiss() }
                }
            }
            .disabled(!model.canSubmit)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, Theme.spacing20)
        .padding(.vertical, Theme.spacing12)
        .frame(maxWidth: .infinity)
        .background(Theme.sheetFooterBackground)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.borderStrong).frame(height: Theme.hairline)
        }
    }
}
