import SwiftUI

// MARK: - Badges

/// The one READ-ONLY badge every editing sheet shows on a CONN-8 profile.
enum DocumentSheetBadges {
    static let readOnly = (text: "READ-ONLY", spoken: "Read-only connection")
}

// MARK: - Mono panel

/// A fixed-height mono panel: scrolls in the app, laid out flat when rendering statically.
///
/// `ImageRenderer` cannot rasterise the contents of a `ScrollView` — it draws the frame and
/// nothing inside it — so a snapshot of a scrolling panel would be a lie about an empty box.
/// The static branch draws the same text, clipped to the same height.
struct MonoPanel<Content: View>: View {

    let height: CGFloat
    var background: Color = Theme.contentBackground
    @ViewBuilder var content: () -> Content

    @Environment(\.documentsStaticRendering) private var staticRendering

    var body: some View {
        Group {
            if staticRendering {
                content()
                    .padding(Theme.step2)
                    .frame(maxWidth: .infinity, maxHeight: height, alignment: .topLeading)
                    .clipped()
            } else {
                ScrollView {
                    content()
                        .padding(Theme.step2)
                }
                .frame(maxHeight: height)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .fill(background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
        )
    }
}

// MARK: - Sheet chrome

/// The shared shell of every document-editing sheet: title row, body, footer.
///
/// Same card as the connection editor (2d) — 11 pt radius, 18 pt gutters, sheet background, a
/// footer strip — so the two sheet families read as one design language.
struct DocumentSheetCard<Body: View, Footer: View>: View {

    let title: String
    let subtitle: String
    /// Optional badge on the right of the title row, e.g. READ-ONLY.
    var trailingBadge: (text: String, spoken: String)?
    @ViewBuilder var content: () -> Body
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.gapInline) {
                Text(title)
                    .font(Theme.sheetTitle)
                    .foregroundColor(Theme.textPrimary)

                Text(subtitle)
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: Theme.gapInline)

                if let trailingBadge {
                    OutlineBadge(text: trailingBadge.text, accessibilityText: trailingBadge.spoken)
                }
            }
            .padding(.horizontal, DocumentEditMetrics.gutter)
            .padding(.top, 14)
            .padding(.bottom, 12)

            content()
                .padding(.horizontal, DocumentEditMetrics.gutter)

            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline).padding(.top, 14)

            footer()
                .padding(.horizontal, DocumentEditMetrics.gutter)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .background(Theme.sheetFooterBackground)
        }
        .frame(width: DocumentEditMetrics.sheetWidth)
        .background(Theme.sheetBackground)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSheet, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusSheet, style: .continuous)
                .strokeBorder(Color.black.opacity(0.1), lineWidth: Theme.hairline)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title), \(subtitle)")
    }
}

// MARK: - Insert / clone sheet (CRUD-1, CRUD-4)

struct DocumentInsertSheet: View {

    @ObservedObject var model: DocumentInsertModel
    var close: () -> Void

    var body: some View {
        DocumentSheetCard(
            title: model.title,
            subtitle: model.subtitle,
            trailingBadge: model.blockedReason == nil ? nil : DocumentSheetBadges.readOnly
        ) {
            VStack(alignment: .leading, spacing: Theme.gapInline) {
                BSONEditorBox(
                    text: $model.draft.text,
                    caret: $model.caretRequest,
                    accessibilityLabel: "Document to insert",
                    isEditable: model.blockedReason == nil,
                    isInvalid: !model.status.isValid,
                    onEscape: close
                )
                BSONParseStatusLine(status: model.status) { model.focusParsePosition($0) }
            }
        } footer: {
            HStack(spacing: Theme.gapInline) {
                Text("ObjectId(…), ISODate(…) and NumberDecimal(…) are accepted.")
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)

                Spacer(minLength: Theme.gapInline)

                SecondaryButton("Cancel", shortcutText: "esc", action: close)
                    .keyboardShortcut(.cancelAction)

                AccentButton(
                    "Insert",
                    command: .save,
                    prominent: true,
                    help: model.insertHelp
                ) {
                    Task { if await model.insert() { close() } }
                }
                .disabled(!model.canInsert)
                // The button shows a ⌘S hint; nothing else in a sheet binds it, so bind it here.
                .keyboardShortcut("s", modifiers: .command)
            }
        }
    }
}

// MARK: - Edit sheet (CRUD-2)

struct DocumentEditSheet: View {

    @ObservedObject var model: DocumentEditModel
    var close: () -> Void

    var body: some View {
        DocumentSheetCard(
            title: model.title,
            subtitle: model.subtitle,
            trailingBadge: model.blockedReason == nil ? nil : DocumentSheetBadges.readOnly
        ) {
            VStack(alignment: .leading, spacing: Theme.gapInline) {
                LockedIdentifierLine(text: model.identifierText, typeName: model.identifierTypeName)

                BSONEditorBox(
                    text: $model.draft.text,
                    caret: $model.caretRequest,
                    accessibilityLabel: "Document body",
                    isEditable: model.blockedReason == nil,
                    isInvalid: !model.status.isValid,
                    onEscape: close
                )

                BSONParseStatusLine(status: model.status) { model.focusParsePosition($0) }
            }
        } footer: {
            HStack(spacing: Theme.gapInline) {
                if model.isDirty {
                    Text("Unsaved changes")
                        .font(Theme.caption)
                        .foregroundColor(Theme.warningText)
                }

                Spacer(minLength: Theme.gapInline)

                SecondaryButton("Cancel", shortcutText: "esc", action: close)
                    .keyboardShortcut(.cancelAction)

                AccentButton("Save", command: .save, prominent: true, help: model.saveHelp) {
                    Task {
                        if await model.save() == .saved { close() }
                    }
                }
                .disabled(!model.canSave)
                .keyboardShortcut("s", modifiers: .command)
            }
        }
        .overlay {
            if let conflict = model.conflict {
                DocumentConflictDialog(
                    conflict: conflict,
                    namespaceText: model.subtitle,
                    resolve: { choice in
                        Task {
                            switch choice {
                            case .overwrite:
                                if await model.overwrite() == .saved { close() }
                            case .reload:
                                await model.reloadFromServer()
                            case .cancel:
                                model.dismissConflict()
                            }
                        }
                    }
                )
            }
        }
    }
}

// MARK: - Conflict dialog (CRUD-2)

/// The optimistic-concurrency warning: amber (a conflict is a warning, not a destructive act),
/// with the server's current version shown so the choice is informed.
struct DocumentConflictDialog: View {

    let conflict: DocumentConflict
    let namespaceText: String
    let resolve: (DocumentConflictChoice) -> Void

    var body: some View {
        ZStack {
            Theme.sheetScrim.opacity(0.55).ignoresSafeArea()

            VStack(alignment: .leading, spacing: Theme.gapRow) {
                HStack(spacing: Theme.gapInline) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(Theme.warningDot)
                        .accessibilityHidden(true)
                    Text("Document changed on the server")
                        .font(Theme.title)
                        .foregroundColor(Theme.textPrimary)
                }

                Text(conflict.summary)
                    .font(Theme.body)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Overwrite replaces the server's version with yours. Reload throws your edits away and loads theirs.")
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                MonoPanel(height: 150) {
                    Text(conflict.serverText)
                        .font(Theme.monoSmall)
                        .foregroundColor(Theme.textPrimarySoft)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }

                HStack(spacing: Theme.gapInline) {
                    Spacer(minLength: 0)
                    SecondaryButton("Cancel", shortcutText: "esc", help: "Keep editing; nothing is written") {
                        resolve(.cancel)
                    }
                    .keyboardShortcut(.cancelAction)
                    SecondaryButton("Reload", help: "Discard your edits and load the server's version") {
                        resolve(.reload)
                    }
                    AccentButton("Overwrite", prominent: true, help: "Write your version over the server's") {
                        resolve(.overwrite)
                    }
                }
            }
            .padding(Theme.padCard)
            .frame(width: 420)
            .background(Theme.sheetBackground)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSheet, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusSheet, style: .continuous)
                    .strokeBorder(Theme.warningBorder, lineWidth: Theme.hairline)
            )
            .shadow(
                color: Theme.sheetShadow.color,
                radius: Theme.sheetShadow.radius,
                y: Theme.sheetShadow.y
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Conflict in \(namespaceText): \(conflict.summary)")
    }
}

// MARK: - Inspector (CTX-5 View Document…)

struct DocumentInspectSheet: View {

    @ObservedObject var model: DocumentInspectModel
    var close: () -> Void

    var body: some View {
        DocumentSheetCard(
            title: "View document",
            subtitle: model.namespaceText,
            trailingBadge: ("READ ONLY", "Read only view of this document")
        ) {
            VStack(alignment: .leading, spacing: Theme.gapInline) {
                LockedIdentifierLine(text: model.identifierText, typeName: model.identifierTypeName)
                BSONEditorBox(
                    text: .constant(model.text),
                    accessibilityLabel: "Document contents",
                    isEditable: false,
                    onEscape: close
                )
            }
        } footer: {
            HStack(spacing: Theme.gapInline) {
                Spacer(minLength: 0)
                SecondaryButton("Copy Document", command: .copyDocument) { model.copyDocument() }
                AccentButton("Done", shortcutText: "esc", prominent: true, action: close)
                    .keyboardShortcut(.cancelAction)
            }
        }
    }
}

// MARK: - Bulk sheets (CRUD-5)

/// The read-only mono echo of the query bar's filter that both bulk sheets open with.
struct BulkFilterEcho: View {

    let text: String
    let matchText: String
    let tone: MessageTone
    let isCounting: Bool

    @Environment(\.documentsStaticRendering) private var staticRendering

    var body: some View {
        // The label names the panel below it, and the match count is that panel's own reading, so
        // both sit a `gapLabel` from what they describe rather than floating between the two.
        VStack(alignment: .leading, spacing: Theme.gapLabel) {
            SectionLabel("FILTER (FROM THE QUERY BAR)")

            MonoPanel(height: 78, background: Theme.tabStripBackground) {
                Text(QueryEditorField.highlighted(text))
                    .font(Theme.monoField)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .help("Change the filter in the query bar to change what this affects")

            HStack(spacing: Theme.gapInline) {
                if isCounting && !staticRendering {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.7)
                        .frame(width: 12, height: 12)
                        .accessibilityHidden(true)
                }
                Text(matchText)
                    .font(Theme.monoSmall)
                    .foregroundColor(tone == .neutral ? Theme.textSecondary : tone.foreground)
            }
            .accessibilityLabel(matchText)
        }
    }
}

struct BulkUpdateSheet: View {

    @ObservedObject var model: BulkUpdateModel
    var close: () -> Void

    @Environment(\.documentsStaticRendering) private var staticRendering

    var body: some View {
        DocumentSheetCard(
            title: model.title,
            subtitle: model.namespaceText,
            trailingBadge: model.blockedReason == nil ? nil : DocumentSheetBadges.readOnly
        ) {
            VStack(alignment: .leading, spacing: Theme.gapRow) {
                BulkFilterEcho(
                    text: model.filterText,
                    matchText: model.matchText,
                    tone: model.matchTone,
                    isCounting: model.match.isCounting
                )

                VStack(alignment: .leading, spacing: Theme.gapLabel) {
                    SectionLabel("UPDATE")
                    BSONEditorBox(
                        text: $model.draft.text,
                        caret: $model.caretRequest,
                        accessibilityLabel: "Update document",
                        isEditable: model.blockedReason == nil,
                        isInvalid: !model.status.isValid,
                        height: DocumentEditMetrics.bulkEditorHeight,
                        onEscape: close
                    )
                    BSONParseStatusLine(status: model.status) { model.focusParsePosition($0) }
                }
            }
        } footer: {
            HStack(spacing: Theme.gapInline) {
                Spacer(minLength: 0)
                SecondaryButton("Cancel", shortcutText: "esc", action: close)
                    .keyboardShortcut(.cancelAction)
                AccentButton("Run Update…", prominent: true, help: model.runHelp) {
                    Task { if await model.run() { close() } }
                }
                .disabled(!model.canRun)
            }
        }
        .onAppear { if !staticRendering { model.refreshMatchCount() } }
        .onDisappear { model.cancelCounting() }
    }
}

struct BulkDeleteSheet: View {

    @ObservedObject var model: BulkDeleteModel
    var close: () -> Void

    @Environment(\.documentsStaticRendering) private var staticRendering

    var body: some View {
        DocumentSheetCard(
            title: model.title,
            subtitle: model.namespaceText,
            trailingBadge: model.blockedReason == nil ? nil : DocumentSheetBadges.readOnly
        ) {
            VStack(alignment: .leading, spacing: Theme.gapRow) {
                BulkFilterEcho(
                    text: model.filterText,
                    matchText: model.matchText,
                    tone: model.matchTone,
                    isCounting: model.match.isCounting
                )

                MessageBanner(
                    tone: .warning,
                    text: model.matchesWholeCollection
                        ? "The filter is empty — this deletes every document in \(model.namespaceText)."
                        : "Deleting is permanent. Kalki asks you to confirm the exact count before anything is removed."
                )
            }
        } footer: {
            HStack(spacing: Theme.gapInline) {
                Spacer(minLength: 0)
                SecondaryButton("Cancel", shortcutText: "esc", action: close)
                    .keyboardShortcut(.cancelAction)
                Button("Delete Matching…") {
                    Task { if await model.run() { close() } }
                }
                .buttonStyle(.kalkiDestructive)
                .disabled(!model.canRun)
                .help(model.runHelp)
            }
        }
        .onAppear { if !staticRendering { model.refreshMatchCount() } }
        .onDisappear { model.cancelCounting() }
    }
}
