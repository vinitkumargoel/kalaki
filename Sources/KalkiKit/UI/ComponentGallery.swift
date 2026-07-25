import SwiftUI

// MARK: - Layout helpers

/// Titled block inside the gallery.
struct GallerySection<Content: View>: View {
    let title: String
    var note: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing10) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.spacing8) {
                Text(title)
                    .font(Theme.title)
                    .foregroundColor(Theme.textPrimary)
                if let note {
                    Text(note)
                        .font(Theme.caption)
                        .foregroundColor(Theme.textTertiary)
                }
            }
            content
        }
        .padding(Theme.spacing16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .fill(Theme.contentBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
        )
    }
}

/// Labelled specimen: caption on the left, the component on the right.
struct GalleryRow<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .center, spacing: Theme.spacing12) {
            Text(label)
                .font(Theme.footnote)
                .foregroundColor(Theme.textTertiary)
                .frame(width: 118, alignment: .trailing)
            content
            Spacer(minLength: 0)
        }
    }
}

/// A colour token specimen.
struct ColorSwatch: View {
    let name: String
    let color: Color
    var border: Color = Theme.borderMid

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            RoundedRectangle(cornerRadius: Theme.radiusChip, style: .continuous)
                .fill(color)
                .frame(width: 92, height: 26)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusChip, style: .continuous)
                        .strokeBorder(border, lineWidth: Theme.hairline)
                )
            Text(name)
                .font(Theme.monoTiny)
                .foregroundColor(Theme.textTertiary)
        }
        .accessibilityLabel("Color token \(name)")
    }
}

// MARK: - Sections

/// PRD §3.1 palette, rendered from the tokens themselves.
struct GalleryTokensSection: View {
    private let columns = [GridItem(.adaptive(minimum: 100), spacing: Theme.spacing10)]

    var body: some View {
        GallerySection(title: "Color tokens", note: "PRD §3.1 — the only place hex lives is Theme.swift") {
            LazyVGrid(columns: columns, alignment: .leading, spacing: Theme.spacing10) {
                ColorSwatch(name: "accent", color: Theme.accent)
                ColorSwatch(name: "accentDark", color: Theme.accentDark)
                ColorSwatch(name: "accentTint", color: Theme.accentTint)
                ColorSwatch(name: "textPrimary", color: Theme.textPrimary)
                ColorSwatch(name: "textSecondary", color: Theme.textSecondary)
                ColorSwatch(name: "textTertiary", color: Theme.textTertiary)
                ColorSwatch(name: "sidebarBg", color: Theme.sidebarBackground)
                ColorSwatch(name: "toolbarBg", color: Theme.toolbarBackground)
                ColorSwatch(name: "tabStripBg", color: Theme.tabStripBackground)
                ColorSwatch(name: "tableHeaderBg", color: Theme.tableHeaderBackground)
                ColorSwatch(name: "borderStrong", color: Theme.borderStrong)
                ColorSwatch(name: "borderMid", color: Theme.borderMid)
                ColorSwatch(name: "borderHairline", color: Theme.borderHairline)
                ColorSwatch(name: "inputBorder", color: Theme.inputBorder)
                ColorSwatch(name: "success", color: Theme.successBackground)
                ColorSwatch(name: "warning", color: Theme.warningBackground)
                ColorSwatch(name: "error", color: Theme.errorBackground)
                ColorSwatch(name: "destructive", color: Theme.destructive)
                ColorSwatch(name: "statusConnected", color: Theme.statusConnected)
                ColorSwatch(name: "statusIdle", color: Theme.statusIdle)
                ColorSwatch(name: "statusActivity", color: Theme.statusActivity)
            }

            Divider().overlay(Theme.borderHairline)

            Text("BSON type colors")
                .font(Theme.bodyStrong)
                .foregroundColor(Theme.textPrimary)

            LazyVGrid(columns: columns, alignment: .leading, spacing: Theme.spacing8) {
                ForEach(BSONColorToken.allCases, id: \.self) { token in
                    HStack(spacing: Theme.spacing6) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Theme.color(for: token))
                            .frame(width: 10, height: 10)
                        Text(token.label)
                            .font(Theme.monoTiny)
                            .italic(token.isItalic)
                            .foregroundColor(Theme.color(for: token))
                    }
                }
            }

            Divider().overlay(Theme.borderHairline)

            Text("Accent options (SET-2)")
                .font(Theme.bodyStrong)
                .foregroundColor(Theme.textPrimary)

            HStack(spacing: Theme.spacing10) {
                ForEach(AccentOption.allCases) { option in
                    VStack(spacing: 3) {
                        Circle()
                            .fill(option.base)
                            .frame(width: 18, height: 18)
                        Text(option.label)
                            .font(Theme.monoTiny)
                            .foregroundColor(Theme.textTertiary)
                    }
                    .accessibilityLabel("Accent option \(option.label)")
                }
            }
        }
    }
}

/// Type ramp.
struct GalleryTypographySection: View {
    var body: some View {
        GallerySection(title: "Typography", note: "SF for UI, SF Mono for every data value") {
            VStack(alignment: .leading, spacing: Theme.spacing6) {
                Text("Kalki — brand 21 semibold").font(Theme.brandTitle).foregroundColor(Theme.textPrimary)
                Text("Heading 14 semibold").font(Theme.heading).foregroundColor(Theme.textPrimary)
                Text("Sheet title 13.5 bold").font(Theme.sheetTitle).foregroundColor(Theme.textPrimary)
                Text("Title 13 semibold").font(Theme.title).foregroundColor(Theme.textPrimary)
                Text("Body 12 regular").font(Theme.body).foregroundColor(Theme.textPrimarySoft)
                Text("Control 11.5 regular").font(Theme.control).foregroundColor(Theme.textSecondary)
                Text("Caption 10.5 regular").font(Theme.caption).foregroundColor(Theme.textTertiary)
                SectionLabel("SECTION LABEL 9.5 SEMIBOLD")
                MonoText("mono data 11.5 — 68a1f0c2b4e9d7a1f03b9e4d1a", size: 11.5)
                MonoText("mono small 10.5 — mongodb://localhost:27017", color: Theme.textSecondarySoft, size: 10.5)
                KeyHint("⌘⇧O")
            }
        }
    }
}

/// Badges and dots.
struct GalleryIndicatorsSection: View {
    var body: some View {
        GallerySection(title: "Badges & indicators", note: "env badge is always visible where a connection context exists") {
            GalleryRow(label: "Environments") {
                HStack(spacing: Theme.spacing8) {
                    EnvBadge(.prod)
                    EnvBadge(.staging)
                    EnvBadge(.dev)
                }
            }
            GalleryRow(label: "Markers") {
                HStack(spacing: Theme.spacing8) {
                    ReadOnlyBadge()
                    ReadOnlyBadge(expanded: true)
                    ViewBadge()
                }
            }
            GalleryRow(label: "Status dots") {
                HStack(spacing: Theme.spacing12) {
                    ForEach(StatusState.allCases) { state in
                        HStack(spacing: Theme.spacing4) {
                            StatusDot(state, size: Theme.statusDotSizeLarge)
                            Text(state.label)
                                .font(Theme.caption)
                                .foregroundColor(Theme.textSecondary)
                        }
                    }
                }
            }
            GalleryRow(label: "Key hints") {
                HStack(spacing: Theme.spacing10) {
                    KeyHint("⌘N")
                    KeyHint("⌘⇧F")
                    KeyHint("⌘↩")
                    KeyHint("⌫")
                }
            }
        }
    }
}

/// Buttons and inputs.
struct GalleryControlsSection: View {

    /// Draws the text editors as labels. See ``SearchField/staticRendering`` — `ImageRenderer`
    /// cannot rasterise AppKit-backed editors, so the snapshot sheet asks for the static form.
    var staticRendering: Bool = false

    @State private var text = "acme-staging"
    @State private var search = ""
    @State private var invalidText = "{ status: 'pending' "

    var body: some View {
        GallerySection(
            title: "Controls",
            note: "style specimens — disabled ones stay visible and explain themselves in their tooltip"
        ) {
            GalleryRow(label: "Primary") {
                HStack(spacing: Theme.spacing8) {
                    AccentButton("Run", command: .runQuery) {}
                    AccentButton("Add Connection", command: .newConnection, prominent: true) {}
                    AccentButton("Run", command: .runQuery, help: "Disabled until the filter parses") {}
                        .disabled(true)
                }
            }
            GalleryRow(label: "Secondary") {
                HStack(spacing: Theme.spacing8) {
                    SecondaryButton("Insert", command: .insertDocument) {}
                    SecondaryButton("Export") {}
                    SecondaryButton("Export", help: "Disabled on read-only connections") {}
                        .disabled(true)
                    IconButton(.refresh, help: "Refresh") {}
                }
            }
            GalleryRow(label: "Destructive") {
                HStack(spacing: Theme.spacing8) {
                    Button("Drop Collection") {}
                        .buttonStyle(.kalkiDestructive)
                        .help("Red is reserved for destructive intent")
                    Button("Drop Collection") {}
                        .buttonStyle(.kalkiDestructive)
                        .disabled(true)
                        .help("Type the collection name to enable")
                    Button("refresh") {}
                        .buttonStyle(.kalkiQuiet)
                        .help("Inline accent link")
                }
            }
            GalleryRow(label: "Fields") {
                HStack(spacing: Theme.spacing8) {
                    if staticRendering {
                        Text(text)
                            .frame(width: 160, alignment: .leading)
                            .kalkiField()
                        Text(invalidText)
                            .frame(width: 180, alignment: .leading)
                            .kalkiField(mono: true, invalid: true)
                    } else {
                        TextField("", text: $text).kalkiField().frame(width: 180)
                        TextField("", text: $invalidText)
                            .kalkiField(mono: true, invalid: true)
                            .frame(width: 200)
                    }
                }
            }
            GalleryRow(label: "Search") {
                HStack(spacing: Theme.spacing8) {
                    SearchField(
                        text: $search,
                        placeholder: "Search",
                        command: .findInResults,
                        staticRendering: staticRendering
                    )
                    .frame(width: 200)
                    SearchField(
                        text: $search,
                        placeholder: "Filter databases…",
                        command: .filterSidebar,
                        sidebarStyle: true,
                        staticRendering: staticRendering
                    )
                    .frame(width: 200)
                }
            }
        }
    }
}

/// STATE-1/2/3 surfaces.
struct GalleryStatesSection: View {
    var body: some View {
        GallerySection(title: "States", note: "STATE-1 empty · STATE-2 loading · STATE-3 error") {
            HStack(alignment: .top, spacing: Theme.spacing16) {
                VStack(alignment: .leading, spacing: Theme.spacing6) {
                    Text("Empty").font(Theme.bodyStrong).foregroundColor(Theme.textPrimary)
                    EmptyStateView(
                        icon: .inbox,
                        title: "No documents",
                        message: "This collection is empty. Insert a document or import a file to get started.",
                        cta: .init("Insert Document", command: .insertDocument) {},
                        footnote: "Filter: { status: \"pending\" }"
                    )
                    .frame(height: 250)
                    .background(Theme.contentBackgroundAlt)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous))
                }

                VStack(alignment: .leading, spacing: Theme.spacing6) {
                    Text("Loading").font(Theme.bodyStrong).foregroundColor(Theme.textPrimary)
                    SkeletonRows(
                        shape: .table(columns: [34, 130, 90, nil]),
                        rows: 6,
                        showsHeader: true
                    )
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                            .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
                    )
                    SkeletonRows(shape: .sidebarTree, rows: 4)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                                .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
                        )
                }
            }

            VStack(alignment: .leading, spacing: Theme.spacing8) {
                ErrorBanner(
                    text: "Authentication failed for user \"app_rw\" (SCRAM-SHA-256).",
                    detail: "command listDatabases requires authentication (code 13)",
                    retry: {}
                )
                MessageBanner(tone: .warning, text: "Count is estimated — the exact count exceeded 5 s.")
                MessageBanner(tone: .success, text: "Index placedAt_-1 created in 1.2 s.")
                ReconnectBanner(connectionName: "acme-staging", attempt: 2, cancel: {})
                HStack(spacing: Theme.spacing10) {
                    SuccessPill(text: "MongoDB 8.0.4 · rs0 (3 members) · 42 ms")
                    StalenessNote(text: "Stats refreshed 4 min ago —") {}
                        .frame(width: 240)
                }
            }
        }
    }
}

/// Live toast + confirmation demonstrations. Every button here really runs the system.
struct GalleryFeedbackSection: View {

    @ObservedObject private var toasts = ToastCenter.shared

    var body: some View {
        GallerySection(title: "Toasts & confirmations", note: "these buttons drive the real ToastCenter and ConfirmCenter") {
            GalleryRow(label: "Toasts") {
                HStack(spacing: Theme.spacing8) {
                    SecondaryButton("Success") {
                        ToastCenter.shared.success(
                            "Inserted 1 document into shop.orders",
                            action: (label: "Reveal", run: { ToastCenter.shared.info("Reveal ran") })
                        )
                    }
                    SecondaryButton("Warning") {
                        ToastCenter.shared.warning("Count is estimated — exact count exceeded 5 s")
                    }
                    SecondaryButton("Error (sticky)") {
                        ToastCenter.shared.error("Export failed: permission denied on shop.orders")
                    }
                    SecondaryButton("Fill the stack") {
                        for index in 1...5 {
                            ToastCenter.shared.success("Queued message \(index)")
                        }
                    }
                    SecondaryButton("Dismiss all") {
                        ToastCenter.shared.dismissAll()
                    }
                    .disabled(toasts.toasts.isEmpty)
                }
            }

            GalleryRow(label: "Confirmations") {
                HStack(spacing: Theme.spacing8) {
                    SecondaryButton("Plain") {
                        Task { await run(.plain) }
                    }
                    SecondaryButton("With count") {
                        Task { await run(.count) }
                    }
                    SecondaryButton("Type to confirm") {
                        Task { await run(.typed) }
                    }
                    SecondaryButton("PROD weight") {
                        Task { await run(.prod) }
                    }
                    SecondaryButton("Unsaved changes") {
                        Task {
                            let choice = await ConfirmCenter.shared.unsavedChanges(itemName: "orders filter")
                            ToastCenter.shared.info("Unsaved-changes dialog returned .\(choice.rawValue)")
                        }
                    }
                }
            }

            Text("Toast stack, rendered inline")
                .font(Theme.footnote)
                .foregroundColor(Theme.textTertiary)

            ToastStackView(center: toasts)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private enum Variant { case plain, count, typed, prod }

    @MainActor
    private func run(_ variant: Variant) async {
        let confirmed: Bool
        switch variant {
        case .plain:
            confirmed = await ConfirmCenter.shared.destructive(
                title: "Drop index placedAt_-1?",
                message: "Queries relying on this index will fall back to a collection scan.",
                confirmLabel: "Drop Index"
            )
        case .count:
            confirmed = await ConfirmCenter.shared.destructive(
                title: "Delete 3 documents?",
                message: "This permanently removes the selected documents from shop.orders.",
                confirmLabel: "Delete 3 Documents",
                countText: "3 of 1,248,003 documents selected"
            )
        case .typed:
            confirmed = await ConfirmCenter.shared.destructive(
                title: "Drop database shop?",
                message: "This permanently deletes shop and every collection inside it.",
                confirmLabel: "Drop Database",
                typeToConfirm: "shop"
            )
        case .prod:
            confirmed = await ConfirmCenter.shared.destructive(
                title: "Delete all documents in orders?",
                message: "Every document in shop.orders will be removed.",
                confirmLabel: "Delete All Documents",
                countText: "1,248,003 documents match",
                prodWeight: true
            )
        }
        ToastCenter.shared.info("Confirmation returned \(confirmed)")
    }
}

/// SET-7 preview: the whole KEY table, rendered from the same registry the menu bar binds.
struct GalleryShortcutsSection: View {
    var body: some View {
        GallerySection(title: "Keyboard shortcuts", note: "rendered from Shortcuts.grouped — the menu bar binds the same values") {
            VStack(alignment: .leading, spacing: Theme.spacing12) {
                ForEach(Shortcuts.grouped, id: \.group) { entry in
                    VStack(alignment: .leading, spacing: Theme.spacing4) {
                        SectionLabel(entry.group.rawValue.uppercased())
                        ForEach(entry.shortcuts) { shortcut in
                            HStack(spacing: Theme.spacing8) {
                                Text(shortcut.command.title)
                                    .font(Theme.body)
                                    .foregroundColor(Theme.textPrimarySoft)
                                Spacer()
                                KeyHint(shortcut.display)
                            }
                            .frame(height: Theme.sidebarRowHeight)
                        }
                    }
                }
            }
            .frame(maxWidth: 420, alignment: .leading)
        }
    }
}

// MARK: - Gallery window

/// Help ▸ Component Gallery — the design-system reference sheet.
///
/// Not a mock screen: it renders the real components in their real states and its buttons drive
/// the real toast and confirmation systems. It is what the states audit (T30) checks against.
struct ComponentGalleryView: View {

    /// `false` lays the sheet out as one tall column instead of inside a `ScrollView`.
    /// `ImageRenderer` never draws a scroll view's content — it has no viewport off-screen — so
    /// the snapshot case renders the unscrolled form, which is the same view tree.
    var scrolls: Bool = true

    var body: some View {
        Group {
            if scrolls {
                ScrollView { sheet }
            } else {
                sheet
            }
        }
        .background(Theme.sheetFooterBackground)
    }

    /// The unscrolled sheet also stands in for the snapshot pass, which cannot rasterise live
    /// text editors — see ``GalleryControlsSection/staticRendering``.
    private var rendersStatically: Bool { !scrolls }

    private var sheet: some View {
        VStack(alignment: .leading, spacing: Theme.spacing16) {
            header
            GalleryTokensSection()
            GalleryTypographySection()
            GalleryIconsSection()
            GalleryMotionSection()
            GalleryIndicatorsSection()
            GalleryControlsSection(staticRendering: rendersStatically)
            GalleryStatesSection()
            GalleryFeedbackSection()
            GalleryShortcutsSection()
        }
        .padding(Theme.spacing20)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.spacing4) {
            // Clears the traffic lights of the hidden-title-bar window.
            Spacer().frame(height: Theme.spacing12)
            Text("Component Gallery")
                .font(Theme.brandTitle)
                .foregroundColor(Theme.textPrimary)
            Text("Every shared component in every state, straight from Theme and UI/Components.")
                .font(Theme.body)
                .foregroundColor(Theme.textSecondary)
        }
    }
}

#Preview("Component gallery") {
    ComponentGalleryView().frame(width: 980, height: 720)
}
