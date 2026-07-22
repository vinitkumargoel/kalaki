import MongoKitten
import SwiftUI

/// SET-4 Data display.
///
/// Every control carries a live mono example rendered by the very functions the table, JSON and
/// tree views call — `BSONBridge.display(_:settings:)` and `BSONBridge.extendedJSON(_:flavor:)`
/// with `SettingsStore.displaySettings`. Change a control and the example under it changes
/// because the formatter changed, not because a string was swapped.
struct DataDisplaySettingsPane: View {

    @ObservedObject var settings: SettingsStore

    static let precisionRange = 1...17
    static let previewCharacterRange = 20...500
    static let treeDepthRange = 0...10

    /// Sample values, produced by the real relaxed-JSON parser so the example values are genuine
    /// BSON, not strings pretending to be BSON.
    private static let sampleText = """
        {
          _id: ObjectId("507f1f77bcf86cd799439011"),
          thumbnail: BinData(0, "TWFuZ28gaXMgYSBuYXRpdmUgbWFjT1MgTW9uZ29EQiBleHBsb3Jlcg=="),
          total: 1248.7512345678,
          note: "Gift wrap requested — leave the parcel with the concierge if nobody answers, \
        and text on arrival."
        }
        """

    private static var sample: BSONDocument {
        (try? BSONBridge.parseRelaxed(sampleText)) ?? BSONDocument()
    }

    private var display: DisplaySettings { settings.displaySettings }

    var body: some View {
        SettingsPage(
            title: "Data display",
            subtitle: "How BSON values are rendered in the table, JSON and tree views, and in "
                + "everything you copy."
        ) {
            valuesGroup
            jsonGroup
            layoutGroup
        }
    }

    // MARK: Values

    private var valuesGroup: some View {
        SettingsGroup(title: "Values") {
            SettingsRow(label: "Dates", separated: false) {
                VStack(alignment: .leading, spacing: Theme.spacing6) {
                    KalakiSegmented(
                        options: DateDisplaySetting.allCases,
                        selection: $settings.dateDisplay,
                        title: \.title,
                        help: { "Render dates as \($0.title.lowercased())" }
                    )
                    SettingsExample(text: BSONBridge.display(sampleDate, settings: display))
                }
            }

            SettingsRow(
                label: "Number precision",
                caption: "Significant digits used for doubles. Decimal128 always prints exactly."
            ) {
                VStack(alignment: .leading, spacing: Theme.spacing6) {
                    KalakiStepper(
                        value: $settings.numberPrecision,
                        range: Self.precisionRange,
                        format: { "\($0) digits" },
                        accessibilityName: "Number precision"
                    )
                    SettingsExample(text: example(for: "total"))
                }
            }

            SettingsRow(label: "ObjectId") {
                VStack(alignment: .leading, spacing: Theme.spacing6) {
                    KalakiSegmented(
                        options: ObjectIDDisplaySetting.allCases,
                        selection: $settings.objectIDDisplay,
                        title: \.title,
                        help: { "Show ObjectIds \($0.title.lowercased())" }
                    )
                    SettingsExample(text: example(for: "_id"))
                }
            }

            SettingsRow(label: "Binary") {
                VStack(alignment: .leading, spacing: Theme.spacing6) {
                    KalakiSegmented(
                        options: BinaryDisplaySetting.allCases,
                        selection: $settings.binaryDisplay,
                        title: \.title,
                        help: { "Show binary payloads as \($0.title.lowercased())" }
                    )
                    SettingsExample(text: example(for: "thumbnail"))
                }
            }
        }
    }

    // MARK: JSON

    private var jsonGroup: some View {
        SettingsGroup(title: "Extended JSON") {
            SettingsRow(
                label: "Flavor",
                caption: settings.extendedJSONFlavor == .relaxed
                    ? "Relaxed keeps numbers and dates readable; it is what most tools accept."
                    : "Canonical wraps every value in its type so a document round-trips exactly.",
                separated: false
            ) {
                VStack(alignment: .leading, spacing: Theme.spacing6) {
                    KalakiSegmented(
                        options: ExtendedJSONFlavorSetting.allCases,
                        selection: $settings.extendedJSONFlavor,
                        title: \.title,
                        help: { "Copy and the JSON view use \($0.title.lowercased()) extended JSON" }
                    )
                    SettingsExample(
                        text: BSONBridge.extendedJSON(
                            jsonSample,
                            flavor: display.jsonFlavor,
                            pretty: false
                        ),
                        label: "Copy Document",
                        lineLimit: 3
                    )
                }
            }
        }
    }

    // MARK: Layout

    private var layoutGroup: some View {
        SettingsGroup(title: "Layout") {
            SettingsRow(
                label: "Cell preview",
                caption: "Longer values middle-truncate in table cells. The full value is always "
                    + "in the tooltip, the editor and the clipboard.",
                separated: false
            ) {
                VStack(alignment: .leading, spacing: Theme.spacing6) {
                    KalakiStepper(
                        value: $settings.maxCellPreviewCharacters,
                        range: Self.previewCharacterRange,
                        step: 10,
                        format: { "\($0) chars" },
                        accessibilityName: "Maximum cell preview characters"
                    )
                    SettingsExample(text: example(for: "note"))
                }
            }

            SettingsRow(
                label: "Tree auto-expand",
                caption: settings.maxAutoExpandedTreeDepth == 0
                    ? "The tree view opens fully collapsed."
                    : "The tree view opens with \(settings.maxAutoExpandedTreeDepth) "
                        + "\(settings.maxAutoExpandedTreeDepth == 1 ? "level" : "levels") expanded."
            ) {
                VStack(alignment: .leading, spacing: Theme.spacing6) {
                    KalakiStepper(
                        value: $settings.maxAutoExpandedTreeDepth,
                        range: Self.treeDepthRange,
                        format: { "\($0) \($0 == 1 ? "level" : "levels")" },
                        accessibilityName: "Maximum auto-expanded tree depth"
                    )
                    TreeDepthPreview(depth: settings.maxAutoExpandedTreeDepth)
                }
            }
        }
    }

    // MARK: Examples

    /// A recent instant, so the relative style shows something meaningful rather than a date in
    /// the past century.
    private var sampleDate: Date { Date().addingTimeInterval(-9_000) }

    private func example(for key: String) -> String {
        guard let value = Self.sample[key] else { return "—" }
        return BSONBridge.display(value, settings: display)
    }

    /// A small document exercising the three types the two flavors disagree about.
    private var jsonSample: BSONDocument {
        var document = BSONDocument()
        if let id = Self.sample["_id"] { document["_id"] = id }
        document["total"] = 1248.75
        document["quantity"] = Int32(3)
        document["placedAt"] = sampleDate
        return document
    }
}

/// Four nested levels, drawn open or closed according to the auto-expand depth — the same rule
/// the tree view applies when a document is first shown.
struct TreeDepthPreview: View {

    let depth: Int

    private static let nodes: [(indent: Int, label: String, value: String, token: BSONColorToken)] = [
        (0, "order", "{ 5 fields }", .neutral),
        (1, "customer", "{ 3 fields }", .neutral),
        (2, "address", "{ 4 fields }", .neutral),
        (3, "city", "\"Bengaluru\"", .string),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(Self.nodes.enumerated()), id: \.offset) { _, node in
                let visible = node.indent <= depth
                HStack(spacing: Theme.spacing4) {
                    Image(systemName: node.indent < depth ? "chevron.down" : "chevron.right")
                        .font(Theme.monoTiny)
                        .foregroundColor(Theme.textQuaternary)
                        .opacity(node.value.hasPrefix("{") ? 1 : 0)
                    Text(node.label)
                        .font(Theme.mono(10.5))
                        .foregroundColor(Theme.textPrimarySoft)
                    Text(node.value)
                        .font(Theme.mono(10.5))
                        .foregroundColor(Theme.color(for: node.token))
                }
                .padding(.leading, CGFloat(node.indent) * 14)
                .opacity(visible ? 1 : 0.25)
            }
        }
        .padding(Theme.spacing8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusChip, style: .continuous)
                .fill(Theme.chipBackground)
        )
        .frame(maxWidth: 320, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            depth == 0
                ? "Tree preview, fully collapsed"
                : "Tree preview, \(depth) \(depth == 1 ? "level" : "levels") expanded"
        )
    }
}

#Preview("Data display") {
    DataDisplaySettingsPane(
        settings: SettingsStore(defaults: UserDefaults(suiteName: "app.kalaki.preview") ?? .standard)
    )
    .frame(width: 640, height: 680)
}
