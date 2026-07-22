import SwiftUI

/// Installs the MON-1/2/3 tab content (T25).
///
/// One registration call: `TabKind.monitoring` becomes offerable, which is what makes the CTX-1
/// sidebar item "New Tab: Monitoring", the Go menu entry and the command palette light up.
enum MonitoringModule {

    @MainActor
    static func install() {
        TabContentRegistry.register(.monitoring) { context in
            AnyView(MonitoringTabHost(context: context))
        }
    }
}

/// Bridges the workspace's active-tab state into the monitoring view.
///
/// The tab-content host keeps background tabs alive (with `opacity(0)`), so `onAppear` /
/// `onDisappear` do **not** fire when the user switches tabs — without this bridge the 2 s poll
/// would keep running for every monitoring tab ever opened. Watching the workspace model's
/// `activeTabID` is what makes MON-2's "only while the tab is visible" real.
struct MonitoringTabHost: View {

    let context: TabContext

    var body: some View {
        if let workspace = context.coordinator as? WorkspaceModel {
            MonitoringActiveTabBridge(workspace: workspace, context: context)
        } else {
            // Any other coordinator (self-tests drive the model directly) has no tab strip, so
            // the tab is by definition the visible one.
            MonitoringView(context: context, isTabVisible: true)
        }
    }
}

private struct MonitoringActiveTabBridge: View {

    @ObservedObject var workspace: WorkspaceModel
    let context: TabContext

    var body: some View {
        MonitoringView(
            context: context,
            isTabVisible: workspace.activeTabID == context.tabID
        )
    }
}
