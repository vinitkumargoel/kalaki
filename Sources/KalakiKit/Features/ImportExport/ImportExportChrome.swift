import SwiftUI

/// Fixed geometry for the import / export sheets, matching the connection editor card (2d).
enum ImportExportMetrics {
    static let sheetWidth: CGFloat = 660
    static let gutter: CGFloat = 18
    static let bodyHeight: CGFloat = 372
    static let listRowHeight: CGFloat = 24
    static let previewHeight: CGFloat = 186
}

/// The shared sheet shell: title row, body, footer strip.
///
/// Same 11 pt card, 18 pt gutters and footer strip as the document-editing sheets, so the two
/// families read as one design language.
struct ImportExportSheetCard<Body: View, Footer: View>: View {

    let title: String
    let subtitle: String
    var trailingBadge: (text: String, spoken: String, help: String)?
    @ViewBuilder var content: () -> Body
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.spacing10) {
                Text(title)
                    .font(Theme.sheetTitle)
                    .foregroundColor(Theme.textPrimary)

                Text(subtitle)
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: Theme.spacing8)

                if let trailingBadge {
                    OutlineBadge(
                        text: trailingBadge.text,
                        accessibilityText: trailingBadge.spoken,
                        help: trailingBadge.help
                    )
                }
            }
            .padding(.horizontal, ImportExportMetrics.gutter)
            .padding(.top, 14)
            .padding(.bottom, 12)

            content()
                .padding(.horizontal, ImportExportMetrics.gutter)
                .frame(height: ImportExportMetrics.bodyHeight, alignment: .top)

            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)

            footer()
                .padding(.horizontal, ImportExportMetrics.gutter)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .background(Theme.sheetFooterBackground)
        }
        .frame(width: ImportExportMetrics.sheetWidth)
        .background(Theme.sheetBackground)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSheet, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusSheet, style: .continuous)
                .strokeBorder(Color.black.opacity(0.1), lineWidth: Theme.hairline)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title), \(subtitle)")
    }
}

/// A bordered panel that scrolls in the app and lays out flat under `ImageRenderer`.
struct ImportExportPanel<Content: View>: View {

    var height: CGFloat
    var background: Color = Theme.contentBackground
    @ViewBuilder var content: () -> Content

    @Environment(\.documentsStaticRendering) private var staticRendering

    var body: some View {
        Group {
            if staticRendering {
                content()
                    .padding(Theme.spacing8)
                    .frame(maxWidth: .infinity, maxHeight: height, alignment: .topLeading)
                    .clipped()
            } else {
                ScrollView {
                    content()
                        .padding(Theme.spacing8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: height)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .fill(background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
        )
    }
}

/// A `.segmented` picker that also survives `ImageRenderer`.
///
/// `.pickerStyle(.segmented)` is AppKit-backed and rasterises as a striped bar, so a snapshot of
/// a sheet built around segmented controls says nothing about what the user sees. The app always
/// gets the real `Picker`; only the snapshot harness gets the flat stand-in.
struct SegmentedChoice<Value: Hashable>: View {

    let title: String
    @Binding var selection: Value
    /// Options in the order they are shown.
    let options: [(value: Value, title: String)]
    var width: CGFloat?
    var help: String

    @Environment(\.documentsStaticRendering) private var staticRendering

    var body: some View {
        Group {
            if staticRendering {
                HStack(spacing: 0) {
                    ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                        Text(option.title)
                            .font(Theme.control)
                            .foregroundColor(option.value == selection ? Theme.textPrimary : Theme.textSecondary)
                            .lineLimit(1)
                            .padding(.horizontal, Theme.spacing10)
                            .frame(maxWidth: .infinity)
                            .frame(height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                                    .fill(option.value == selection ? Theme.contentBackground : Color.clear)
                                    .padding(1)
                            )
                        if index < options.count - 1 {
                            Rectangle().fill(Theme.borderMid).frame(width: Theme.hairline, height: 12)
                        }
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                        .fill(Theme.segmentedBackground)
                )
            } else {
                Picker(title, selection: $selection) {
                    ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                        Text(option.title).tag(option.value)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
        .frame(width: width)
        .help(help)
        .accessibilityLabel(title)
    }
}

/// A one-line text field that also survives `ImageRenderer`.
///
/// AppKit-backed editors rasterise as a hazard bar, so the snapshot harness gets the same chrome
/// around a plain label; the app always gets the real `TextField`.
struct MappingField: View {

    let placeholder: String
    @Binding var text: String
    var width: CGFloat
    var isEnabled: Bool = true
    var help: String

    @Environment(\.documentsStaticRendering) private var staticRendering

    var body: some View {
        Group {
            if staticRendering {
                Text(text.isEmpty ? placeholder : text)
                    .font(Theme.monoData)
                    .foregroundColor(
                        text.isEmpty
                            ? Theme.textTertiary
                            : (isEnabled ? Theme.textPrimary : Theme.textTertiary)
                    )
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                            .fill(Theme.contentBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                            .strokeBorder(Theme.inputBorder, lineWidth: Theme.hairline)
                    )
            } else {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .kalakiField(mono: true)
            }
        }
        .frame(width: width)
        .disabled(!isEnabled)
        .help(help)
        .accessibilityLabel(placeholder)
    }
}

/// Determinate / indeterminate progress strip with the live counts beside it (STATE-2).
struct TransferProgressView: View {

    let progress: TransferProgress
    let verb: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing8) {
            HStack(spacing: Theme.spacing8) {
                Text(verb)
                    .font(Theme.controlStrong)
                    .foregroundColor(Theme.textPrimary)
                Spacer()
                Text(progress.countText)
                    .font(Theme.monoData)
                    .foregroundColor(Theme.textSecondary)
            }

            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.segmentedBackground)
                    Capsule()
                        .fill(Theme.accent)
                        .frame(width: barWidth(in: geometry.size.width))
                }
            }
            .frame(height: 6)

            HStack(spacing: Theme.spacing8) {
                Text(progress.bytesText)
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.textSecondarySoft)
                if let rate = progress.rateText {
                    Text("·").font(Theme.monoSmall).foregroundColor(Theme.textQuaternary)
                    Text(rate)
                        .font(Theme.monoSmall)
                        .foregroundColor(Theme.textSecondarySoft)
                }
                Spacer()
                if progress.fraction == nil {
                    Text("Total unknown — the file is streamed")
                        .font(Theme.caption)
                        .foregroundColor(Theme.textTertiary)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(verb). \(progress.countText).")
    }

    /// Indeterminate runs draw a fixed 22 % stub rather than animating, so the snapshot of this
    /// state is stable and the bar never pretends to know a percentage it does not.
    private func barWidth(in total: CGFloat) -> CGFloat {
        guard let fraction = progress.fraction else { return total * 0.22 }
        return max(2, total * CGFloat(fraction))
    }
}

/// Label + value row used by both sheets' summary panels.
struct ImportExportStat: View {
    let label: String
    let value: String
    var tone: Color = Theme.textPrimary

    var body: some View {
        HStack(spacing: Theme.spacing8) {
            Text(label)
                .font(Theme.footnote)
                .foregroundColor(Theme.textSecondary)
                .frame(width: 96, alignment: .leading)
            Text(value)
                .font(Theme.monoData)
                .foregroundColor(tone)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(value)")
    }
}
