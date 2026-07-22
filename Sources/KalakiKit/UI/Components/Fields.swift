import SwiftUI

/// The bordered white input chrome from the design (2d form fields, 2c search).
///
/// A `ViewModifier` rather than a `TextFieldStyle`: the style protocol's only requirement is
/// underscored SPI, and this shape also works on secure fields, pickers and mono editors.
struct KalakiFieldModifier: ViewModifier {
    var mono: Bool = false
    var invalid: Bool = false

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(mono ? Theme.monoData : Theme.body)
            .foregroundColor(Theme.textPrimarySoft)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                    .fill(Theme.contentBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                    .strokeBorder(invalid ? Theme.errorBorder : Theme.inputBorder, lineWidth: Theme.hairline)
            )
    }
}

extension View {
    /// Applies Kalaki's input chrome. `invalid` swaps the border to the burnt-orange error tone
    /// (CONN-4 inline parse errors).
    func kalakiField(mono: Bool = false, invalid: Bool = false) -> some View {
        modifier(KalakiFieldModifier(mono: mono, invalid: invalid))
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
            Image(systemName: "magnifyingglass")
                .font(Theme.control)
                .foregroundColor(Theme.textSecondarySoft)
                .accessibilityHidden(true)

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
                    .accessibilityLabel(placeholder)
            }

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(Theme.control)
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
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .strokeBorder(sidebarStyle ? Color.clear : Theme.inputBorder, lineWidth: Theme.hairline)
        )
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
                    TextField("", text: $name).kalakiField().frame(width: 280)
                }
            }
            .padding(20)
            .frame(width: 460)
            .background(Theme.contentBackground)
        }
    }
    return Harness()
}
