import SwiftUI

/// SET-2 Appearance.
///
/// Every control here writes to `SettingsStore` and then pushes the value straight into
/// `ThemeSettings` through `AppearanceBridge`, so the accent, the UI text scale, the data font
/// and the row density are already in force by the time this view's body runs again — the
/// previews below are drawn with the very same `Theme` tokens the workspace grid uses.
struct AppearanceSettingsPane: View {

    @ObservedObject var settings: SettingsStore

    /// Enumerating installed fonts touches the font server; do it once per window.
    @State private var fontChoices: [MonospacedFonts.Choice] = MonospacedFonts.choices()

    var body: some View {
        SettingsPage(
            title: "Appearance",
            subtitle: "Accent color, text sizes and data-grid density. Changes apply immediately."
        ) {
            accentGroup
            textGroup
            densityGroup
        }
    }

    // MARK: Accent

    private var accentGroup: some View {
        SettingsGroup(title: "Accent color") {
            SettingsRow(
                label: "Accent",
                caption: "\(currentAccent.label) tints buttons, selection, badges and focus rings "
                    + "across every window.",
                separated: false
            ) {
                HStack(spacing: Theme.spacing4) {
                    ForEach(AccentOption.allCases) { option in
                        AccentSwatch(option: option, isSelected: option == currentAccent) {
                            accentBinding.wrappedValue = option
                        }
                    }
                }
            }

            SettingsBlock {
                VStack(alignment: .leading, spacing: Theme.spacing8) {
                    Text("Preview")
                        .font(Theme.caption)
                        .foregroundColor(Theme.textQuaternary)
                    HStack(spacing: Theme.spacing10) {
                        Text("Run")
                            .font(Theme.controlStrong)
                            // Same label colour `AccentButtonStyle` paints on a filled accent
                            // pill, so the preview matches the real button exactly.
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                                    .fill(Theme.accent)
                            )
                        Text("shop › orders")
                            .font(Theme.control)
                            .foregroundColor(Theme.accentDark)
                            .padding(.horizontal, Theme.spacing8)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: Theme.radiusChip, style: .continuous)
                                    .fill(Theme.accentTint)
                            )
                        RoundedRectangle(cornerRadius: Theme.radiusRow, style: .continuous)
                            .fill(Theme.accentRowTint)
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.radiusRow, style: .continuous)
                                    .strokeBorder(Theme.accentRowBorder, lineWidth: Theme.hairline)
                            )
                            .frame(width: 120, height: 22)
                            .overlay(
                                Text("selected row")
                                    .font(Theme.caption)
                                    .foregroundColor(Theme.accentDark)
                            )
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Accent preview using \(currentAccent.label)")
            }
        }
    }

    // MARK: Text

    private var textGroup: some View {
        SettingsGroup(title: "Text") {
            SettingsRow(
                label: "UI text size",
                caption: "Scales every interface label by ×"
                    + String(format: "%.2f", ThemeSettings.textSize.scale) + ".",
                separated: false
            ) {
                KalakiSegmented(
                    options: UITextSizeSetting.allCases,
                    selection: textSizeBinding,
                    title: \.title,
                    help: { "Use \($0.title.lowercased()) interface text" }
                )
            }

            SettingsRow(
                label: "Data font",
                caption: "Used for every document value, URI and count. "
                    + "\(fontChoices.count) monospaced \(fontChoices.count == 1 ? "family" : "families") available."
            ) {
                KalakiPopup(
                    options: fontChoices,
                    selection: fontChoiceBinding,
                    title: \.title,
                    width: 240,
                    accessibilityName: "Data font"
                )
            }

            SettingsRow(label: "Data size", caption: "Between 11 and 14 pt (PRD ships 12 pt).") {
                VStack(alignment: .leading, spacing: Theme.spacing6) {
                    KalakiStepper(
                        value: dataFontSizeBinding,
                        range: SettingsStore.dataFontSizeRange,
                        format: { "\($0) pt" },
                        accessibilityName: "Data font size"
                    )
                    Text("507f1f77bcf86cd799439011 · 1,248,003 · 24 ms")
                        .font(Theme.dataFont())
                        .foregroundColor(Theme.textPrimarySoft)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityLabel("Data font sample")
                }
            }
        }
    }

    // MARK: Density

    private var densityGroup: some View {
        SettingsGroup(title: "Density") {
            SettingsRow(
                label: "Row density",
                caption: "Data rows are \(Int(Theme.rowHeight)) pt tall.",
                separated: false
            ) {
                KalakiSegmented(
                    options: RowDensitySetting.allCases,
                    selection: densityBinding,
                    title: \.title,
                    help: { "\($0.title) — \(Int($0.rowHeight)) pt rows" }
                )
            }

            SettingsBlock {
                VStack(alignment: .leading, spacing: Theme.spacing8) {
                    Text("Preview")
                        .font(Theme.caption)
                        .foregroundColor(Theme.textQuaternary)
                    DensityPreviewGrid()
                }
            }
        }
    }

    // MARK: Bindings

    /// The accent currently in force, read from the live theme input so the preview and the
    /// swatch ring can never disagree with what the rest of the app is drawing.
    private var currentAccent: AccentOption { ThemeSettings.accent }

    private var accentBinding: Binding<AccentOption> {
        Binding(
            get: { ThemeSettings.accent },
            set: { option in
                settings.accentColor = AccentColorSetting(rawValue: option.rawValue) ?? .evergreen
                AppearanceBridge.apply(settings)
            }
        )
    }

    private var textSizeBinding: Binding<UITextSizeSetting> {
        appearanceBinding(get: { settings.uiTextSize }, set: { settings.uiTextSize = $0 })
    }

    private var densityBinding: Binding<RowDensitySetting> {
        appearanceBinding(get: { settings.rowDensity }, set: { settings.rowDensity = $0 })
    }

    private var dataFontSizeBinding: Binding<Int> {
        appearanceBinding(get: { settings.dataFontSize }, set: { settings.dataFontSize = $0 })
    }

    private var fontChoiceBinding: Binding<MonospacedFonts.Choice> {
        Binding(
            get: {
                MonospacedFonts.choice(
                    for: settings.dataFont,
                    customName: settings.customDataFontName
                )
            },
            set: { choice in
                MonospacedFonts.apply(choice, to: settings)
                AppearanceBridge.apply(settings)
            }
        )
    }

    private func appearanceBinding<Value>(
        get: @escaping () -> Value,
        set: @escaping (Value) -> Void
    ) -> Binding<Value> {
        Binding(
            get: get,
            set: { value in
                set(value)
                AppearanceBridge.apply(settings)
            }
        )
    }
}

/// Three data rows drawn with the live `Theme.rowHeight` and `Theme.dataFont()` — the same
/// tokens the workspace table uses, so what this shows is what the grid will do.
struct DensityPreviewGrid: View {

    private static let rows: [(String, String, String)] = [
        ("507f1f77bcf86cd799439011", "\"shipped\"", "1,248.75"),
        ("507f1f77bcf86cd799439012", "\"pending\"", "84.10"),
        ("507f1f77bcf86cd799439013", "\"cancelled\"", "0.00"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                header("_id", width: 210)
                header("status", width: 110)
                header("total", width: 90)
            }
            .frame(height: Theme.headerRowHeight)
            .background(Theme.tableHeaderBackground)

            ForEach(Array(Self.rows.enumerated()), id: \.offset) { index, row in
                Rectangle()
                    .fill(Theme.borderHairline)
                    .frame(height: Theme.hairline)
                HStack(spacing: 0) {
                    cell(row.0, width: 210, token: .objectId)
                    cell(row.1, width: 110, token: .string)
                    cell(row.2, width: 90, token: .number)
                }
                .frame(height: Theme.rowHeight)
                .background(index == 0 ? Theme.accentRowTint : Theme.contentBackground)
            }
        }
        .frame(width: 410)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusChip, style: .continuous)
                .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusChip, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Row density preview at \(Int(Theme.rowHeight)) points per row")
    }

    private func header(_ title: String, width: CGFloat) -> some View {
        Text(title)
            .font(Theme.caption)
            .foregroundColor(Theme.textTertiary)
            .padding(.horizontal, Theme.spacing8)
            .frame(width: width, alignment: .leading)
    }

    private func cell(_ text: String, width: CGFloat, token: BSONColorToken) -> some View {
        Text(text)
            .font(Theme.dataFont())
            .foregroundColor(Theme.color(for: token))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, Theme.spacing8)
            .frame(width: width, alignment: .leading)
    }
}

#Preview("Appearance") {
    AppearanceSettingsPane(
        settings: SettingsStore(defaults: UserDefaults(suiteName: "app.kalaki.preview") ?? .standard)
    )
    .frame(width: 620, height: 620)
}
