import SwiftUI

// MARK: - Focus ring

/// visual.html §5's focus treatment: the accent takes the border and a 3 pt halo of accent at
/// 12 % sits outside it, arriving over 90 ms.
///
/// This is the app's *only* focus indicator, and it replaces AppKit's rather than sitting beside
/// it. The system ring is 4 pt of system blue drawn around whatever happens to be focusable — on
/// a text field it fights the accent border for the same edge, and on a scroll view it boxes an
/// entire pane to say something the selected row inside it already said. Every focusable
/// container in the app therefore calls `.focusEffectDisabled()`, and everything that genuinely
/// needs to show focus draws this instead.
struct KalkiFocusRing: ViewModifier {

    let focused: Bool
    var cornerRadius: CGFloat = Theme.radiusField
    /// Border drawn when the ring is off — usually the field's resting border.
    var restingBorder: Color = Theme.inputBorder

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// §5: `box-shadow: 0 0 0 3px var(--accent-tint)` — the halo sits wholly *outside* the
    /// control, so a focused field never changes size or nudges its neighbours.
    private static let halo = Theme.focusHalo

    func body(content: Content) -> some View {
        content
            .overlay {
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(focused ? Theme.accent : restingBorder, lineWidth: Theme.hairline)
                    // A centred stroke straddles the edge, so insetting by half its width puts
                    // all 3 pt on the outside — what a CSS box-shadow spread does.
                    RoundedRectangle(cornerRadius: cornerRadius + Self.halo / 2, style: .continuous)
                        .stroke(Theme.accentTint, lineWidth: Self.halo)
                        .padding(-Self.halo / 2)
                        .opacity(focused ? 1 : 0)
                }
                // The ring is decoration drawn over the control. Without this, clicking the
                // field's own border lands on the ring and the field never takes focus.
                .allowsHitTesting(false)
            }
            .kalkiAnimation(.focusRing, reduceMotion: reduceMotion, value: focused)
    }
}

extension View {
    /// Draws §5's accent focus ring when `focused`. See ``KalkiFocusRing``.
    func kalkiFocusRing(
        _ focused: Bool,
        cornerRadius: CGFloat = Theme.radiusField,
        restingBorder: Color = Theme.inputBorder
    ) -> some View {
        modifier(KalkiFocusRing(focused: focused, cornerRadius: cornerRadius, restingBorder: restingBorder))
    }
}

// MARK: - Input chrome

/// The bordered white input chrome from the design (2d form fields, 2c search).
///
/// A `ViewModifier` rather than a `TextFieldStyle`: the style protocol's only requirement is
/// underscored SPI, and this shape also works on secure fields, pickers and mono editors.
///
/// The modifier owns its own `@FocusState` so that every one of the app's fields gets §5's focus
/// ring from the single line that already gives it its border. Binding here rather than at each
/// call site is what makes that true of all of them and not just the handful that happened to
/// need a `FocusState` for some other reason; a call site's own binding still works, because a
/// view may carry several and this one only ever reads.
struct KalkiFieldModifier: ViewModifier {
    var mono: Bool = false
    var invalid: Bool = false

    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(mono ? Theme.monoData : Theme.body)
            .foregroundColor(Theme.textPrimarySoft)
            .focused($focused)
            .focusEffectDisabled()
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                    .fill(invalid ? Theme.errorFieldBackground : Theme.contentBackground)
            )
            // Invalid outranks focused: a field the user is fixing must keep saying it is wrong
            // while they are in it, or the error tone disappears exactly when it is being read.
            .kalkiFocusRing(
                focused && !invalid,
                restingBorder: invalid ? Theme.errorBorder : Theme.inputBorder
            )
    }
}

extension View {
    /// Applies Kalki's input chrome. `invalid` swaps the border to the burnt-orange error tone
    /// (CONN-4 inline parse errors).
    func kalkiField(mono: Bool = false, invalid: Bool = false) -> some View {
        modifier(KalkiFieldModifier(mono: mono, invalid: invalid))
    }
}

/// Labelled form row from sheet 2d: right-aligned label column, control column.
struct FormRow<Content: View>: View {
    let label: String
    var labelWidth: CGFloat = 130
    var note: String?
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.spacing14) {
            Text(label)
                .font(Theme.body)
                .foregroundColor(Theme.textSecondary)
                .frame(width: labelWidth, alignment: .trailing)
            VStack(alignment: .leading, spacing: Theme.spacing4) {
                content
                if let note {
                    Text(note)
                        .font(Theme.caption)
                        .foregroundColor(Theme.textTertiary)
                }
            }
        }
    }
}

/// Search / filter field with a magnifier, placeholder and inline shortcut hint
/// (design 2c toolbar search ⌘F, 1a sidebar filter ⌘⇧F).
struct SearchField: View {

    @Binding var text: String
    var placeholder: String
    var command: AppCommand?
    /// `true` uses the sidebar's tinted fill instead of white-on-border (design 1a).
    var sidebarStyle: Bool = false
    /// Draws the current text as a label instead of an editor. `ImageRenderer` cannot rasterise
    /// AppKit-backed editors (they come out as a hazard bar), so the snapshot sheet renders the
    /// chrome around static text; the app itself always uses the editor.
    var staticRendering: Bool = false

    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Theme.spacing6) {
            IconView(.search, size: Theme.iconChrome)
                .foregroundColor(Theme.textSecondarySoft)

            if staticRendering {
                Text(text.isEmpty ? placeholder : text)
                    .font(Theme.control)
                    .foregroundColor(text.isEmpty ? Theme.textTertiary : Theme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel(placeholder)
            } else {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .font(Theme.control)
                    .foregroundColor(Theme.textPrimary)
                    .focused($focused)
                    .focusEffectDisabled()
                    .accessibilityLabel(placeholder)
            }

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    IconView(.close, size: Theme.iconRow)
                        .foregroundColor(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear the filter (Esc)")
                .accessibilityLabel("Clear the filter")
            } else if let command, let hint = Shortcuts.display(for: command) {
                KeyHint(hint)
            }
        }
        .padding(.horizontal, sidebarStyle ? 8 : 10)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .fill(sidebarStyle ? Theme.sidebarFieldBackground : Theme.contentBackground)
        )
        // The sidebar variant is borderless at rest (design 1a), so its resting stroke is clear —
        // but it still takes the accent ring on focus, or it would be the one field in the app
        // that gives no sign it is listening.
        .kalkiFocusRing(focused, restingBorder: sidebarStyle ? .clear : Theme.inputBorder)
    }
}

/// Uppercase section label used above field groups and lists (design "RECENT", "GROUPS",
/// "CONNECTION STRING", "FILTER").
struct SectionLabel: View {
    let text: String
    var trailingNote: String?

    init(_ text: String, trailingNote: String? = nil) {
        self.text = text
        self.trailingNote = trailingNote
    }

    var body: some View {
        HStack(spacing: Theme.spacing6) {
            Text(text)
                .font(Theme.sectionLabel)
                .kerning(0.5)
                .foregroundColor(Theme.textTertiary)
            if let trailingNote {
                Text(trailingNote)
                    .font(Theme.caption)
                    .foregroundColor(Theme.shortcutHint)
            }
        }
        .accessibilityAddTraits(.isHeader)
    }
}

#Preview("Fields") {
    struct Harness: View {
        @State private var search = ""
        @State private var name = "acme-staging"
        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                SectionLabel("CONNECTION STRING", trailingNote: "— stays in sync with the form below")
                SearchField(text: $search, placeholder: "Search", command: .findInResults)
                SearchField(text: $search, placeholder: "Filter databases…", command: .filterSidebar, sidebarStyle: true)
                FormRow(label: "Name", note: "Shown in the sidebar") {
                    TextField("", text: $name).kalkiField().frame(width: 280)
                }
            }
            .padding(20)
            .frame(width: 460)
            .background(Theme.contentBackground)
        }
    }
    return Harness()
}
