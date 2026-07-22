import SwiftUI

/// Chrome shared by every Kalki window: the toast stack (STATE-5), the confirmation sheet
/// (STATE-4/9), the size floor the components are laid out for, and the shell command handlers.
private struct KalkiWindowChrome: ViewModifier {

    @Environment(\.openWindow) private var openWindow

    let minWidth: CGFloat
    let minHeight: CGFloat

    func body(content: Content) -> some View {
        content
            .frame(minWidth: minWidth, minHeight: minHeight)
            .background(Theme.contentBackground)
            .toastHost()
            .confirmHost()
            .onAppear {
                AppActions.shared.registerShellDefaults(openWindow: openWindow)
            }
    }
}

extension View {
    /// Wraps a window root in Kalki's shared chrome.
    func kalkiWindowChrome(
        minWidth: CGFloat = Theme.minWindowWidth,
        minHeight: CGFloat = Theme.minWindowHeight
    ) -> some View {
        modifier(KalkiWindowChrome(minWidth: minWidth, minHeight: minHeight))
    }
}
