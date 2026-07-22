import SwiftUI

/// SET-1 General.
struct GeneralSettingsPane: View {

    @ObservedObject var settings: SettingsStore

    var body: some View {
        SettingsPage(
            title: "General",
            subtitle: "Defaults for new query tabs, and how Kalaki behaves at launch and quit."
        ) {
            SettingsGroup(title: "Queries") {
                SettingsRow(
                    label: "Default limit",
                    caption: "Every new query tab starts with this page size. "
                        + "Currently \(settings.defaultQueryLimit) documents per page.",
                    separated: false
                ) {
                    KalakiSegmented(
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
                    KalakiPopup(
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
                    KalakiPopup(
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
                    caption: "Off means Kalaki always opens on the welcome window.",
                    separated: false
                ) {
                    KalakiSwitch(
                        isOn: $settings.restoresWindowsAtLaunch,
                        label: "Restore open workspace windows and tabs",
                        help: "Reopen the workspace windows and tabs that were open when Kalaki last quit"
                    )
                }

                SettingsRow(
                    label: "At quit",
                    caption: "Off means ⌘Q closes live connections without asking."
                ) {
                    KalakiSwitch(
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
        settings: SettingsStore(defaults: UserDefaults(suiteName: "app.kalaki.preview") ?? .standard)
    )
    .frame(width: 600, height: 560)
}
