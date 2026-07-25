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

// MARK: - Unavailable controls

/// How far a control that the driver cannot honour is faded out.
///
/// It stays legible — the point of leaving these controls on screen is that the user can read
/// what they already chose (see ``DriverCapabilities``), not merely notice something is greyed.
enum EditControlDimming {
    static let unavailableOpacity: Double = 0.55
}

// MARK: - Text field

/// The bordered field from 2d, in text, mono and secure flavours.
struct EditTextField: View {

    @Binding var text: String
    var placeholder: String = ""
    var mono: Bool = false
    var secure: Bool = false
    var invalid: Bool = false
    /// `false` draws the field as a read-only label. Used for settings the bundled driver cannot
    /// honour: they stay visible and keep their value, they just cannot be typed into.
    var isEnabled: Bool = true
    /// `nil` fills the row's field column, which ``EditFormRow`` has already capped at
    /// ``Theme/measureForm``. Give a width only to a field whose content has a known short shape —
    /// a port, a millisecond timeout — where filling the column would advertise room that can
    /// never be used.
    var width: CGFloat?
    let label: String
    var help: String?

    @Environment(\.connectionEditorStaticRendering) private var isStatic

    /// What the static renderer draws — secure fields show the same dots the live field would.
    private var staticText: String {
        if secure { return String(repeating: "•", count: min(max(text.count, 0), 24)) }
        return text
    }

    var body: some View {
        chrome
            .fieldColumnWidth(width)
            .opacity(isEnabled ? 1 : EditControlDimming.unavailableOpacity)
            .accessibilityLabel(isEnabled ? label : "\(label), unavailable")
            .help(help ?? label)
    }

    @ViewBuilder
    private var chrome: some View {
        if isStatic || !isEnabled {
            Text(staticText.isEmpty ? placeholder : staticText)
                .foregroundColor(staticText.isEmpty ? Theme.textTertiary : Theme.textPrimarySoft)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)
                .kalkiField(mono: mono, invalid: invalid)
        } else if secure {
            SecureField(placeholder, text: $text)
                .kalkiField(mono: mono, invalid: invalid)
        } else {
            TextField(placeholder, text: $text)
                .kalkiField(mono: mono, invalid: invalid)
        }
    }
}

// MARK: - Field width

private struct FieldColumnWidth: ViewModifier {

    /// `nil` means "take the field column", which the row has already bounded.
    let width: CGFloat?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let width {
            content.frame(width: width, alignment: .leading)
        } else {
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private extension View {
    /// Sizes a control to its own width, or to the field column when it has none.
    func fieldColumnWidth(_ width: CGFloat?) -> some View {
        modifier(FieldColumnWidth(width: width))
    }
}

// MARK: - Pop-up

/// The `Method` control from 2d: a bordered box with the current title and the `⌃⌄` glyph.
struct EditPopup<Value: Hashable>: View {

    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    /// `nil` fills the field column — see ``EditTextField/width``.
    var width: CGFloat?
    let label: String
    var help: String?
    /// Returns `false` for an option that must stay **visible but unselectable**. Dropping such an
    /// option from the list instead would leave a user whose profile already selects it wondering
    /// where it went (``DriverCapabilities``).
    var isOptionEnabled: ((Value) -> Bool)?
    /// Why a disabled option is disabled — the tooltip, and the sentence the menu row carries.
    var optionUnavailableNote: ((Value) -> String?)?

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
                        let enabled = isOptionEnabled?(option.value) ?? true
                        let note = optionUnavailableNote?(option.value)
                        Button(enabled ? option.title : option.title + DriverCapabilities.unavailableSuffix) {
                            selection = option.value
                        }
                        .disabled(!enabled)
                        .help(note ?? option.title)
                    }
                } label: {
                    chrome
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
            }
        }
        .fieldColumnWidth(width)
        .accessibilityLabel(label)
        .accessibilityValue(title)
        .help(help ?? "\(label): \(title)")
    }

    private var chrome: some View {
        HStack(spacing: Theme.gapInline) {
            Text(title)
                .font(Theme.body)
                .foregroundColor(Theme.textPrimarySoft)
                .lineLimit(1)
            Spacer(minLength: Theme.gapTight)
            Text("⌃⌄")
                .font(Theme.uiFixed(9))
                .foregroundColor(Theme.textTertiary)
                .accessibilityHidden(true)
        }
        // Mirrors `KalkiFieldModifier` exactly, so the pop-up and the text field beside it are the
        // same box at the same height rather than two boxes that nearly match.
        .padding(.horizontal, ConnectionEditMetrics.fieldPaddingHorizontal)
        .padding(.vertical, ConnectionEditMetrics.fieldPaddingVertical)
        .fieldColumnWidth(width)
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
        HStack(spacing: Theme.gapRow) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let isSelected = option.value == selection
                let content = HStack(spacing: Theme.gapLabel) {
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
    /// `false` keeps the box on screen showing its current value but refuses the click — for a
    /// setting the bundled driver never reads (``DriverCapabilities``).
    var isEnabled: Bool = true

    @Environment(\.connectionEditorStaticRendering) private var isStatic

    var body: some View {
        let content = HStack(alignment: .firstTextBaseline, spacing: Theme.gapInline) {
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

            VStack(alignment: .leading, spacing: Theme.stepMicro) {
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
            if isStatic || !isEnabled {
                content
            } else {
                Button { isOn.toggle() } label: { content }
                    .buttonStyle(.plain)
            }
        }
        .opacity(isEnabled ? 1 : EditControlDimming.unavailableOpacity)
        .help(help ?? title)
        .accessibilityLabel(isEnabled ? title : "\(title), unavailable")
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
    /// `false` shows the path but refuses the picker — the file would never be read
    /// (``DriverCapabilities``).
    var isEnabled: Bool = true
    /// Tooltip that replaces the path hint, used to say *why* a disabled row is disabled.
    var help: String?
    var choose: () -> Void

    @Environment(\.connectionEditorStaticRendering) private var isStatic

    var body: some View {
        HStack(spacing: Theme.gapInline) {
            // No explicit width: the path takes whatever the field column has left after the
            // button, so a long `/etc/ssl/...` path is readable instead of ellipsised at 200 pt.
            EditTextField(
                text: $path,
                placeholder: placeholder,
                mono: true,
                isEnabled: isEnabled,
                label: label,
                help: help ?? (path.isEmpty ? "No file chosen yet" : path)
            )
            if isStatic || !isEnabled {
                Text("Choose…")
                    .font(Theme.control)
                    .foregroundColor(Theme.textPrimarySoft)
                    .fixedSize()
                    .padding(.horizontal, Theme.gutterTight)
                    .padding(.vertical, ConnectionEditMetrics.fieldPaddingVertical)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                            .fill(Theme.contentBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                            .strokeBorder(Theme.inputBorder, lineWidth: Theme.hairline)
                    )
                    .opacity(isEnabled ? 1 : EditControlDimming.unavailableOpacity)
            } else {
                SecondaryButton("Choose…", help: "Choose \(label.lowercased())", action: choose)
            }
            // Clearing stays available even when the picker is disabled: a path the driver will
            // never read is exactly the thing a user should be able to take back out.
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
        HStack(spacing: Theme.gapInline) {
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
        // The tabs are spaced apart rather than padded, so each underline is exactly as wide as
        // the word it belongs to (visual.html §4). Padding instead would give "General" and
        // "Authentication" underlines of near-equal weight and lose which one is selected.
        HStack(spacing: Theme.padSheet) {
            ForEach(ConnectionEditTab.allCases) { tab in
                let isSelected = tab == selection
                let content = Text(tab.title)
                    .font(isSelected ? Theme.bodyStrong : Theme.body)
                    .foregroundColor(isSelected ? Theme.accentDark : Theme.textSecondary)
                    .padding(.bottom, Theme.gapInline)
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
                    .padding(.horizontal, ConnectionEditMetrics.fieldPaddingHorizontal)
                    .padding(.vertical, ConnectionEditMetrics.fieldPaddingVertical)
                    .frame(
                        maxWidth: .infinity,
                        minHeight: ConnectionEditMetrics.parameterEditorHeight,
                        maxHeight: ConnectionEditMetrics.parameterEditorHeight,
                        alignment: .topLeading
                    )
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
                    // `TextEditor` carries its own text inset, so the box padding is stepped down
                    // to land the first character on the same x as a plain field's.
                    .padding(.horizontal, Theme.stepChip)
                    .padding(.vertical, Theme.stepMicro)
                    .frame(maxWidth: .infinity)
                    .frame(height: ConnectionEditMetrics.parameterEditorHeight)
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
        .help("One key=value parameter per line. Anything Kalki does not model explicitly lives here.")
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
