import SwiftUI

// MARK: - Static rendering

private struct ConnectionEditorStaticRenderingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Draws every editor as a label instead of a live control.
    ///
    /// `ImageRenderer` cannot rasterise AppKit-backed editors, pop-up buttons or toggles — they
    /// come out as grey hazard bars — so the snapshot cases render the same chrome around static
    /// text. The app itself never sets this (see `SearchField.staticRendering`, the same trick).
    var connectionEditorStaticRendering: Bool {
        get { self[ConnectionEditorStaticRenderingKey.self] }
        set { self[ConnectionEditorStaticRenderingKey.self] = newValue }
    }
}

extension View {
    /// Renders this subtree with static controls (snapshot mode).
    func connectionEditorStaticRendering(_ isStatic: Bool = true) -> some View {
        environment(\.connectionEditorStaticRendering, isStatic)
    }
}

// MARK: - Text field

/// The bordered field from 2d, in text, mono and secure flavours.
struct EditTextField: View {

    @Binding var text: String
    var placeholder: String = ""
    var mono: Bool = false
    var secure: Bool = false
    var invalid: Bool = false
    var width: CGFloat? = 280
    let label: String
    var help: String?

    @Environment(\.connectionEditorStaticRendering) private var isStatic

    /// What the static renderer draws — secure fields show the same dots the live field would.
    private var staticText: String {
        if secure { return String(repeating: "•", count: min(max(text.count, 0), 24)) }
        return text
    }

    var body: some View {
        Group {
            if isStatic {
                Text(staticText.isEmpty ? placeholder : staticText)
                    .foregroundColor(staticText.isEmpty ? Theme.textTertiary : Theme.textPrimarySoft)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(1)
                    .kalakiField(mono: mono, invalid: invalid)
            } else if secure {
                SecureField(placeholder, text: $text)
                    .kalakiField(mono: mono, invalid: invalid)
            } else {
                TextField(placeholder, text: $text)
                    .kalakiField(mono: mono, invalid: invalid)
            }
        }
        .frame(width: width)
        .accessibilityLabel(label)
        .help(help ?? label)
    }
}

// MARK: - Pop-up

/// The `Method` control from 2d: a bordered box with the current title and the `⌃⌄` glyph.
struct EditPopup<Value: Hashable>: View {

    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    var width: CGFloat = 280
    let label: String
    var help: String?

    @Environment(\.connectionEditorStaticRendering) private var isStatic

    private var title: String {
        options.first { $0.value == selection }?.title ?? ""
    }

    var body: some View {
        Group {
            if isStatic {
                chrome
            } else {
                Menu {
                    ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                        Button(option.title) { selection = option.value }
                    }
                } label: {
                    chrome
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
            }
        }
        .frame(width: width)
        .accessibilityLabel(label)
        .accessibilityValue(title)
        .help(help ?? "\(label): \(title)")
    }

    private var chrome: some View {
        HStack(spacing: Theme.spacing8) {
            Text(title)
                .font(Theme.body)
                .foregroundColor(Theme.textPrimarySoft)
                .lineLimit(1)
            Spacer(minLength: Theme.spacing6)
            Text("⌃⌄")
                .font(Theme.uiFixed(9))
                .foregroundColor(Theme.textTertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(width: width, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .fill(Theme.contentBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .strokeBorder(Theme.inputBorder, lineWidth: Theme.hairline)
        )
        .contentShape(Rectangle())
    }
}

// MARK: - Radios

/// The mechanism radio row from 2d — `◉ Default   ○ SCRAM-SHA-1   ○ SCRAM-SHA-256`.
struct EditRadioRow<Value: Hashable>: View {

    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    let label: String

    @Environment(\.connectionEditorStaticRendering) private var isStatic

    var body: some View {
        HStack(spacing: Theme.spacing12) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let isSelected = option.value == selection
                let content = HStack(spacing: Theme.spacing4) {
                    Text(isSelected ? "◉" : "○")
                        .font(Theme.body)
                        .foregroundColor(isSelected ? Theme.accent : Theme.textSecondary)
                    Text(option.title)
                        .font(Theme.body)
                        .foregroundColor(isSelected ? Theme.textPrimarySoft : Theme.textSecondary)
                }
                .contentShape(Rectangle())

                if isStatic {
                    content
                } else {
                    Button { selection = option.value } label: { content }
                        .buttonStyle(.plain)
                        .help(option.title)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityValue(options.first { $0.value == selection }?.title ?? "")
    }
}

// MARK: - Checkbox

/// A drawn checkbox — AppKit's `Toggle` does not survive `ImageRenderer`.
struct EditCheckbox: View {

    @Binding var isOn: Bool
    let title: String
    var note: String?
    var help: String?

    @Environment(\.connectionEditorStaticRendering) private var isStatic

    var body: some View {
        let content = HStack(alignment: .firstTextBaseline, spacing: Theme.spacing8) {
            ZStack {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(isOn ? Theme.accent : Theme.contentBackground)
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(isOn ? Theme.accent : Theme.inputBorder, lineWidth: Theme.hairline)
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(.white)
                }
            }
            .frame(width: 13, height: 13)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Theme.spacing2) {
                Text(title)
                    .font(Theme.body)
                    .foregroundColor(Theme.textPrimarySoft)
                if let note {
                    Text(note)
                        .font(Theme.caption)
                        .foregroundColor(Theme.textTertiary)
                }
            }
        }
        .contentShape(Rectangle())

        Group {
            if isStatic {
                content
            } else {
                Button { isOn.toggle() } label: { content }
                    .buttonStyle(.plain)
            }
        }
        .help(help ?? title)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "on" : "off")
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
    }
}

// MARK: - File picker row

/// Path field + Choose… button (CONN-4 TLS / SSH file pickers).
struct EditFilePickerRow: View {

    @Binding var path: String
    let placeholder: String
    let label: String
    var choose: () -> Void

    @Environment(\.connectionEditorStaticRendering) private var isStatic

    var body: some View {
        HStack(spacing: Theme.spacing8) {
            EditTextField(
                text: $path,
                placeholder: placeholder,
                mono: true,
                width: 200,
                label: label,
                help: path.isEmpty ? "No file chosen yet" : path
            )
            if isStatic {
                Text("Choose…")
                    .font(Theme.control)
                    .foregroundColor(Theme.textPrimarySoft)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                            .fill(Theme.contentBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                            .strokeBorder(Theme.inputBorder, lineWidth: Theme.hairline)
                    )
            } else {
                SecondaryButton("Choose…", help: "Choose \(label.lowercased())", action: choose)
            }
            if !path.isEmpty, !isStatic {
                Button {
                    path = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").font(Theme.control)
                }
                .buttonStyle(.plain)
                .foregroundColor(Theme.textTertiary)
                .help("Clear \(label.lowercased())")
                .accessibilityLabel("Clear \(label.lowercased())")
            }
        }
    }
}

// MARK: - Colour tag picker

/// The six connection colours from 2c, as selectable dots.
struct EditColorTagPicker: View {

    @Binding var selection: ConnectionColorTag

    @Environment(\.connectionEditorStaticRendering) private var isStatic

    var body: some View {
        HStack(spacing: Theme.spacing8) {
            ForEach(ConnectionColorTag.allCases, id: \.self) { tag in
                let dot = ZStack {
                    Circle()
                        .fill(Theme.color(for: tag))
                        .frame(width: 13, height: 13)
                    Circle()
                        .strokeBorder(
                            tag == selection ? Theme.accent : Theme.borderStrong,
                            lineWidth: tag == selection ? 2 : Theme.hairline
                        )
                        .frame(width: 18, height: 18)
                }
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())

                if isStatic {
                    dot.help(tag.title)
                } else {
                    Button { selection = tag } label: { dot }
                        .buttonStyle(.plain)
                        .help(tag.title)
                        .accessibilityLabel("Color \(tag.title)")
                        .accessibilityAddTraits(tag == selection ? [.isSelected] : [])
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Color tag")
    }
}

// MARK: - Tab strip

/// The segmented underline tab strip from 2d.
struct ConnectionEditTabStrip: View {

    @Binding var selection: ConnectionEditTab

    @Environment(\.connectionEditorStaticRendering) private var isStatic

    var body: some View {
        HStack(spacing: 2) {
            ForEach(ConnectionEditTab.allCases) { tab in
                let isSelected = tab == selection
                let content = Text(tab.title)
                    .font(isSelected ? Theme.bodyStrong : Theme.body)
                    .foregroundColor(isSelected ? Theme.accentDark : Theme.textSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(isSelected ? Theme.accent : Color.clear)
                            .frame(height: 2)
                    }
                    .contentShape(Rectangle())

                if isStatic {
                    content
                } else {
                    Button { selection = tab } label: { content }
                        .buttonStyle(.plain)
                        .help("\(tab.title) settings")
                        .accessibilityLabel(tab.title)
                        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                }
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Connection settings tabs")
    }
}

// MARK: - Multi-line editor

/// The Advanced tab's raw parameter editor.
struct EditParameterEditor: View {

    @Binding var text: String
    var invalid: Bool = false
    let label: String

    @Environment(\.connectionEditorStaticRendering) private var isStatic

    var body: some View {
        Group {
            if isStatic {
                Text(text.isEmpty ? "key=value" : text)
                    .font(Theme.monoData)
                    .foregroundColor(text.isEmpty ? Theme.textTertiary : Theme.textPrimarySoft)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(width: 280, height: 56, alignment: .topLeading)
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
                TextEditor(text: $text)
                    .font(Theme.monoData)
                    .foregroundColor(Theme.textPrimarySoft)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .frame(width: 280, height: 56)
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
            }
        }
        .accessibilityLabel(label)
        .help("One key=value parameter per line. Anything Kalaki does not model explicitly lives here.")
    }
}

// MARK: - Inline error

/// Burnt-orange inline message under a field (STATE-3). `caret` positions a monospace ▲ under
/// the offending character of a connection string.
struct EditInlineError: View {
    let message: String
    var caretOffset: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let caretOffset {
                Text(String(repeating: " ", count: max(0, caretOffset)) + "▲")
                    .font(Theme.monoData)
                    .foregroundColor(Theme.errorText)
                    .lineLimit(1)
                    .accessibilityHidden(true)
            }
            Text(message)
                .font(Theme.footnote)
                .foregroundColor(Theme.errorText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityLabel("Error: \(message)")
    }
}
