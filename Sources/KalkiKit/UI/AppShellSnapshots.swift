import SwiftUI

/// Snapshot coverage for the app shell and the design system (T01).
///
/// This is the reference sheet the states/interaction audit (T30) checks every other screen
/// against: every shared component, in every state it can be in, rendered from the real views.
///
/// Register with `+ AppShellSnapshots.cases` in `Support/Registry.swift`.
enum AppShellSnapshots {

    /// Toast fixtures live here rather than in the shared centre so a snapshot run never
    /// disturbs the app's own queue.
    @MainActor
    private static func center(_ build: (ToastCenter) -> Void) -> ToastCenter {
        let center = ToastCenter()
        center.autoDismissSeconds = 3600
        build(center)
        return center
    }

    @MainActor
    private static func request(
        title: String,
        message: String,
        confirmLabel: String,
        countText: String? = nil,
        typeToConfirm: String? = nil,
        prodWeight: Bool = false,
        style: ConfirmRequest.Style = .destructive
    ) -> ConfirmRequest {
        ConfirmRequest(
            style: style,
            title: title,
            message: message,
            confirmLabel: confirmLabel,
            countText: countText,
            typeToConfirm: typeToConfirm,
            prodWeight: prodWeight
        ) { _ in }
    }

    /// A snapshot canvas: white page, padding, fixed width.
    private static func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.contentBackground)
    }

    static var cases: [SnapshotCase] {
        tokenCases + componentCases + stateCases + feedbackCases + shellCases
    }

    // MARK: - Tokens & type

    private static var tokenCases: [SnapshotCase] {
        [
            SnapshotCase(name: "shell-tokens", size: CGSize(width: 720, height: 560)) {
                page { GalleryTokensSection() }
            },
            SnapshotCase(name: "shell-typography", size: CGSize(width: 560, height: 360)) {
                page { GalleryTypographySection() }
            },
            SnapshotCase(name: "shell-bson-colors", size: CGSize(width: 420, height: 180)) {
                page {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(BSONColorToken.allCases, id: \.self) { token in
                            HStack(spacing: 8) {
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(Theme.color(for: token))
                                    .frame(width: 10, height: 10)
                                MonoText(token.label, token: token)
                            }
                        }
                    }
                }
            },
        ]
    }

    // MARK: - Components

    private static var componentCases: [SnapshotCase] {
        [
            SnapshotCase(name: "shell-badges", size: CGSize(width: 520, height: 120)) {
                page {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            EnvBadge(.prod)
                            EnvBadge(.staging)
                            EnvBadge(.dev)
                        }
                        HStack(spacing: 10) {
                            ReadOnlyBadge()
                            ReadOnlyBadge(expanded: true)
                            ViewBadge()
                        }
                    }
                }
            },
            SnapshotCase(name: "shell-status-dots", size: CGSize(width: 720, height: 90)) {
                page {
                    HStack(spacing: 16) {
                        ForEach(StatusState.allCases) { state in
                            HStack(spacing: 5) {
                                StatusDot(state, size: Theme.statusDotSizeLarge)
                                Text(state.label)
                                    .font(Theme.caption)
                                    .foregroundColor(Theme.textSecondary)
                            }
                        }
                    }
                }
            },
            SnapshotCase(name: "shell-buttons", size: CGSize(width: 640, height: 130)) {
                page {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            AccentButton("Run", command: .runQuery) {}
                            AccentButton("Add Connection", command: .newConnection, prominent: true) {}
                            SecondaryButton("Insert", command: .insertDocument) {}
                            IconButton(.refresh, help: "Refresh") {}
                        }
                        HStack(spacing: 10) {
                            Button("Drop Collection") {}.buttonStyle(.kalkiDestructive)
                            Button("refresh") {}.buttonStyle(.kalkiQuiet)
                        }
                    }
                }
            },
            SnapshotCase(name: "shell-buttons-disabled", size: CGSize(width: 640, height: 90)) {
                page {
                    HStack(spacing: 10) {
                        AccentButton("Run", command: .runQuery) {}.disabled(true)
                        SecondaryButton("Export") {}.disabled(true)
                        Button("Drop Collection") {}.buttonStyle(.kalkiDestructive).disabled(true)
                        IconButton(.refresh, help: "Refresh") {}.disabled(true)
                    }
                }
            },
            SnapshotCase(name: "shell-fields", size: CGSize(width: 560, height: 270)) {
                page { FieldSpecimens() }
            },
            SnapshotCase(name: "shell-key-hints", size: CGSize(width: 480, height: 900)) {
                page { GalleryShortcutsSection() }
            },
        ]
    }

    // MARK: - STATE-1 / STATE-2 / STATE-3

    private static var stateCases: [SnapshotCase] {
        [
            SnapshotCase(name: "shell-empty-no-connections", size: CGSize(width: 444, height: 400)) {
                EmptyStateView(
                    icon: .plus,
                    title: "No connections yet",
                    message: "Add a server by URI or form. Passwords and keys never leave the macOS Keychain.",
                    cta: .init("Add Connection", command: .newConnection) {},
                    secondary: .init("Paste connection string") {},
                    footnote: "or Import… from Compass, Studio 3T, or a Kalki export"
                )
                .background(Theme.contentBackground)
            },
            SnapshotCase(name: "shell-empty-no-results", size: CGSize(width: 560, height: 340)) {
                EmptyStateView(
                    icon: .filter,
                    title: "No documents match",
                    message: "Nothing in this collection matches the current filter.",
                    cta: .init("Clear filter") {},
                    footnote: "{ status: \"pending\", total: { $gt: 100 } }"
                )
                .background(Theme.contentBackground)
            },
            SnapshotCase(name: "shell-skeleton-table", size: CGSize(width: 620, height: 260)) {
                SkeletonRows(
                    shape: .table(columns: [34, 150, 96, 90, nil]),
                    rows: 7,
                    showsHeader: true
                )
                .background(Theme.contentBackground)
            },
            SnapshotCase(name: "shell-skeleton-sidebar", size: CGSize(width: 232, height: 200)) {
                SkeletonRows(shape: .sidebarTree, rows: 7)
                    .background(Theme.sidebarBackground)
            },
            SnapshotCase(name: "shell-skeleton-stats", size: CGSize(width: 820, height: 280)) {
                SkeletonRows(shape: .statsTable, rows: 6, showsHeader: true)
                    .background(Theme.contentBackground)
            },
            SnapshotCase(name: "shell-banner-error", size: CGSize(width: 640, height: 110)) {
                page {
                    ErrorBanner(
                        text: "Authentication failed for user \"app_rw\" (SCRAM-SHA-256).",
                        detail: "command listDatabases requires authentication (code 13)",
                        retry: {},
                        dismiss: {}
                    )
                }
            },
            SnapshotCase(name: "shell-banner-error-details", size: CGSize(width: 640, height: 170)) {
                page {
                    ErrorBanner(
                        text: "Authentication failed for user \"app_rw\" (SCRAM-SHA-256).",
                        detail: "command listDatabases requires authentication (code 13)",
                        retry: {},
                        dismiss: {},
                        initiallyExpanded: true
                    )
                }
            },
            SnapshotCase(name: "shell-banner-warning", size: CGSize(width: 640, height: 90)) {
                page {
                    MessageBanner(
                        tone: .warning,
                        text: "Count is estimated — the exact count exceeded 5 s."
                    )
                }
            },
            SnapshotCase(name: "shell-banner-success", size: CGSize(width: 640, height: 90)) {
                page {
                    MessageBanner(tone: .success, text: "Index placedAt_-1 created in 1.2 s.")
                }
            },
            SnapshotCase(name: "shell-banner-reconnect", size: CGSize(width: 640, height: 60)) {
                ReconnectBanner(connectionName: "acme-staging", attempt: 2, cancel: {})
                    .background(Theme.contentBackground)
            },
            SnapshotCase(name: "shell-success-pill", size: CGSize(width: 520, height: 110)) {
                page {
                    VStack(alignment: .leading, spacing: 10) {
                        SuccessPill(text: "MongoDB 8.0.4 · rs0 (3 members) · 42 ms")
                        StalenessNote(text: "Stats refreshed 4 min ago —") {}
                    }
                }
            },
        ]
    }

    // MARK: - STATE-4 / STATE-5 / STATE-9

    private static var feedbackCases: [SnapshotCase] {
        [
            SnapshotCase(name: "shell-toast-success", size: CGSize(width: 400, height: 110)) {
                ToastStackView(center: center { $0.success("Inserted 1 document into shop.orders", action: (label: "Reveal", run: {})) })
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .background(Theme.contentBackground)
            },
            SnapshotCase(name: "shell-toast-warning", size: CGSize(width: 400, height: 110)) {
                ToastStackView(center: center { $0.warning("Count is estimated — exact count exceeded 5 s") })
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .background(Theme.contentBackground)
            },
            SnapshotCase(name: "shell-toast-error", size: CGSize(width: 400, height: 110)) {
                ToastStackView(center: center { $0.error("Export failed: permission denied on shop.orders") })
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .background(Theme.contentBackground)
            },
            SnapshotCase(name: "shell-toast-stack-collapsed", size: CGSize(width: 400, height: 240)) {
                ToastStackView(
                    center: center { toasts in
                        toasts.success("Inserted 1 document")
                        toasts.warning("Stats are 6 minutes old")
                        toasts.success("Exported 1,248 documents", action: (label: "Reveal", run: {}))
                        toasts.error("Import failed on row 812")
                        toasts.success("Copied _id")
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .background(Theme.contentBackground)
            },
            SnapshotCase(name: "shell-confirm-plain", size: CGSize(width: 500, height: 230)) {
                confirmPage {
                    ConfirmDialogView(
                        request: request(
                            title: "Drop index placedAt_-1?",
                            message: "Queries relying on this index will fall back to a collection scan.",
                            confirmLabel: "Drop Index"
                        ),
                        resolve: { _ in }
                    )
                }
            },
            SnapshotCase(name: "shell-confirm-count", size: CGSize(width: 500, height: 250)) {
                confirmPage {
                    ConfirmDialogView(
                        request: request(
                            title: "Delete 3 documents?",
                            message: "This permanently removes the selected documents from shop.orders.",
                            confirmLabel: "Delete 3 Documents",
                            countText: "3 of 1,248,003 documents selected"
                        ),
                        resolve: { _ in }
                    )
                }
            },
            SnapshotCase(name: "shell-confirm-type-to-confirm", size: CGSize(width: 500, height: 330)) {
                confirmPage {
                    ConfirmDialogView(
                        request: request(
                            title: "Drop database shop?",
                            message: "This permanently deletes shop and every collection inside it.",
                            confirmLabel: "Drop Database",
                            typeToConfirm: "shop"
                        ),
                        resolve: { _ in }
                    )
                }
            },
            SnapshotCase(name: "shell-confirm-type-to-confirm-satisfied", size: CGSize(width: 500, height: 330)) {
                confirmPage {
                    ConfirmDialogView(
                        request: request(
                            title: "Drop database shop?",
                            message: "This permanently deletes shop and every collection inside it.",
                            confirmLabel: "Drop Database",
                            typeToConfirm: "shop"
                        ),
                        resolve: { _ in },
                        initialInput: "shop"
                    )
                }
            },
            SnapshotCase(name: "shell-confirm-prod-locked", size: CGSize(width: 500, height: 290)) {
                confirmPage {
                    ConfirmDialogView(
                        request: request(
                            title: "Delete all documents in orders?",
                            message: "Every document in shop.orders will be removed.",
                            confirmLabel: "Delete All Documents",
                            countText: "1,248,003 documents match",
                            prodWeight: true
                        ),
                        resolve: { _ in }
                    )
                }
            },
            SnapshotCase(name: "shell-confirm-prod-unlocked", size: CGSize(width: 500, height: 290)) {
                confirmPage {
                    ConfirmDialogView(
                        request: request(
                            title: "Delete all documents in orders?",
                            message: "Every document in shop.orders will be removed.",
                            confirmLabel: "Delete All Documents",
                            countText: "1,248,003 documents match",
                            prodWeight: true
                        ),
                        resolve: { _ in },
                        prodUnlocked: true
                    )
                }
            },
            // The heaviest STATE-4 variant, and the one the app actually produces for
            // "Drop Database…" on a profile marked prod: PROD strip, 1.5 s beat and a
            // type-to-confirm gate all at once. Rendered locked, which is how the user first
            // sees it.
            SnapshotCase(
                name: "shell-confirm-prod-type-to-confirm",
                size: CGSize(width: 500, height: 380)
            ) {
                confirmPage {
                    ConfirmDialogView(
                        request: request(
                            title: "Drop database shop?",
                            message: "Every collection, document and index in this database is permanently "
                                + "deleted from prod-atlas. This cannot be undone.",
                            confirmLabel: "Drop Database",
                            countText: "7 collections will be deleted",
                            typeToConfirm: "shop",
                            prodWeight: true
                        ),
                        resolve: { _ in }
                    )
                }
            },
            SnapshotCase(name: "shell-unsaved-changes", size: CGSize(width: 500, height: 220)) {
                confirmPage {
                    ConfirmDialogView(
                        request: request(
                            title: "Save changes to orders filter?",
                            message: "Your changes will be lost if you don't save them.",
                            confirmLabel: "Save",
                            style: .unsavedChanges
                        ),
                        resolve: { _ in }
                    )
                }
            },
        ]
    }

    // MARK: - Shell

    private static var shellCases: [SnapshotCase] {
        [
            SnapshotCase(name: "shell-brand-panel", size: CGSize(width: 236, height: 470)) {
                BrandPanel()
            },
            SnapshotCase(
                name: "shell-welcome",
                size: CGSize(width: Theme.welcomeWidth, height: Theme.welcomeHeight)
            ) {
                WelcomeSceneRoot()
            },
            SnapshotCase(name: "shell-module-unavailable", size: CGSize(width: 680, height: 420)) {
                ModuleUnavailableView(
                    windowTitle: "Workspace",
                    detail: "The workspace module is not installed in this build. The app shell, menu bar and design system are."
                )
            },
            SnapshotCase(name: "shell-component-gallery", size: CGSize(width: 980, height: 4100)) {
                ComponentGalleryView(scrolls: false)
            },
            // The icon library and the motion table get their own frames as well as their place
            // in the gallery: at gallery scale a mis-drawn 20 pt glyph is a few wrong pixels in a
            // 4000 pt image, and a diff that cannot see it is not a check.
            SnapshotCase(name: "shell-icon-library", size: CGSize(width: 980, height: 760)) {
                GalleryIconsSection()
                    .padding(Theme.padCard)
                    .background(Theme.sheetFooterBackground)
            },
            SnapshotCase(name: "shell-motion-table", size: CGSize(width: 980, height: 560)) {
                GalleryMotionSection()
                    .padding(Theme.padCard)
                    .background(Theme.sheetFooterBackground)
            },
        ]
    }

    private static func confirmPage<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.sheetScrim)
    }
}

/// Field chrome specimens.
///
/// `ImageRenderer` cannot rasterise an AppKit-backed editor — a live `TextField` comes out as a
/// hazard bar — so the sheet renders the identical chrome (`kalkiField`, `SearchField`'s fill and
/// border) around static text. The editors themselves are exercised live in the gallery window
/// and by the `KALKI_SMOKE=1` boot.
private struct FieldSpecimens: View {
    @State private var search = ""
    @State private var filled = "orders"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("CONNECTION STRING", trailingNote: "— stays in sync with the form below")
            Text("mongodb://127.0.0.1:27017/?readPreference=primary")
                .frame(width: 360, alignment: .leading)
                .kalkiField(mono: true)
            Text("{ status: 'pending' ")
                .frame(width: 360, alignment: .leading)
                .kalkiField(mono: true, invalid: true)
            FormRow(label: "Name", note: "Shown in the sidebar") {
                Text("acme-staging")
                    .frame(width: 200, alignment: .leading)
                    .kalkiField()
            }
            SearchField(
                text: $search,
                placeholder: "Search",
                command: .findInResults,
                staticRendering: true
            )
            .frame(width: 280)
            SearchField(
                text: $filled,
                placeholder: "Filter databases…",
                command: .filterSidebar,
                sidebarStyle: true,
                staticRendering: true
            )
            .frame(width: 280)

            // §5's focus treatment, and the one state a snapshot cannot catch on its own:
            // `ImageRenderer` gives nothing focus, so every field above rasterises at rest and the
            // ring would go unreviewed forever. These two drive the indicator from a literal.
            SectionLabel("FOCUS", trailingNote: "— accent border, 3 pt halo outside · 2 pt inset on a cell")
            HStack(spacing: Theme.spacing12) {
                Text("acme-staging")
                    .font(Theme.body)
                    .foregroundColor(Theme.textPrimarySoft)
                    .frame(width: 200, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                            .fill(Theme.contentBackground)
                    )
                    .kalkiFocusRing(true)
                Text("\"shipped\"")
                    .font(Theme.dataFont())
                    .foregroundColor(Theme.color(for: .string))
                    .padding(.horizontal, Theme.spacing6)
                    .frame(height: Theme.rowHeight)
                    .background(Theme.contentBackground)
                    .overlay {
                        RoundedRectangle(cornerRadius: Theme.radiusBadgeSmall)
                            .strokeBorder(Theme.accent, lineWidth: Theme.cellFocusBorder)
                    }
            }
        }
    }
}
