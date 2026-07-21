import SwiftUI

// MARK: - Name validation

/// MongoDB namespace rules, applied before a command is ever sent so the user gets an inline
/// reason instead of a server error.
enum MongoNameRules {

    /// Characters MongoDB forbids in a database name.
    static let forbiddenInDatabase = CharacterSet(charactersIn: "/\\. \"$*<>:|?")

    static func databaseError(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "Enter a database name." }
        if trimmed.utf8.count > 63 { return "Database names are limited to 63 bytes." }
        if trimmed.rangeOfCharacter(from: forbiddenInDatabase) != nil {
            return "A database name cannot contain / \\ . \" $ * < > : | ? or a space."
        }
        return nil
    }

    static func collectionError(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "Enter a collection name." }
        if trimmed.hasPrefix("system.") { return "Names starting with “system.” are reserved." }
        if trimmed.contains("$") { return "A collection name cannot contain $." }
        if trimmed.contains("\0") { return "A collection name cannot contain a null character." }
        if trimmed.utf8.count > 235 { return "Collection names are limited to 235 bytes." }
        return nil
    }
}

// MARK: - Sheet chrome

/// The shared sheet frame (design 2d): title, body, footer with Cancel plus a primary action.
struct WorkspaceSheetFrame<Content: View>: View {

    let title: String
    let subtitle: String?
    let confirmTitle: String
    let confirmEnabled: Bool
    let confirm: () -> Void
    let cancel: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.spacing4) {
                Text(title)
                    .font(Theme.sheetTitle)
                    .foregroundColor(Theme.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(Theme.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, Theme.spacing20)
            .padding(.top, Theme.spacing20)
            .padding(.bottom, Theme.spacing14)

            VStack(alignment: .leading, spacing: Theme.spacing12) {
                content()
            }
            .padding(.horizontal, Theme.spacing20)
            .padding(.bottom, Theme.spacing20)

            HStack(spacing: Theme.spacing8) {
                Spacer()
                SecondaryButton("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                AccentButton(confirmTitle, action: confirm)
                    .disabled(!confirmEnabled)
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
        .frame(width: 460)
        .background(Theme.sheetBackground)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// Inline burnt-orange validation line under a field (STATE-3).
private struct ValidationLine: View {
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

// MARK: - CTX-1 · Create Database…

/// MongoDB creates a database lazily, so this sheet asks for its first collection too.
struct CreateDatabaseSheet: View {

    let profileName: String
    let existingNames: [String]
    let create: (String, String) -> Void
    let cancel: () -> Void

    @State private var name = ""
    @State private var collection = ""

    private var nameError: String? {
        if let error = MongoNameRules.databaseError(name) { return error }
        if existingNames.contains(name.trimmingCharacters(in: .whitespaces)) {
            return "A database with that name already exists."
        }
        return nil
    }

    private var collectionError: String? { MongoNameRules.collectionError(collection) }

    var body: some View {
        WorkspaceSheetFrame(
            title: "Create database",
            subtitle: "MongoDB creates a database when its first collection is created, so “\(profileName)” "
                + "needs both names now.",
            confirmTitle: "Create Database",
            confirmEnabled: nameError == nil && collectionError == nil,
            confirm: {
                create(
                    name.trimmingCharacters(in: .whitespaces),
                    collection.trimmingCharacters(in: .whitespaces)
                )
            },
            cancel: cancel
        ) {
            FormRow(label: "Database") {
                TextField("orders_archive", text: $name).mangoField()
            }
            ValidationLine(message: name.isEmpty ? nil : nameError)
            FormRow(label: "First collection") {
                TextField("events", text: $collection).mangoField()
            }
            ValidationLine(message: collection.isEmpty ? nil : collectionError)
        }
    }
}

// MARK: - CTX-2 · New Collection…

/// Create Collection (CTX-2 / ⌘⇧N). Capped and time-series options are the ones `create`
/// accepts without an enterprise feature.
struct NewCollectionSheet: View {

    let database: String
    let existingNames: [String]
    let create: (String, CreateCollectionOptions) -> Void
    let cancel: () -> Void

    @State private var name = ""
    @State private var capped = false
    @State private var cappedSizeMB = "16"
    @State private var cappedMaxDocuments = ""
    @State private var timeSeries = false
    @State private var timeField = ""
    @State private var metaField = ""

    private var nameError: String? {
        if let error = MongoNameRules.collectionError(name) { return error }
        if existingNames.contains(name.trimmingCharacters(in: .whitespaces)) {
            return "A collection with that name already exists in \(database)."
        }
        return nil
    }

    private var optionError: String? {
        if capped, Int(cappedSizeMB) == nil || (Int(cappedSizeMB) ?? 0) <= 0 {
            return "Capped size must be a positive number of megabytes."
        }
        if timeSeries, timeField.trimmingCharacters(in: .whitespaces).isEmpty {
            return "A time-series collection needs a time field."
        }
        return nil
    }

    var body: some View {
        WorkspaceSheetFrame(
            title: "New collection in \(database)",
            subtitle: nil,
            confirmTitle: "Create Collection",
            confirmEnabled: nameError == nil && optionError == nil,
            confirm: { create(name.trimmingCharacters(in: .whitespaces), options()) },
            cancel: cancel
        ) {
            FormRow(label: "Name") {
                TextField("events", text: $name).mangoField()
            }
            ValidationLine(message: name.isEmpty ? nil : nameError)

            Toggle("Capped collection", isOn: $capped)
                .font(Theme.control)
                .disabled(timeSeries)
                .help("A fixed-size collection that overwrites its oldest documents")
            if capped {
                FormRow(label: "Size (MB)") {
                    TextField("16", text: $cappedSizeMB).mangoField().frame(width: 120)
                }
                FormRow(label: "Max documents") {
                    TextField("optional", text: $cappedMaxDocuments).mangoField().frame(width: 120)
                }
            }

            Toggle("Time-series collection", isOn: $timeSeries)
                .font(Theme.control)
                .disabled(capped)
                .help("Optimised storage for measurements recorded over time")
            if timeSeries {
                FormRow(label: "Time field") {
                    TextField("timestamp", text: $timeField).mangoField()
                }
                FormRow(label: "Meta field") {
                    TextField("optional", text: $metaField).mangoField()
                }
            }

            ValidationLine(message: optionError)
        }
    }

    private func options() -> CreateCollectionOptions {
        var options = CreateCollectionOptions()
        if capped {
            options.capped = true
            options.cappedSizeBytes = Int64(Int(cappedSizeMB) ?? 16) * 1_048_576
            if let maximum = Int64(cappedMaxDocuments) { options.cappedMaxDocuments = maximum }
        }
        if timeSeries {
            options.timeSeriesField = timeField.trimmingCharacters(in: .whitespaces)
            let meta = metaField.trimmingCharacters(in: .whitespaces)
            if !meta.isEmpty { options.timeSeriesMetaField = meta }
        }
        return options
    }
}

// MARK: - CTX-3 · Rename…

struct RenameCollectionSheet: View {

    let namespace: String
    let currentName: String
    let existingNames: [String]
    let rename: (String) -> Void
    let cancel: () -> Void

    @State private var name: String

    init(
        namespace: String,
        currentName: String,
        existingNames: [String],
        rename: @escaping (String) -> Void,
        cancel: @escaping () -> Void
    ) {
        self.namespace = namespace
        self.currentName = currentName
        self.existingNames = existingNames
        self.rename = rename
        self.cancel = cancel
        _name = State(initialValue: currentName)
    }

    private var error: String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed == currentName { return nil }
        if let error = MongoNameRules.collectionError(trimmed) { return error }
        if existingNames.contains(trimmed) { return "That name is already taken." }
        return nil
    }

    private var canRename: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return error == nil && trimmed != currentName && !trimmed.isEmpty
    }

    var body: some View {
        WorkspaceSheetFrame(
            title: "Rename collection",
            subtitle: namespace,
            confirmTitle: "Rename",
            confirmEnabled: canRename,
            confirm: { rename(name.trimmingCharacters(in: .whitespaces)) },
            cancel: cancel
        ) {
            FormRow(label: "New name") {
                TextField(currentName, text: $name).mangoField()
            }
            ValidationLine(message: error)
        }
    }
}

// MARK: - CTX-3 · Clone Collection…

struct CloneCollectionSheet: View {

    let namespace: String
    let sourceName: String
    let existingNames: [String]
    let documentCount: Int64?
    let clone: (String) -> Void
    let cancel: () -> Void

    @State private var name: String

    init(
        namespace: String,
        sourceName: String,
        existingNames: [String],
        documentCount: Int64?,
        clone: @escaping (String) -> Void,
        cancel: @escaping () -> Void
    ) {
        self.namespace = namespace
        self.sourceName = sourceName
        self.existingNames = existingNames
        self.documentCount = documentCount
        self.clone = clone
        self.cancel = cancel
        _name = State(initialValue: sourceName + "_copy")
    }

    private var error: String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if let error = MongoNameRules.collectionError(trimmed) { return error }
        if trimmed == sourceName { return "Choose a name different from the source collection." }
        if existingNames.contains(trimmed) { return "A collection with that name already exists." }
        return nil
    }

    var body: some View {
        WorkspaceSheetFrame(
            title: "Clone collection",
            subtitle: documentCount.map {
                "Copies \(ShortCount.exact($0)) documents from \(namespace) on the server. "
                    + "Indexes are not copied."
            } ?? "Copies \(namespace) on the server. Indexes are not copied.",
            confirmTitle: "Clone",
            confirmEnabled: error == nil,
            confirm: { clone(name.trimmingCharacters(in: .whitespaces)) },
            cancel: cancel
        ) {
            FormRow(label: "New collection") {
                TextField(sourceName + "_copy", text: $name).mangoField()
            }
            ValidationLine(message: error)
        }
    }
}

// MARK: - Previews

#Preview("Create database") {
    CreateDatabaseSheet(profileName: "local-dev", existingNames: ["shop"], create: { _, _ in }, cancel: {})
}

#Preview("New collection") {
    NewCollectionSheet(database: "shop", existingNames: ["orders"], create: { _, _ in }, cancel: {})
}
