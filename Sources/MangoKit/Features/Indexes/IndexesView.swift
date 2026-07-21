import SwiftUI

// MARK: - Column geometry

/// Fixed column widths for the indexes grid, shared by the header and every row so they cannot
/// drift apart (design 2f's stats table, adapted to IDX-1's columns).
enum IndexColumns {
    static let type: CGFloat = 92
    static let properties: CGFloat = 210
    static let size: CGFloat = 84
    static let usage: CGFloat = 132
    static let actions: CGFloat = 34
    static let keySpecMinimum: CGFloat = 190
    static let nameMinimum: CGFloat = 150
}

// MARK: - Tab content

/// The Indexes tab (IDX-1/2/3).
struct IndexesView: View {

    @ObservedObject var model: IndexesModel
    /// Snapshot rendering: AppKit-backed menus and editors do not rasterise, so the snapshot
    /// cases draw their static equivalents. The app always uses the live controls.
    var staticRendering: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            header
            if let staleness = model.stalenessText, model.refreshedAt != nil {
                StalenessNote(text: "Indexes and usage read \(staleness)") { model.refresh() }
            }
            if let error = model.mutationError {
                ErrorBanner(text: error, dismiss: { model.dismissMutationError() })
                    .padding(.horizontal, Theme.spacing14)
                    .padding(.vertical, Theme.spacing8)
            }
            if let status = model.buildStatus {
                buildProgress(status)
            }
            content
            footer
        }
        .background(Theme.contentBackgroundAlt)
        .onAppear {
            model.attachChrome()
            if model.phase == .idle { model.load() }
        }
        .onDisappear { model.cancelAll() }
        .sheet(isPresented: $model.isCreatePresented) {
            if let createModel = model.createModel {
                CreateIndexSheet(
                    model: createModel,
                    collection: model.collection,
                    create: { keys, options in
                        try await model.createIndex(keys: keys, options: options)
                    },
                    dismiss: { model.dismissCreate() }
                )
            }
        }
        .sheet(item: $model.hideRequest) { request in
            IndexHideConfirmSheet(
                request: request,
                confirm: { model.confirmHide() },
                cancel: { model.cancelHide() }
            )
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: Theme.spacing10) {
            Text(model.collection)
                .font(Theme.bodyStrong)
                .foregroundColor(Theme.textPrimary)
            MonoText(model.summaryText, color: Theme.textSecondarySoft, size: 11)
                .fixedSize()
            if model.profile.isReadOnly {
                ReadOnlyBadge(expanded: true)
            }
            Spacer(minLength: Theme.spacing8)

            AccentButton(
                "＋ New Index",
                help: model.canMutate
                    ? "Create an index on \(model.namespace)"
                    : model.readOnlyHelp
            ) {
                model.presentCreate()
            }
            .disabled(!model.canMutate || model.isBusy)

            IconButton(
                systemName: "arrow.clockwise",
                help: "Reload the index list and $indexStats usage"
                    + (Shortcuts.display(for: .refresh).map { " (\($0))" } ?? "")
            ) {
                model.refresh()
            }
        }
        .padding(.horizontal, Theme.spacing14)
        .frame(height: Theme.toolbarHeight)
        .background(Theme.toolbarBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
        }
    }

    private func buildProgress(_ status: String) -> some View {
        HStack(spacing: Theme.spacing8) {
            ProgressView()
                .controlSize(.small)
                .accessibilityHidden(true)
            Text(status)
                .font(Theme.footnote)
                .foregroundColor(Theme.textSecondary)
            Spacer()
        }
        .padding(.horizontal, Theme.spacing14)
        .frame(height: Theme.stalenessRowHeight)
        .background(Theme.tabStripBackground)
        .accessibilityLabel(status)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle, .loading:
            VStack(spacing: 0) {
                IndexTableHeader()
                SkeletonRows(
                    shape: .table(columns: [
                        nil,
                        IndexColumns.type,
                        IndexColumns.properties,
                        IndexColumns.size,
                        IndexColumns.usage,
                    ]),
                    rows: 5
                )
                Spacer(minLength: 0)
            }
        case .failed(let message):
            VStack(spacing: Theme.spacing12) {
                Spacer(minLength: 0)
                ErrorBanner(
                    text: "Could not read the indexes on \(model.namespace).",
                    detail: message,
                    retry: { model.refresh() },
                    initiallyExpanded: true
                )
                .frame(maxWidth: 520)
                Spacer(minLength: 0)
            }
            .padding(Theme.spacing20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .onlyDefaultIndex:
            VStack(spacing: 0) {
                IndexTableHeader()
                ForEach(model.indexes) { index in
                    IndexRowView(model: model, index: index, staticRendering: staticRendering)
                }
                EmptyStateView(
                    icon: "list.number",
                    title: "Only the default index",
                    message: "\(model.namespace) has just the _id index MongoDB creates with every "
                        + "collection. Add one that matches how this collection is queried.",
                    cta: model.canMutate
                        ? .init("New Index") { model.presentCreate() }
                        : nil,
                    footnote: model.canMutate ? nil : model.readOnlyHelp
                )
                .frame(maxHeight: .infinity)
            }
        case .loaded:
            VStack(spacing: 0) {
                IndexTableHeader()
                if staticRendering {
                    // `ImageRenderer` gives a `ScrollView` no viewport, so its content rasterises
                    // as an empty band. Snapshots draw the same rows unscrolled instead.
                    rows
                    Spacer(minLength: 0)
                } else {
                    ScrollView {
                        // Not a `LazyVStack`: an index list is at most a few dozen rows, and lazy
                        // containers add nothing here beyond a second thing that can fail to draw.
                        rows
                    }
                }
            }
            .background(Theme.contentBackground)
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(model.indexes) { index in
                IndexRowView(model: model, index: index, staticRendering: staticRendering)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: Theme.spacing8) {
            MonoText(model.summaryText, color: Theme.textSecondary, size: 10.5)
                .fixedSize()
            if !model.unusedIndexes.isEmpty {
                Text(unusedFooterText)
                    .font(Theme.caption)
                    .foregroundColor(Theme.warningText)
                    .help("Indexes with zero recorded operations: "
                          + model.unusedIndexes.map(\.name).joined(separator: ", "))
            }
            Spacer()
            if model.profile.isReadOnly {
                Text(model.readOnlyHelp)
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, Theme.spacing12)
        .frame(height: Theme.statusBarHeight)
        .background(Theme.toolbarBackground)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
        }
    }

    private var unusedFooterText: String {
        let names = model.unusedIndexes.map(\.name)
        if names.count == 1 { return "\(names[0]) has never been used" }
        return "\(names.count) indexes have never been used"
    }
}

// MARK: - Table header

struct IndexTableHeader: View {
    var body: some View {
        HStack(spacing: Theme.spacing12) {
            Text("name")
                .frame(minWidth: IndexColumns.nameMinimum, alignment: .leading)
            Text("key")
                .frame(minWidth: IndexColumns.keySpecMinimum, maxWidth: .infinity, alignment: .leading)
            Text("type")
                .frame(width: IndexColumns.type, alignment: .leading)
            Text("properties")
                .frame(width: IndexColumns.properties, alignment: .leading)
            Text("size")
                .frame(width: IndexColumns.size, alignment: .trailing)
            Text("usage")
                .frame(width: IndexColumns.usage, alignment: .trailing)
            Spacer().frame(width: IndexColumns.actions)
        }
        .font(Theme.footnote)
        .foregroundColor(Theme.textSecondary)
        .padding(.horizontal, Theme.spacing14)
        .frame(height: Theme.headerRowHeight + 2)
        .frame(maxWidth: .infinity)
        .background(Theme.tableHeaderBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Row

struct IndexRowView: View {

    @ObservedObject var model: IndexesModel
    let index: IndexInfo
    var staticRendering: Bool = false

    @State private var isHovered = false

    private var kind: IndexKind { IndexKind.of(index) }
    private var isUnused: Bool { UnusedIndexRule.isUnused(index) }
    private var isBusy: Bool { model.busyIndexName == index.name }

    var body: some View {
        HStack(spacing: Theme.spacing12) {
            name
            MonoText(IndexPresentation.keySpec(index), color: Theme.textPrimarySoft)
                .frame(minWidth: IndexColumns.keySpecMinimum, maxWidth: .infinity, alignment: .leading)

            Text(kind.label)
                .font(Theme.badge)
                .foregroundColor(Theme.textSecondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusChip, style: .continuous)
                        .fill(Theme.chipBackground)
                )
                .help(kind.help)
                .frame(width: IndexColumns.type, alignment: .leading)

            properties
                .frame(width: IndexColumns.properties, alignment: .leading)

            MonoText(IndexPresentation.size(index), color: Theme.textSecondarySoft, alignment: .trailing)
                .frame(width: IndexColumns.size, alignment: .trailing)

            usage
                .frame(width: IndexColumns.usage, alignment: .trailing)

            menu
                .frame(width: IndexColumns.actions, alignment: .trailing)
        }
        .padding(.horizontal, Theme.spacing14)
        .frame(height: Theme.overviewRowHeight)
        .frame(maxWidth: .infinity)
        .background(isHovered ? Theme.tabStripBackground : Theme.contentBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderHairline).frame(height: Theme.hairline)
        }
        .opacity(isBusy ? 0.5 : 1)
        .onHover { isHovered = $0 }
        .contextMenu { IndexRowMenu(model: model, index: index) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
    }

    private var name: some View {
        HStack(spacing: Theme.spacing6) {
            MonoText(index.name, color: Theme.textPrimary, weight: .semibold)
                .fixedSize()
            if index.isDefaultIDIndex {
                OutlineBadge(
                    text: "PROTECTED",
                    accessibilityText: "Protected index",
                    help: "MongoDB creates the _id index with the collection. It cannot be dropped or hidden."
                )
            }
            if isBusy {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Working")
            }
            Spacer(minLength: 0)
        }
        .frame(minWidth: IndexColumns.nameMinimum, alignment: .leading)
    }

    private var properties: some View {
        HStack(spacing: Theme.spacing4) {
            ForEach(IndexPresentation.chips(for: index)) { chip in
                Text(chip.label)
                    .font(Theme.badgeSmall)
                    .foregroundColor(chip.tone == .warning ? Theme.warningText : Theme.textSecondarySoft)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusBadgeSmall, style: .continuous)
                            .fill(chip.tone == .warning ? Theme.warningBackground : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.radiusBadgeSmall, style: .continuous)
                            .strokeBorder(
                                chip.tone == .warning ? Theme.warningBorder : Theme.statusIdle,
                                lineWidth: Theme.hairline
                            )
                    )
                    .help(chip.help)
            }
            Spacer(minLength: 0)
        }
    }

    private var usage: some View {
        VStack(alignment: .trailing, spacing: 0) {
            HStack(spacing: Theme.spacing4) {
                if isUnused {
                    Text("UNUSED")
                        .font(Theme.badgeSmall)
                        .foregroundColor(Theme.warningText)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.radiusBadgeSmall, style: .continuous)
                                .fill(Theme.warningBackground)
                        )
                        .help(UnusedIndexRule.help(for: index))
                }
                MonoText(
                    IndexPresentation.usageCount(index),
                    color: isUnused ? Theme.warningText : Theme.textPrimarySoft,
                    size: 11,
                    alignment: .trailing
                )
                .fixedSize()
            }
            if let since = IndexPresentation.usageSince(index) {
                MonoText(since, color: Theme.textTertiary, size: 9.5, alignment: .trailing)
                    .fixedSize()
            }
        }
        .help(IndexPresentation.usageHelp(index))
    }

    @ViewBuilder
    private var menu: some View {
        if staticRendering {
            Image(systemName: "ellipsis")
                .font(Theme.control)
                .foregroundColor(Theme.textSecondary)
                .frame(width: IndexColumns.actions)
                .accessibilityLabel("Actions for index \(index.name)")
        } else {
            Menu {
                IndexRowMenu(model: model, index: index)
            } label: {
                Image(systemName: "ellipsis")
                    .font(Theme.control)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: IndexColumns.actions)
            .help("Actions for \(index.name)")
            .accessibilityLabel("Actions for index \(index.name)")
        }
    }

    private var accessibilityLabel: String {
        var parts = [index.name, IndexPresentation.keySpec(index), kind.label]
        parts.append(contentsOf: IndexPresentation.chips(for: index).map(\.label))
        parts.append(IndexPresentation.size(index))
        parts.append(IndexPresentation.usageCount(index))
        if isUnused { parts.append("unused") }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Row context menu (CTX)

struct IndexRowMenu: View {

    @ObservedObject var model: IndexesModel
    let index: IndexInfo

    var body: some View {
        Button("Copy Key Spec") { model.copyKeySpec(index) }
            .help("Copy the mongosh createIndex command that recreates this index")

        Divider()

        Button(index.isHidden ? "Unhide Index…" : "Hide Index…") {
            model.requestHide(index, hidden: !index.isHidden)
        }
        .disabled(model.mutationBlockedReason(for: index) != nil)
        .help(model.mutationBlockedReason(for: index)
              ?? (index.isHidden
                  ? "Make this index visible to the query planner again"
                  : "Keep the index maintained but hide it from the query planner"))

        Button("Drop Index…", role: .destructive) { model.requestDrop(index) }
            .disabled(model.mutationBlockedReason(for: index) != nil)
            .help(model.mutationBlockedReason(for: index) ?? "Permanently drop \(index.name)")
    }
}

// MARK: - Hide / unhide confirmation (IDX-3)

/// Hiding is reversible, so it gets an accent-weighted confirmation instead of the red
/// destructive dialog — red is reserved for destruction (PRD §3.1).
struct IndexHideConfirmSheet: View {

    let request: IndexesModel.HideRequest
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.spacing8) {
                Text(request.title)
                    .font(Theme.sheetTitle)
                    .foregroundColor(Theme.textPrimary)
                Text(request.message)
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                MonoText(
                    IndexPresentation.keySpec(request.index),
                    color: Theme.textPrimarySoft,
                    size: 11
                )
            }
            .padding(.horizontal, Theme.spacing20)
            .padding(.top, Theme.spacing20)
            .padding(.bottom, Theme.spacing16)

            HStack(spacing: Theme.spacing8) {
                Spacer()
                SecondaryButton("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                AccentButton(request.confirmLabel, action: confirm)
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
        .frame(width: Theme.confirmWidth)
        .background(Theme.sheetBackground)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(request.title)
    }
}
