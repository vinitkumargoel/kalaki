import Foundation

/// Per-collection persistence for the table's column layout (CTX-6: "hidden set persists per
/// collection"; VIEW-2: "drag-resize (persist per collection)").
///
/// Column layout is a UI preference, not user data, so it lives in `UserDefaults` next to the
/// rest of the SET-* settings rather than in Application Support JSON (PRD §4 Persistence:
/// "settings in `UserDefaults`"). One key per connection + namespace, so the same collection on
/// staging and on production keep their own widths.
@MainActor
final class TableLayoutStore {

    static let shared = TableLayoutStore()

    private let defaults: UserDefaults
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    /// Write-through cache: the table asks for a layout on every render pass, and a `UserDefaults`
    /// read plus a JSON decode per pass would show up in a scroll profile.
    private var cache: [String: TableColumnLayout] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// `kalaki.table.layout.<connection>.<db>.<collection>`.
    static func key(connectionID: UUID, database: String, collection: String) -> String {
        "kalaki.table.layout.\(connectionID.uuidString).\(database).\(collection)"
    }

    func layout(for key: String) -> TableColumnLayout {
        if let cached = cache[key] { return cached }
        guard let data = defaults.data(forKey: key),
              let layout = try? decoder.decode(TableColumnLayout.self, from: data) else {
            let empty = TableColumnLayout()
            cache[key] = empty
            return empty
        }
        cache[key] = layout
        return layout
    }

    func save(_ layout: TableColumnLayout, for key: String) {
        cache[key] = layout
        guard !layout.isDefault else {
            defaults.removeObject(forKey: key)
            return
        }
        guard let data = try? encoder.encode(layout) else { return }
        defaults.set(data, forKey: key)
    }

    /// CTX-6 "Reset Columns" — forgets everything stored for this collection.
    func reset(for key: String) {
        cache[key] = TableColumnLayout()
        defaults.removeObject(forKey: key)
    }
}
