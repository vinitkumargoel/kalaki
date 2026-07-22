import Combine
import Foundation
import SwiftUI

/// Copies the SET-2 appearance preferences out of `SettingsStore` (which never imports SwiftUI)
/// and into `ThemeSettings`, which every `Theme` token reads.
///
/// The two enums are deliberately separate types — `Models/` must stay UI-free — but their raw
/// values are identical, so the bridge is a `rawValue` lookup with the shipped default as the
/// fallback. `ModelsTests.testAppearanceEnumsBridgeToTheme` fails if they ever drift.
///
/// Wired once from `AppDelegate.applicationDidFinishLaunching`, and re-applied on every
/// `SettingsStore` change so SET-2 is live with no restart.
@MainActor
enum AppearanceBridge {

    private static var cancellable: AnyCancellable?

    /// Applies the shared settings and keeps applying them until the process exits.
    static func start() { start(settings: .shared) }

    /// Applies the given settings and keeps applying them until the process exits.
    static func start(settings: SettingsStore) {
        apply(settings)
        cancellable = settings.objectWillChange
            .receive(on: RunLoop.main)   // `objectWillChange` fires *before* the mutation lands.
            .sink { apply(settings) }
    }

    /// One-shot copy of the shared settings.
    static func apply() { apply(.shared) }

    /// One-shot copy. Exposed for tests and for `SettingsStore.resetAll()` callers.
    static func apply(_ settings: SettingsStore) {
        ThemeSettings.accent =
            AccentOption(rawValue: settings.accentColor.rawValue) ?? .evergreen
        ThemeSettings.textSize =
            UITextSize(rawValue: settings.uiTextSize.rawValue) ?? .medium
        ThemeSettings.rowDensity =
            RowDensity(rawValue: settings.rowDensity.rawValue) ?? .standard
        ThemeSettings.dataFontName = settings.resolvedDataFontName
        ThemeSettings.dataFontSize = CGFloat(
            min(
                SettingsStore.dataFontSizeRange.upperBound,
                max(SettingsStore.dataFontSizeRange.lowerBound, settings.dataFontSize)
            )
        )
    }

    /// Stops mirroring — used by tests that drive `ThemeSettings` directly.
    static func stop() {
        cancellable?.cancel()
        cancellable = nil
    }
}
