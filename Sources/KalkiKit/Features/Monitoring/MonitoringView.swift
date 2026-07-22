import SwiftUI

/// The live monitoring tab: owns the ``MonitoringModel`` and feeds it the two signals that
/// govern the MON-2 energy rule — whether this tab is the visible one, and whether its window is
/// active.
struct MonitoringView: View {

    /// `true` when this tab is the front tab of its window. Supplied by
    /// ``MonitoringTabHost``, which watches the workspace's active-tab publisher.
    let isTabVisible: Bool

    @StateObject private var model: MonitoringModel
    @Environment(\.controlActiveState) private var controlActiveState

    init(context: TabContext, isTabVisible: Bool) {
        self.isTabVisible = isTabVisible
        _model = StateObject(wrappedValue: MonitoringModel(context: context))
    }

    /// Direct-model initialiser used by the self-tests, which drive the real view model without
    /// a workspace window around it.
    init(model: MonitoringModel, isTabVisible: Bool = true) {
        self.isTabVisible = isTabVisible
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        MonitoringScreen(
            state: model.viewState,
            filterText: $model.opsFilter,
            onlyActive: $model.onlyActiveOverOneSecond,
            actions: model.actions,
            killBlockedReason: model.killBlockedReason
        )
        .onAppear {
            model.setTabVisible(isTabVisible)
            model.setWindowActive(controlActiveState != .inactive)
            model.start()
        }
        .onDisappear { model.stop() }
        .onChange(of: isTabVisible) { model.setTabVisible(isTabVisible) }
        .onChange(of: controlActiveState) {
            model.setWindowActive(controlActiveState != .inactive)
        }
    }
}
