import Combine
import Foundation

// MARK: - Setting value types

/// SET-1 default sort.
enum DefaultSortSetting: String, Codable, CaseIterable, Hashable, Sendable {
    case none
    case idDescending

    var title: String {
        switch self {
        case .none: return "None"
        case .idDescending: return "_id descending"
        }
    }

    /// The sort document text a new query bar starts with, or `nil` for no sort.
    var sortText: String? {
        switch self {
        case .none: return nil
        case .idDescending: return "{ _id: -1 }"
        }
    }
}

/// SET-1 double-click behaviour on a result row.
enum RowDoubleClickAction: String, Codable, CaseIterable, Hashable, Sendable {
    case openEditor
    case expandInline

    var title: String {
        switch self {
        case .openEditor: return "Open document editor"
        case .expandInline: return "Expand row inline"
        }
    }
}

/// SET-2 accent colour. Evergreen is the design default (PRD §3.1); the five alternates and
/// their raw values mirror `Theme`'s `AccentOption` exactly, so the UI layer bridges with
/// `AccentOption(rawValue: settings.accentColor.rawValue)` and the two can never disagree.
/// The model keeps its own copy so `Models/` never imports SwiftUI.
enum AccentColorSetting: String, Codable, CaseIterable, Hashable, Sendable {
    case evergreen
    case ocean
    case indigo
    case plum
    case ember
    case graphite

    var hex: String {
        switch self {
        case .evergreen: return "#0E6B4E"
        case .ocean: return "#0B6272"
        case .indigo: return "#2F4E9E"
        case .plum: return "#6D3F7A"
        case .ember: return "#A8541B"
        case .graphite: return "#4A4A4F"
        }
    }

    /// Hover / pressed variant.
    var darkHex: String {
        switch self {
        case .evergreen: return "#0A523C"
        case .ocean: return "#084B57"
        case .indigo: return "#233C7B"
        case .plum: return "#54305E"
        case .ember: return "#853F12"
        case .graphite: return "#343438"
        }
    }

    var title: String {
        switch self {
        case .evergreen: return "Evergreen"
        case .ocean: return "Ocean"
        case .indigo: return "Indigo"
        case .plum: return "Plum"
        case .ember: return "Ember"
        case .graphite: return "Graphite"
        }
    }
}

/// SET-2 UI text size. Raw values mirror `Theme`'s `UITextSize`.
enum UITextSizeSetting: String, Codable, CaseIterable, Hashable, Sendable {
    case small
    case medium
    case large

    var title: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        }
    }

    /// Multiplier applied to the design's UI type scale.
    var scale: Double {
        switch self {
        case .small: return 0.92
        case .medium: return 1.0
        case .large: return 1.12
        }
    }
}

/// SET-2 data font family.
enum DataFontSetting: String, Codable, CaseIterable, Hashable, Sendable {
    case sfMono
    case menlo
    case custom

    var title: String {
        switch self {
        case .sfMono: return "SF Mono"
        case .menlo: return "Menlo"
        case .custom: return "Custom…"
        }
    }

    var fontName: String? {
        switch self {
        case .sfMono: return "SF Mono"
        case .menlo: return "Menlo"
        case .custom: return nil
        }
    }
}

/// SET-2 row density — the pixel heights come from PRD §3.1. Raw values mirror `Theme`'s
/// `RowDensity`.
enum RowDensitySetting: String, Codable, CaseIterable, Hashable, Sendable {
    case compact
    case standard
    case relaxed

    var title: String {
        switch self {
        case .compact: return "Compact"
        case .standard: return "Default"
        case .relaxed: return "Relaxed"
        }
    }

    var rowHeight: Double {
        switch self {
        case .compact: return 24
        case .standard: return 28
        case .relaxed: return 32
        }
    }
}

/// SET-3 history retention.
enum HistoryRetentionSetting: String, Codable, CaseIterable, Hashable, Sendable {
    case hundred
    case fiveHundred
    case thousand
    case unlimited

    var title: String {
        switch self {
        case .hundred: return "100 entries"
        case .fiveHundred: return "500 entries"
        case .thousand: return "1 000 entries"
        case .unlimited: return "Unlimited"
        }
    }

    /// `nil` means no cap.
    var limit: Int? {
        switch self {
        case .hundred: return 100
        case .fiveHundred: return 500
        case .thousand: return 1_000
        case .unlimited: return nil
        }
    }
}

/// SET-3 count strategy (QRY-4).
enum CountStrategySetting: String, Codable, CaseIterable, Hashable, Sendable {
    case exactThenEstimate
    case alwaysEstimate

    var title: String {
        switch self {
        case .exactThenEstimate: return "Exact, then estimate"
        case .alwaysEstimate: return "Always estimate"
        }
    }
}

/// SET-4 date rendering.
enum DateDisplaySetting: String, Codable, CaseIterable, Hashable, Sendable {
    case iso8601UTC
    case local
    case relative

    var title: String {
        switch self {
        case .iso8601UTC: return "ISO 8601 (UTC)"
        case .local: return "Local time"
        case .relative: return "Relative"
        }
    }
}

/// SET-4 ObjectId rendering.
enum ObjectIDDisplaySetting: String, Codable, CaseIterable, Hashable, Sendable {
    case middleTruncated
    case full

    var title: String {
        switch self {
        case .middleTruncated: return "Middle-truncated"
        case .full: return "Full"
        }
    }
}

/// SET-4 extended JSON flavour, used by copy actions and the JSON view.
enum ExtendedJSONFlavorSetting: String, Codable, CaseIterable, Hashable, Sendable {
    case relaxed
    case canonical

    var title: String {
        switch self {
        case .relaxed: return "Relaxed"
        case .canonical: return "Canonical"
        }
    }
}

/// SET-4 binary rendering.
enum BinaryDisplaySetting: String, Codable, CaseIterable, Hashable, Sendable {
    case base64
    case hex
    case sizeOnly

    var title: String {
        switch self {
        case .base64: return "Base64"
        case .hex: return "Hexadecimal"
        case .sizeOnly: return "Size only"
        }
    }
}

/// SET-8 log level.
enum LogLevelSetting: String, Codable, CaseIterable, Hashable, Sendable {
    case error
    case warning
    case info
    case debug
    case trace

    var title: String {
        switch self {
        case .error: return "Error"
        case .warning: return "Warning"
        case .info: return "Info"
        case .debug: return "Debug"
        case .trace: return "Trace"
        }
    }
}

// MARK: - SettingsStore

/// Every user preference (SET-1 … SET-8), one `@Published` property per item, backed by
/// `UserDefaults`: read at init, written through on every change, live for any observer.
///
/// The Settings *window* is T26 — this type is only the state.
@MainActor
final class SettingsStore: ObservableObject {

    static let shared = SettingsStore()

    private let defaults: UserDefaults
    /// Suppresses write-through while the store is loading or resetting.
    private var isApplyingStoredValues = false

    // MARK: SET-1 General

    @Published var defaultQueryLimit: Int = Defaults.defaultQueryLimit {
        didSet { write(defaultQueryLimit, .defaultQueryLimit) }
    }
    @Published var defaultSort: DefaultSortSetting = Defaults.defaultSort {
        didSet { write(defaultSort.rawValue, .defaultSort) }
    }
    @Published var restoresWindowsAtLaunch: Bool = Defaults.restoresWindowsAtLaunch {
        didSet { write(restoresWindowsAtLaunch, .restoresWindowsAtLaunch) }
    }
    @Published var rowDoubleClickAction: RowDoubleClickAction = Defaults.rowDoubleClickAction {
        didSet { write(rowDoubleClickAction.rawValue, .rowDoubleClickAction) }
    }
    @Published var confirmsQuitWithActiveConnections: Bool = Defaults.confirmsQuitWithActiveConnections {
        didSet { write(confirmsQuitWithActiveConnections, .confirmsQuitWithActiveConnections) }
    }

    /// The query-limit choices offered by the Settings window (SET-1).
    static let queryLimitChoices = [25, 50, 100, 200]

    // MARK: SET-2 Appearance

    @Published var accentColor: AccentColorSetting = Defaults.accentColor {
        didSet { write(accentColor.rawValue, .accentColor) }
    }
    @Published var uiTextSize: UITextSizeSetting = Defaults.uiTextSize {
        didSet { write(uiTextSize.rawValue, .uiTextSize) }
    }
    @Published var dataFont: DataFontSetting = Defaults.dataFont {
        didSet { write(dataFont.rawValue, .dataFont) }
    }
    @Published var customDataFontName: String = Defaults.customDataFontName {
        didSet { write(customDataFontName, .customDataFontName) }
    }
    @Published var dataFontSize: Int = Defaults.dataFontSize {
        didSet { write(dataFontSize, .dataFontSize) }
    }
    @Published var rowDensity: RowDensitySetting = Defaults.rowDensity {
        didSet { write(rowDensity.rawValue, .rowDensity) }
    }

    /// Font family actually used for data, honouring the custom choice.
    var resolvedDataFontName: String {
        if dataFont == .custom, !customDataFontName.isEmpty { return customDataFontName }
        return dataFont.fontName ?? "SF Mono"
    }

    /// Data-font size bounds from PRD SET-2.
    static let dataFontSizeRange = 11...14

    // MARK: SET-3 Query

    @Published var defaultMaxTimeMS: Int = Defaults.defaultMaxTimeMS {
        didSet { write(defaultMaxTimeMS, .defaultMaxTimeMS) }
    }
    @Published var autocompleteEnabled: Bool = Defaults.autocompleteEnabled {
        didSet { write(autocompleteEnabled, .autocompleteEnabled) }
    }
    @Published var historyRetention: HistoryRetentionSetting = Defaults.historyRetention {
        didSet { write(historyRetention.rawValue, .historyRetention) }
    }
    @Published var countStrategy: CountStrategySetting = Defaults.countStrategy {
        didSet { write(countStrategy.rawValue, .countStrategy) }
    }
    /// How long an exact `countDocuments` may run before Kalaki falls back to an estimate
    /// (QRY-4 says 5 s).
    @Published var exactCountBudgetMS: Int = Defaults.exactCountBudgetMS {
        didSet { write(exactCountBudgetMS, .exactCountBudgetMS) }
    }
    /// How many documents each aggregation stage samples for its live preview (AGG-2).
    @Published var aggregationPreviewSampleSize: Int = Defaults.aggregationPreviewSampleSize {
        didSet { write(aggregationPreviewSampleSize, .aggregationPreviewSampleSize) }
    }

    /// Bounds for ``aggregationPreviewSampleSize`` (AGG-2).
    static let aggregationPreviewSampleRange = 1...50

    // MARK: SET-4 Data display

    @Published var dateDisplay: DateDisplaySetting = Defaults.dateDisplay {
        didSet { write(dateDisplay.rawValue, .dateDisplay) }
    }
    @Published var numberPrecision: Int = Defaults.numberPrecision {
        didSet { write(numberPrecision, .numberPrecision) }
    }
    @Published var objectIDDisplay: ObjectIDDisplaySetting = Defaults.objectIDDisplay {
        didSet { write(objectIDDisplay.rawValue, .objectIDDisplay) }
    }
    @Published var extendedJSONFlavor: ExtendedJSONFlavorSetting = Defaults.extendedJSONFlavor {
        didSet { write(extendedJSONFlavor.rawValue, .extendedJSONFlavor) }
    }
    @Published var binaryDisplay: BinaryDisplaySetting = Defaults.binaryDisplay {
        didSet { write(binaryDisplay.rawValue, .binaryDisplay) }
    }
    @Published var maxCellPreviewCharacters: Int = Defaults.maxCellPreviewCharacters {
        didSet { write(maxCellPreviewCharacters, .maxCellPreviewCharacters) }
    }
    @Published var maxAutoExpandedTreeDepth: Int = Defaults.maxAutoExpandedTreeDepth {
        didSet { write(maxAutoExpandedTreeDepth, .maxAutoExpandedTreeDepth) }
    }

    // MARK: SET-5 Connections

    @Published var defaultConnectTimeoutMS: Int = Defaults.defaultConnectTimeoutMS {
        didSet { write(defaultConnectTimeoutMS, .defaultConnectTimeoutMS) }
    }
    @Published var defaultSocketTimeoutMS: Int = Defaults.defaultSocketTimeoutMS {
        didSet { write(defaultSocketTimeoutMS, .defaultSocketTimeoutMS) }
    }
    @Published var defaultReadPreference: ReadPreference = Defaults.defaultReadPreference {
        didSet { write(defaultReadPreference.rawValue, .defaultReadPreference) }
    }
    @Published var autoReconnectEnabled: Bool = Defaults.autoReconnectEnabled {
        didSet { write(autoReconnectEnabled, .autoReconnectEnabled) }
    }
    @Published var maxReconnectAttempts: Int = Defaults.maxReconnectAttempts {
        didSet { write(maxReconnectAttempts, .maxReconnectAttempts) }
    }

    // MARK: SET-6 Privacy

    @Published var crashReportsEnabled: Bool = Defaults.crashReportsEnabled {
        didSet { write(crashReportsEnabled, .crashReportsEnabled) }
    }

    // MARK: SET-8 Advanced

    @Published var logLevel: LogLevelSetting = Defaults.logLevel {
        didSet { write(logLevel.rawValue, .logLevel) }
    }

    // MARK: - Defaults (PRD SET-1 … SET-8)

    enum Defaults {
        static let defaultQueryLimit = 50
        static let defaultSort = DefaultSortSetting.none
        static let restoresWindowsAtLaunch = true
        static let rowDoubleClickAction = RowDoubleClickAction.openEditor
        static let confirmsQuitWithActiveConnections = true

        static let accentColor = AccentColorSetting.evergreen
        static let uiTextSize = UITextSizeSetting.medium
        static let dataFont = DataFontSetting.sfMono
        static let customDataFontName = ""
        static let dataFontSize = 12
        static let rowDensity = RowDensitySetting.standard

        static let defaultMaxTimeMS = 30_000
        static let autocompleteEnabled = true
        static let historyRetention = HistoryRetentionSetting.fiveHundred
        static let countStrategy = CountStrategySetting.exactThenEstimate
        static let exactCountBudgetMS = 5_000
        static let aggregationPreviewSampleSize = 10

        static let dateDisplay = DateDisplaySetting.iso8601UTC
        static let numberPrecision = 6
        static let objectIDDisplay = ObjectIDDisplaySetting.middleTruncated
        static let extendedJSONFlavor = ExtendedJSONFlavorSetting.relaxed
        static let binaryDisplay = BinaryDisplaySetting.base64
        static let maxCellPreviewCharacters = 120
        static let maxAutoExpandedTreeDepth = 2

        static let defaultConnectTimeoutMS = 10_000
        static let defaultSocketTimeoutMS = 30_000
        static let defaultReadPreference = ReadPreference.primary
        static let autoReconnectEnabled = true
        static let maxReconnectAttempts = 5

        static let crashReportsEnabled = false

        static let logLevel = LogLevelSetting.info
    }

    // MARK: - Keys

    enum Key: String, CaseIterable {
        case defaultQueryLimit = "kalaki.settings.defaultQueryLimit"
        case defaultSort = "kalaki.settings.defaultSort"
        case restoresWindowsAtLaunch = "kalaki.settings.restoresWindowsAtLaunch"
        case rowDoubleClickAction = "kalaki.settings.rowDoubleClickAction"
        case confirmsQuitWithActiveConnections = "kalaki.settings.confirmsQuitWithActiveConnections"

        case accentColor = "kalaki.settings.accentColor"
        case uiTextSize = "kalaki.settings.uiTextSize"
        case dataFont = "kalaki.settings.dataFont"
        case customDataFontName = "kalaki.settings.customDataFontName"
        case dataFontSize = "kalaki.settings.dataFontSize"
        case rowDensity = "kalaki.settings.rowDensity"

        case defaultMaxTimeMS = "kalaki.settings.defaultMaxTimeMS"
        case autocompleteEnabled = "kalaki.settings.autocompleteEnabled"
        case historyRetention = "kalaki.settings.historyRetention"
        case countStrategy = "kalaki.settings.countStrategy"
        case exactCountBudgetMS = "kalaki.settings.exactCountBudgetMS"
        case aggregationPreviewSampleSize = "kalaki.settings.aggregationPreviewSampleSize"

        case dateDisplay = "kalaki.settings.dateDisplay"
        case numberPrecision = "kalaki.settings.numberPrecision"
        case objectIDDisplay = "kalaki.settings.objectIDDisplay"
        case extendedJSONFlavor = "kalaki.settings.extendedJSONFlavor"
        case binaryDisplay = "kalaki.settings.binaryDisplay"
        case maxCellPreviewCharacters = "kalaki.settings.maxCellPreviewCharacters"
        case maxAutoExpandedTreeDepth = "kalaki.settings.maxAutoExpandedTreeDepth"

        case defaultConnectTimeoutMS = "kalaki.settings.defaultConnectTimeoutMS"
        case defaultSocketTimeoutMS = "kalaki.settings.defaultSocketTimeoutMS"
        case defaultReadPreference = "kalaki.settings.defaultReadPreference"
        case autoReconnectEnabled = "kalaki.settings.autoReconnectEnabled"
        case maxReconnectAttempts = "kalaki.settings.maxReconnectAttempts"

        case crashReportsEnabled = "kalaki.settings.crashReportsEnabled"

        case logLevel = "kalaki.settings.logLevel"
    }

    // MARK: - Init

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    /// Reads every stored value, falling back to the PRD default when a key is absent or holds
    /// an unknown raw value.
    func load() {
        isApplyingStoredValues = true
        defer { isApplyingStoredValues = false }

        defaultQueryLimit = int(.defaultQueryLimit, Defaults.defaultQueryLimit)
        defaultSort = enumValue(.defaultSort, Defaults.defaultSort)
        restoresWindowsAtLaunch = bool(.restoresWindowsAtLaunch, Defaults.restoresWindowsAtLaunch)
        rowDoubleClickAction = enumValue(.rowDoubleClickAction, Defaults.rowDoubleClickAction)
        confirmsQuitWithActiveConnections =
            bool(.confirmsQuitWithActiveConnections, Defaults.confirmsQuitWithActiveConnections)

        accentColor = enumValue(.accentColor, Defaults.accentColor)
        uiTextSize = enumValue(.uiTextSize, Defaults.uiTextSize)
        dataFont = enumValue(.dataFont, Defaults.dataFont)
        customDataFontName = string(.customDataFontName, Defaults.customDataFontName)
        dataFontSize = int(.dataFontSize, Defaults.dataFontSize)
        rowDensity = enumValue(.rowDensity, Defaults.rowDensity)

        defaultMaxTimeMS = int(.defaultMaxTimeMS, Defaults.defaultMaxTimeMS)
        autocompleteEnabled = bool(.autocompleteEnabled, Defaults.autocompleteEnabled)
        historyRetention = enumValue(.historyRetention, Defaults.historyRetention)
        countStrategy = enumValue(.countStrategy, Defaults.countStrategy)
        exactCountBudgetMS = int(.exactCountBudgetMS, Defaults.exactCountBudgetMS)
        aggregationPreviewSampleSize = int(.aggregationPreviewSampleSize, Defaults.aggregationPreviewSampleSize)

        dateDisplay = enumValue(.dateDisplay, Defaults.dateDisplay)
        numberPrecision = int(.numberPrecision, Defaults.numberPrecision)
        objectIDDisplay = enumValue(.objectIDDisplay, Defaults.objectIDDisplay)
        extendedJSONFlavor = enumValue(.extendedJSONFlavor, Defaults.extendedJSONFlavor)
        binaryDisplay = enumValue(.binaryDisplay, Defaults.binaryDisplay)
        maxCellPreviewCharacters = int(.maxCellPreviewCharacters, Defaults.maxCellPreviewCharacters)
        maxAutoExpandedTreeDepth = int(.maxAutoExpandedTreeDepth, Defaults.maxAutoExpandedTreeDepth)

        defaultConnectTimeoutMS = int(.defaultConnectTimeoutMS, Defaults.defaultConnectTimeoutMS)
        defaultSocketTimeoutMS = int(.defaultSocketTimeoutMS, Defaults.defaultSocketTimeoutMS)
        defaultReadPreference = enumValue(.defaultReadPreference, Defaults.defaultReadPreference)
        autoReconnectEnabled = bool(.autoReconnectEnabled, Defaults.autoReconnectEnabled)
        maxReconnectAttempts = int(.maxReconnectAttempts, Defaults.maxReconnectAttempts)

        crashReportsEnabled = bool(.crashReportsEnabled, Defaults.crashReportsEnabled)

        logLevel = enumValue(.logLevel, Defaults.logLevel)
    }

    /// SET-8 "Reset All Settings" — clears every stored key and restores the PRD defaults.
    func resetAll() {
        for key in Key.allCases { defaults.removeObject(forKey: key.rawValue) }
        load()
        objectWillChange.send()
    }

    /// True when nothing has been changed from the shipped defaults.
    var isAtDefaults: Bool {
        Key.allCases.allSatisfy { defaults.object(forKey: $0.rawValue) == nil }
    }

    // MARK: - Storage helpers

    private func write(_ value: Any, _ key: Key) {
        guard !isApplyingStoredValues else { return }
        defaults.set(value, forKey: key.rawValue)
    }

    private func int(_ key: Key, _ fallback: Int) -> Int {
        guard let value = defaults.object(forKey: key.rawValue) as? Int else { return fallback }
        return value
    }

    private func bool(_ key: Key, _ fallback: Bool) -> Bool {
        guard let value = defaults.object(forKey: key.rawValue) as? Bool else { return fallback }
        return value
    }

    private func string(_ key: Key, _ fallback: String) -> String {
        guard let value = defaults.object(forKey: key.rawValue) as? String else { return fallback }
        return value
    }

    private func enumValue<T: RawRepresentable>(_ key: Key, _ fallback: T) -> T
    where T.RawValue == String {
        guard let raw = defaults.object(forKey: key.rawValue) as? String,
              let value = T(rawValue: raw) else { return fallback }
        return value
    }
}
