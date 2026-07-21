import SwiftUI

/// Chrome shared by every Mango window: the toast stack (STATE-5), the confirmation sheet
/// (STATE-4/9), the size floor the components are laid out for, and the shell command handlers.
private struct MangoWindowChrome: ViewModifier {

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
    /// Wraps a window root in Mango's shared chrome.
    func mangoWindowChrome(
        minWidth: CGFloat = Theme.minWindowWidth,
        minHeight: CGFloat = Theme.minWindowHeight
    ) -> some View {
        modifier(MangoWindowChrome(minWidth: minWidth, minHeight: minHeight))
    }
}
