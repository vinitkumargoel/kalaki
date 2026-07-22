import SwiftUI

/// SET-1 General.
struct GeneralSettingsPane: View {

    @ObservedObject var settings: SettingsStore

    var body: some View {
        SettingsPage(
            title: "General",
            subtitle: "Defaults for new query tabs, and how Kalki behaves at launch and quit."
        ) {
            SettingsGroup(title: "Queries") {
                SettingsRow(
                    label: "Default limit",
                    caption: "Every new query tab starts with this page size. "
                        + "Currently \(settings.defaultQueryLimit) documents per page.",
                    separated: false
                ) {
                    KalkiSegmented(
                        options: SettingsStore.queryLimitChoices,
                        selection: $settings.defaultQueryLimit,
                        title: { "\($0)" },
                        help: { "Load \($0) documents per page" }
                    )
                }

                SettingsRow(
                    label: "Default sort",
                    caption: settings.defaultSort.sortText.map { "New tabs open with sort \($0)." }
                        ?? "New tabs open in natural order — the order the server returns."
                ) {
                    KalkiPopup(
                        options: DefaultSortSetting.allCases,
                        selection: $settings.defaultSort,
                        title: \.title,
                        width: 200,
                        accessibilityName: "Default sort"
                    )
                }
            }

            SettingsGroup(title: "Documents") {
                SettingsRow(
                    label: "Double-click a row",
                    caption: settings.rowDoubleClickAction == .openEditor
                        ? "Double-clicking a result row opens the document editor sheet."
                        : "Double-clicking a result row expands it in place, under the row.",
                    separated: false
                ) {
                    KalkiPopup(
                        options: RowDoubleClickAction.allCases,
                        selection: $settings.rowDoubleClickAction,
                        title: \.title,
                        width: 220,
                        accessibilityName: "Double-click row action"
                    )
                }
            }

            SettingsGroup(title: "Windows") {
                SettingsRow(
                    label: "At launch",
                    caption: "Off means Kalki always opens on the welcome window.",
                    separated: false
                ) {
                    KalkiSwitch(
                        isOn: $settings.restoresWindowsAtLaunch,
                        label: "Restore open workspace windows and tabs",
                        help: "Reopen the workspace windows and tabs that were open when Kalki last quit"
                    )
                }

                SettingsRow(
                    label: "At quit",
                    caption: "Off means ⌘Q closes live connections without asking."
                ) {
                    KalkiSwitch(
                        isOn: $settings.confirmsQuitWithActiveConnections,
                        label: "Confirm when connections are still open",
                        help: "Ask before quitting while a connection is live"
                    )
                }
            }
        }
    }
}

#Preview("General") {
    GeneralSettingsPane(
        settings: SettingsStore(defaults: UserDefaults(suiteName: "com.kalkidb.preview") ?? .standard)
    )
    .frame(width: 600, height: 560)
}
