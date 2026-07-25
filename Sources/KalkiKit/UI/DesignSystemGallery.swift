import SwiftUI

// MARK: - Iconography (visual.html §6)

/// The whole icon library, grouped the way §6 groups it, rendered from `Icon.allCases`.
///
/// This is the counterpart to §6's library grid, and it earns its place the same way that grid
/// does: a glyph that has drifted, failed to parse, or been drawn at the wrong weight is obvious
/// here in one look and invisible everywhere else. `IconTests` checks the geometry; this checks
/// the drawing.
struct GalleryIconsSection: View {

    /// §6's four groups, in its order. Names are the spec's, so the two can be read side by side.
    private static let groups: [(String, [Icon])] = [
        ("Objects — what a thing is",
         [.db, .collection, .view, .doc, .index, .server, .connection, .connectionOff, .network]),
        ("Modules — the tab strip inside a collection",
         [.doc, .aggregate, .schema, .index, .validation, .explain, .live, .profiler, .monitor]),
        ("Actions — toolbar, menus, row hovers",
         [.run, .refresh, .plus, .docPlus, .importDocs, .export, .search, .filter, .columns,
          .copy, .edit, .trash, .code, .external, .history, .star, .drag, .more, .close,
          .sidebar, .chevronRight, .chevronDown, .chevronUpDown, .chevronUp, .chevronLeft,
          .minus, .inbox]),
        ("State — the only icons allowed to carry colour",
         [.checkCircle, .warning, .error, .info, .lock, .shield, .clock, .bolt, .eye, .eyeOff,
          .mask, .check, .play, .pause, .stopCircle, .slash]),
        ("Settings rail", [.sliders, .contrast, .keyboard, .wrench]),
    ]

    var body: some View {
        GallerySection(title: "Iconography", note: "\(Icon.allCases.count) glyphs · 16 pt grid · currentColor") {
            VStack(alignment: .leading, spacing: Theme.gapRow) {
                ForEach(Array(Self.groups.enumerated()), id: \.offset) { _, group in
                    VStack(alignment: .leading, spacing: Theme.gapInline) {
                        Text(group.0)
                            .font(Theme.sectionLabel)
                            .foregroundColor(Theme.textTertiary)
                            .textCase(.uppercase)
                        FlowRow(spacing: Theme.gapInline) {
                            ForEach(Array(group.1.enumerated()), id: \.offset) { _, icon in
                                cell(icon)
                            }
                        }
                    }
                }

                Divider().overlay(Theme.borderHairline)

                VStack(alignment: .leading, spacing: Theme.gapInline) {
                    Text("Optical sizes — stroke compensates, so weight stays constant")
                        .font(Theme.sectionLabel)
                        .foregroundColor(Theme.textTertiary)
                        .textCase(.uppercase)
                    HStack(alignment: .bottom, spacing: Theme.gapSection) {
                        ForEach([11, 12, 14, 16, 20, 24, 34] as [CGFloat], id: \.self) { size in
                            VStack(spacing: Theme.gapLabel) {
                                IconView(.db, size: size)
                                    .foregroundColor(Theme.textPrimarySoft)
                                Text("\(Int(size)) / \(String(format: "%.2f", Icon.strokeWidth(atSize: size)))")
                                    .font(Theme.monoTiny)
                                    .foregroundColor(Theme.textTertiary)
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: Theme.gapInline) {
                    Text("currentColor — an icon has no colour of its own")
                        .font(Theme.sectionLabel)
                        .foregroundColor(Theme.textTertiary)
                        .textCase(.uppercase)
                    HStack(spacing: Theme.gapSection) {
                        inherited("muted", Theme.textSecondarySoft, .collection)
                        inherited("selected", Theme.accent, .collection)
                        inherited("destructive", Theme.destructive, .trash)
                        inherited("warning", Theme.warningText, .warning)
                        inherited("success", Theme.successText, .checkCircle)
                    }
                }
            }
        }
    }

    private func cell(_ icon: Icon) -> some View {
        VStack(spacing: Theme.gapLabel) {
            IconView(icon, size: Theme.iconFeature)
                .foregroundColor(Theme.textPrimarySoft)
            Text(icon.rawValue)
                .font(Theme.monoTiny)
                .foregroundColor(Theme.textTertiary)
                .lineLimit(1)
        }
        .frame(width: 92, height: 42)
    }

    /// A glyph beside its label, both taking the same tone — the rule §6 states as "an icon
    /// inherits the tone of the text beside it".
    private func inherited(_ name: String, _ color: Color, _ icon: Icon) -> some View {
        HStack(spacing: Theme.gapTight) {
            IconView(icon, size: Theme.iconToolbar)
            Text(name).font(Theme.control)
        }
        .foregroundColor(color)
    }
}

// MARK: - Motion (visual.html §5, §7)

/// The motion table, and the two live specimens worth watching in a static gallery.
///
/// §7 makes the argument for this: "a number in a table is not reviewable — you cannot tell
/// whether 140 ms feels right by reading '140 ms'". The gallery window runs them; the snapshot
/// captures the table, which is what a diff can actually check.
struct GalleryMotionSection: View {

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let rows: [(String, String, String)] = [
        ("spinner", "800 ms · linear · loop", "Status bar and buttons only. Never in a cell."),
        ("pulse", "1.3 s · ease-in-out · loop", "Connecting dot, live-tail LIVE badge."),
        ("skeleton", "1.6 s · linear · loop", "Only after 200 ms of waiting."),
        ("progress (indeterminate)", "1.35 s · ease-in-out · loop", "Only when no total is known."),
        ("row flash", "600 ms · ease-out · once", "A write landing on a visible row."),
        ("toast", "140 ms in · 200 ms out", "Bottom-right, never blocking."),
        ("dialog", "160 ms · ease-out · scale .96", "Fade and a hair of scale. No bounce."),
        ("sheet", "180 ms in · 120 ms out", "Slides 12 pt; out is a fade only."),
        ("popover", "90 ms · ease-out · fade + 4 pt", "Palette, completion, history."),
        ("tab underline", "150 ms · ease-out", "The rule slides; labels do not move."),
        ("focus ring", "90 ms · ease-out", "Border turns accent, 3 pt 12 % halo outside it."),
        ("PROD arming", "1.5 s · linear · once", "Survives Reduce Motion — it is a safety delay."),
        ("sparkline draw", "1.2 s · ease-out · first paint", "Later samples slide in."),
        ("live-tail row", "200 ms · ease-out · per row", "Opacity and 7 pt. Height never animates."),
        ("sidebar collapse", "200 ms · ease-out · ⌘0", "Width only; the pane reflows once."),
        ("disclosure", "90 ms · ease-out", "The chevron rotates; children fade."),
    ]

    var body: some View {
        GallerySection(title: "Motion", note: "\(Motion.Kind.allCases.count) named motions · Reduce Motion collapses every one to 0") {
            VStack(alignment: .leading, spacing: Theme.gapInline) {
                ForEach(Array(Self.rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .firstTextBaseline, spacing: Theme.gapRow) {
                        Text(row.0)
                            .font(Theme.control)
                            .foregroundColor(Theme.textPrimarySoft)
                            .frame(width: 168, alignment: .leading)
                        Text(row.1)
                            .font(Theme.monoSmall)
                            .foregroundColor(Theme.textSecondary)
                            .frame(width: 208, alignment: .leading)
                        Text(row.2)
                            .font(Theme.footnote)
                            .foregroundColor(Theme.textTertiary)
                        Spacer(minLength: 0)
                    }
                }

                Divider().overlay(Theme.borderHairline)

                Text("What never animates")
                    .font(Theme.sectionLabel)
                    .foregroundColor(Theme.textTertiary)
                    .textCase(.uppercase)
                Text("Hover. Selection. Column resize. Sorting a column. Switching tab content. "
                     + "Expanding a JSON node. Scroll position. A number changing in the status "
                     + "bar. Each is a state the user asked for directly, and a transition "
                     + "between two states the user chose reads as lag.")
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Previews

#Preview("Icons") {
    ScrollView { GalleryIconsSection().padding(Theme.padCard) }
        .frame(width: 980, height: 700)
        .background(Theme.sheetBackground)
}

#Preview("Motion") {
    GalleryMotionSection()
        .padding(Theme.padCard)
        .frame(width: 980)
        .background(Theme.sheetBackground)
}
