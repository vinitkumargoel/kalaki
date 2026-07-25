import SwiftUI

// MARK: - Metrics

/// The measurements the editor needs that `Theme` does not name yet.
///
/// Everything the spacing system *does* name — the label track, the field measure, the row and
/// section gaps — comes straight from `Theme`. What is left is a handful of control sizes that are
/// genuinely about the control rather than about the page: a port field, a millisecond timeout, the
/// height of the raw-parameter editor. They live here, in one place with one comment each, instead
/// of scattered as bare numbers through five tab bodies (see the completion note: these are offered
/// to `Theme` as `fieldShort` / `fieldPort` / `editorHeight`).
enum ConnectionEditMetrics {

    /// Sheet body width (visual.html §4). Narrow enough that the 132 pt label track plus the field
    /// column fills it: at 640 the field column resolves to 452 pt, inside the 520 pt measure, so
    /// the form has no slack to float in. The old 660 left the fields ending well short of the edge.
    static let sheetWidth: CGFloat = 640

    /// A port. Five digits and no more — a port field as wide as a hostname invites the reader to
    /// look for content that cannot be there.
    static let portField: CGFloat = 88

    /// A millisecond timeout: five digits plus room for the caret.
    static let shortField: CGFloat = 110

    /// The Advanced tab's raw `key=value` editor. Three lines before it scrolls, which covers the
    /// options a connection string normally carries without turning the tab into a text editor.
    static let parameterEditorHeight: CGFloat = 56

    /// Minimum height of the tab body, so switching to a two-row tab does not collapse the sheet.
    static let tabBodyMinHeight: CGFloat = 240

    /// Height at which the tab body starts scrolling instead of growing the sheet.
    static let tabBodyMaxHeight: CGFloat = 380

    /// A tab-level banner spans the label track *and* the field column: it is about the tab, not
    /// about one row, so it starts where the labels start and ends where the fields end
    /// (visual.html §4.1). Derived, so retuning the form measure moves the banner with it.
    static var bannerWidth: CGFloat { Theme.labelColumn + Theme.gapInline + Theme.measureForm }

    /// The inset inside a field box. Kept identical to `KalkiFieldModifier` so the pop-ups and the
    /// parameter editor drawn here are the same box as the shared text field, not a near-match.
    static let fieldPaddingHorizontal: CGFloat = 10
    static let fieldPaddingVertical: CGFloat = 5

    /// Margin between the sheet and the scrim it floats on. The same number is used by the live
    /// presentation and by the snapshot frame, so what a reviewer looks at is framed exactly the
    /// way the shipped sheet is.
    static let scrimInset: CGFloat = 26
}

// MARK: - Section

/// A labelled group of form rows (visual.html §4: `Identity`, `Safety`, `Hosts`).
///
/// The header is the shared ``SectionLabel``, so the editor's grouping reads the same as the
/// grouping in every other panel. The gap *inside* a section is ``Theme/gapRow`` and the gap
/// *between* sections is ``Theme/gapSection`` — a 12 against a 32 is the whole hierarchy, and it is
/// what replaces the 74/80/64/66 pt run of accidental gaps the sheet used to have.
struct EditFormSection<Content: View>: View {

    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapRow) {
            SectionLabel(title)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

// MARK: - Row

/// One labelled row of the editor: a fixed, **left**-aligned label track and a field column capped
/// at the form measure (visual.html §4).
///
/// Left alignment is the point. A right-aligned label column ends at a straight edge but *starts*
/// at a ragged one, and the eye reads the start of a word, so the old sheet looked as though the
/// labels had been dropped in from a height. The field column is capped rather than stretched: a
/// text field spanning the full width of a sheet reads as a paragraph, not as an answer to the
/// label beside it.
struct EditFormRow<Content: View>: View {

    /// Empty renders the track without a label — the continuation rows of a repeating group (extra
    /// seed hosts, `＋ Add host`) line up under the first field instead of restating its name.
    let label: String
    /// Sits under the field, inside the field column, so it reads as a footnote to the control
    /// rather than as another row.
    var note: String?
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.gapInline) {
            Text(label)
                .font(Theme.body)
                .foregroundColor(Theme.textSecondary)
                .frame(width: Theme.labelColumn, alignment: .leading)
                .accessibilityHidden(label.isEmpty)

            VStack(alignment: .leading, spacing: Theme.gapLabel) {
                content
                if let note {
                    Text(note)
                        .font(Theme.caption)
                        .foregroundColor(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: Theme.measureForm, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
