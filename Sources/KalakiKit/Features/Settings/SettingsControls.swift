import AppKit
import SwiftUI

// MARK: - Static rendering

private struct SettingsStaticRenderingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// `true` while a pane is being rasterised by `ImageRenderer` rather than shown on screen.
    ///
    /// `ImageRenderer` cannot draw the contents of an `NSScrollView`-backed `ScrollView` — a
    /// snapshot of a pane comes out as its header on an empty page. Panes therefore drop the
    /// scroll view in this mode and lay the column out at full height, which is what the
    /// snapshot cases size their canvas for.
    var settingsStaticRendering: Bool {
        get { self[SettingsStaticRenderingKey.self] }
        set { self[SettingsStaticRenderingKey.self] = newValue }
    }
}

extension View {
    /// Renders settings panes without their scroll view, for `ImageRenderer`.
    func settingsStaticRendering(_ enabled: Bool = true) -> some View {
        environment(\.settingsStaticRendering, enabled)
    }
}

// MARK: - Page scaffolding

/// One settings pane: a scrolling column of grouped cards on the sheet-tone page background.
struct SettingsPage<Content: View>: View {

    let title: String
    let subtitle: String
    @ViewBuilder var content: Content

    @Environment(\.settingsStaticRendering) private var staticRendering

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.spacing4) {
                Text(title)
                    .font(Theme.heading)
                    .foregroundColor(Theme.textPrimary)
                Text(subtitle)
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Theme.spacing20)
            .padding(.top, Theme.spacing16)
            .padding(.bottom, Theme.spacing12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            Rectangle()
                .fill(Theme.borderHairlineWarm)
                .frame(height: Theme.hairline)

            if staticRendering {
                column
            } else {
                ScrollView { column }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.sheetBackground)
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: Theme.spacing16) {
            content
        }
        .padding(Theme.spacing20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A titled card of settings rows, hairline-separated.
struct SettingsGroup<Content: View>: View {

    let title: String
    var note: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing8) {
            SectionLabel(title.uppercased(), trailingNote: note)

            VStack(alignment: .leading, spacing: 0) {
                content
            }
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
        .accessibilityElement(children: .contain)
    }
}

/// Label column + control column + optional caption, the shape every settings control uses.
struct SettingsRow<Control: View>: View {

    let label: String
    var caption: String?
    /// Draws the hairline above this row. The first row in a group leaves it off.
    var separated: Bool = true
    @ViewBuilder var control: Control

    var body: some View {
        VStack(spacing: 0) {
            if separated {
                Rectangle()
                    .fill(Theme.borderHairline)
                    .frame(height: Theme.hairline)
            }
            HStack(alignment: .firstTextBaseline, spacing: Theme.spacing14) {
                Text(label)
                    .font(Theme.body)
                    .foregroundColor(Theme.textSecondary)
                    .frame(width: 168, alignment: .trailing)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: Theme.spacing6) {
                    control
                    if let caption {
                        Text(caption)
                            .font(Theme.caption)
                            .foregroundColor(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, Theme.spacing16)
            .padding(.vertical, Theme.spacing12)
        }
        .accessibilityElement(children: .contain)
    }
}

/// A full-width block inside a group (statements, tables, previews) with no label column.
struct SettingsBlock<Content: View>: View {

    var separated: Bool = true
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            if separated {
                Rectangle()
                    .fill(Theme.borderHairline)
                    .frame(height: Theme.hairline)
            }
            content
                .padding(.horizontal, Theme.spacing16)
                .padding(.vertical, Theme.spacing12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The mono "this is what it will look like" line under a data-display control (SET-4).
struct SettingsExample: View {

    let text: String
    var label: String = "Example"
    /// Values wrap over this many lines. A single-line example truncates in the middle, the way
    /// a table cell does; a multi-line one (JSON) truncates at the end so it reads in order.
    var lineLimit: Int = 1

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.spacing6) {
            Text(label)
                .font(Theme.caption)
                .foregroundColor(Theme.textQuaternary)
            Text(text)
                .font(Theme.monoData)
                .foregroundColor(Theme.textPrimarySoft)
                .lineLimit(lineLimit)
                .truncationMode(lineLimit == 1 ? .middle : .tail)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.horizontal, Theme.spacing8)
        .padding(.vertical, Theme.spacing4)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusChip, style: .continuous)
                .fill(Theme.chipBackground)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(text)")
    }
}

// MARK: - Switch

/// Token-drawn on/off switch.
///
/// Hand-drawn rather than `Toggle(.switch)` for two reasons: the design tokens own every colour
/// in this app, and `ImageRenderer` (the snapshot harness) cannot rasterise AppKit-backed
/// controls — a state with no snapshot counts as not built.
struct KalakiSwitch: View {

    @Binding var isOn: Bool
    let label: String
    var help: String?

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: Theme.spacing8) {
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn ? Theme.accent : Theme.segmentedBackground)
                        .frame(width: 30, height: 17)
                    Circle()
                        .fill(Theme.contentBackground)
                        .frame(width: 13, height: 13)
                        .padding(.horizontal, 2)
                        .shadow(color: Theme.sheetShadow.color.opacity(0.25), radius: 1, y: 0.5)
                }
                .overlay(
                    Capsule()
                        .strokeBorder(isOn ? Color.clear : Theme.inputBorder, lineWidth: Theme.hairline)
                        .frame(width: 30, height: 17)
                )
                Text(label)
                    .font(Theme.control)
                    .foregroundColor(Theme.textPrimarySoft)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help ?? label)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Segmented control

/// Token-drawn segmented picker over any `Hashable` option list.
struct KalakiSegmented<Option: Hashable>: View {

    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var help: (Option) -> String = { _ in "" }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button {
                    selection = option
                } label: {
                    Text(title(option))
                        .font(selected ? Theme.controlStrong : Theme.control)
                        .foregroundColor(selected ? Theme.accentDark : Theme.textPrimarySoft)
                        .padding(.horizontal, Theme.spacing10)
                        .padding(.vertical, 4)
                        .frame(minWidth: 44)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.radiusChip, style: .continuous)
                                .fill(selected ? Theme.contentBackground : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.radiusChip, style: .continuous)
                                .strokeBorder(
                                    selected ? Theme.accentRowBorder : Color.clear,
                                    lineWidth: Theme.hairline
                                )
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(helpText(for: option))
                .accessibilityLabel(title(option))
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                .fill(Theme.segmentedBackground)
        )
        .fixedSize()
    }

    private func helpText(for option: Option) -> String {
        let detail = help(option)
        return detail.isEmpty ? title(option) : detail
    }
}

// MARK: - Radio group

/// Vertical radio list — used where each choice needs a sentence of explanation (SET-3 count
/// strategy).
struct KalakiRadioGroup<Option: Hashable>: View {

    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var detail: (Option) -> String = { _ in "" }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing8) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button {
                    selection = option
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.spacing8) {
                        ZStack {
                            Circle()
                                .strokeBorder(
                                    selected ? Theme.accent : Theme.inputBorder,
                                    lineWidth: selected ? 4 : Theme.hairline
                                )
                                .frame(width: 12, height: 12)
                        }
                        .frame(width: 12, height: 12)
                        .padding(.top, 1)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(title(option))
                                .font(Theme.control)
                                .foregroundColor(Theme.textPrimarySoft)
                            let text = detail(option)
                            if !text.isEmpty {
                                Text(text)
                                    .font(Theme.caption)
                                    .foregroundColor(Theme.textTertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(detail(option).isEmpty ? title(option) : detail(option))
                .accessibilityLabel(title(option))
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
    }
}

// MARK: - Popup

/// Token-drawn pop-up button. The closed state is pure SwiftUI (so it rasterises in snapshots);
/// the open state is a popover list of real buttons.
struct KalakiPopup<Option: Hashable>: View {

    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var width: CGFloat = 220
    var accessibilityName: String
    /// Renders the closed control without the popover attachment — snapshot cases use this so
    /// the harness never has to drive a presentation.
    var staticRendering: Bool = false

    @Environment(\.settingsStaticRendering) private var environmentStaticRendering
    @State private var isPresented = false

    var body: some View {
        Group {
            if staticRendering || environmentStaticRendering {
                closedControl
            } else {
                closedControl
                    .popover(isPresented: $isPresented, arrowEdge: .bottom) { list }
            }
        }
    }

    private var closedControl: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: Theme.spacing6) {
                Text(title(selection))
                    .font(Theme.control)
                    .foregroundColor(Theme.textPrimarySoft)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: Theme.spacing6)
                Image(systemName: "chevron.up.chevron.down")
                    .font(Theme.monoTiny)
                    .foregroundColor(Theme.textTertiary)
            }
            .padding(.horizontal, Theme.spacing10)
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
        .buttonStyle(.plain)
        .help("\(accessibilityName): \(title(selection))")
        .accessibilityLabel(accessibilityName)
        .accessibilityValue(title(selection))
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(options, id: \.self) { option in
                    let selected = option == selection
                    Button {
                        selection = option
                        isPresented = false
                    } label: {
                        HStack(spacing: Theme.spacing6) {
                            Image(systemName: "checkmark")
                                .font(Theme.monoTiny)
                                .foregroundColor(selected ? Theme.accent : Color.clear)
                            Text(title(option))
                                .font(Theme.control)
                                .foregroundColor(Theme.textPrimarySoft)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Theme.spacing10)
                        .padding(.vertical, 5)
                        .frame(width: width, alignment: .leading)
                        .background(selected ? Theme.accentTint : Color.clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(title(option))
                    .accessibilityLabel(title(option))
                    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                }
            }
            .padding(.vertical, Theme.spacing4)
        }
        .frame(width: width, height: min(CGFloat(options.count) * 26 + 8, 280))
    }
}

// MARK: - Stepper

/// Numeric control: − / value / ＋, clamped to a range.
///
/// Steppers rather than text fields because every value here is bounded and because
/// `ImageRenderer` cannot rasterise AppKit field editors.
struct KalakiStepper: View {

    @Binding var value: Int
    let range: ClosedRange<Int>
    var step: Int = 1
    var format: (Int) -> String = { "\($0)" }
    var accessibilityName: String

    var body: some View {
        HStack(spacing: 0) {
            button(symbol: "minus", enabled: value > range.lowerBound, help: "Decrease \(accessibilityName)") {
                value = max(range.lowerBound, value - step)
            }

            Text(format(value))
                .font(Theme.monoField)
                .foregroundColor(Theme.textPrimarySoft)
                .frame(minWidth: 78)
                .padding(.vertical, 4)
                .accessibilityHidden(true)

            button(symbol: "plus", enabled: value < range.upperBound, help: "Increase \(accessibilityName)") {
                value = min(range.upperBound, value + step)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .strokeBorder(Theme.inputBorder, lineWidth: Theme.hairline)
        )
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .fill(Theme.contentBackground)
        )
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityName)
        .accessibilityValue(format(value))
    }

    private func button(
        symbol: String,
        enabled: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Theme.monoSmall)
                .foregroundColor(enabled ? Theme.textPrimarySoft : Theme.textQuaternary)
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(enabled ? help : "\(accessibilityName) is already at its limit")
        .accessibilityLabel(help)
    }
}

// MARK: - Swatch

/// Accent swatch (SET-2). Icon-only, so `help` and the accessibility label are mandatory.
struct AccentSwatch: View {

    let option: AccentOption
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(option.base)
                    .frame(width: 22, height: 22)
                if isSelected {
                    Circle()
                        .strokeBorder(option.dark, lineWidth: 2)
                        .frame(width: 22, height: 22)
                    Image(systemName: "checkmark")
                        .font(Theme.uiFixed(9, .bold))
                        .foregroundColor(.white)
                }
            }
            .frame(width: 30, height: 30)
            .background(
                Circle()
                    .strokeBorder(isSelected ? Theme.accent : Color.clear, lineWidth: Theme.hairline)
            )
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Use the \(option.label) accent color")
        .accessibilityLabel("\(option.label) accent color")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Danger row

/// A destructive action inside a settings card: red text button plus a truthful caption.
struct SettingsDangerButton: View {

    let title: String
    let help: String
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.controlStrong)
                .foregroundColor(isEnabled ? Theme.destructive : Theme.textTertiary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(help)
        .accessibilityLabel(title)
    }
}

#Preview("Settings controls") {
    struct Harness: View {
        @State private var on = true
        @State private var density = RowDensitySetting.standard
        @State private var number = 12
        @State private var sort = DefaultSortSetting.none
        var body: some View {
            SettingsPage(title: "Controls", subtitle: "Every shared settings control.") {
                SettingsGroup(title: "Sampler") {
                    SettingsRow(label: "Switch", separated: false) {
                        KalakiSwitch(isOn: $on, label: "Enabled")
                    }
                    SettingsRow(label: "Segmented") {
                        KalakiSegmented(
                            options: RowDensitySetting.allCases,
                            selection: $density,
                            title: \.title
                        )
                    }
                    SettingsRow(label: "Stepper", caption: "11–14 pt") {
                        KalakiStepper(value: $number, range: 11...14, accessibilityName: "Size")
                    }
                    SettingsRow(label: "Popup") {
                        KalakiPopup(
                            options: DefaultSortSetting.allCases,
                            selection: $sort,
                            title: \.title,
                            accessibilityName: "Default sort"
                        )
                    }
                }
            }
            .frame(width: 620, height: 460)
        }
    }
    return Harness()
}
