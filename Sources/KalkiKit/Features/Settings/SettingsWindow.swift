import AppKit
import SwiftUI

// MARK: - Panes

/// The ten Settings panes (SET-1 … SET-10), in rail order.
///
/// Safety sits directly after Connections rather than at the end of the rail: it is the pane that
/// governs what happens on the connection you just configured, and burying the product's headline
/// safeguard under Advanced would be an odd thing to do.
enum SettingsPaneID: String, CaseIterable, Identifiable, Sendable {
    case general
    case appearance
    case query
    case dataDisplay
    case connections
    case safety
    case privacy
    case shortcuts
    case advanced
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .appearance: return "Appearance"
        case .query: return "Query"
        case .dataDisplay: return "Data display"
        case .connections: return "Connections"
        case .safety: return "Safety"
        case .privacy: return "Privacy"
        case .shortcuts: return "Shortcuts"
        case .advanced: return "Advanced"
        case .about: return "About"
        }
    }

    /// Glyph shown in the rail. §6 draws four of these ("Settings rail"); the other six are
    /// borrowed from the groups that already name the same thing elsewhere in the app, so the
    /// rail teaches the vocabulary rather than inventing a second one.
    var icon: Icon {
        switch self {
        case .general: return .sliders
        case .appearance: return .contrast
        case .query: return .filter
        case .dataDisplay: return .columns
        case .connections: return .connection
        case .safety: return .shield
        case .privacy: return .lock
        case .shortcuts: return .keyboard
        case .advanced: return .wrench
        case .about: return .info
        }
    }

    /// The PRD requirement the pane implements — shown as the pane subtitle's provenance in the
    /// component gallery and used by the self-tests.
    var requirement: String {
        switch self {
        case .general: return "SET-1"
        case .appearance: return "SET-2"
        case .query: return "SET-3"
        case .dataDisplay: return "SET-4"
        case .connections: return "SET-5"
        case .privacy: return "SET-6"
        case .shortcuts: return "SET-7"
        case .advanced: return "SET-8"
        case .about: return "SET-9"
        case .safety: return "SET-10"
        }
    }
}

// MARK: - Root

/// The rail's one dimension, named so the snapshots can derive a pane width from it instead of
/// restating a number that only the view knows.
enum SettingsRail {
    static let width: CGFloat = 186
}

/// The Settings window's content: icon rail on the left, the selected pane on the right.
///
/// Every control writes straight through to `SettingsStore`, which persists to `UserDefaults` on
/// each change — there is no Apply button and nothing to save.
struct KalkiSettingsView: View {

    @ObservedObject var settings: SettingsStore
    @ObservedObject var history: HistoryStore
    @ObservedObject var profiles: ProfilesStore
    @ObservedObject var audit: WriteAuditLog
    @State private var selection: SettingsPaneID

    /// The four stores are injected rather than defaulted to `.shared`: a default argument is
    /// evaluated in the caller's isolation, and all four singletons are main-actor isolated.
    init(
        settings: SettingsStore,
        history: HistoryStore,
        profiles: ProfilesStore,
        audit: WriteAuditLog,
        selection: SettingsPaneID = .general
    ) {
        self.settings = settings
        self.history = history
        self.profiles = profiles
        self.audit = audit
        _selection = State(initialValue: selection)
    }

    var body: some View {
        HStack(spacing: 0) {
            rail
            Rectangle()
                .fill(Theme.borderStrong)
                .frame(width: Theme.hairline)
            pane
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.sheetBackground)
        .onAppear {
            // Everything SET-6/SET-8 gate is live from the moment the window can change it.
            SettingsActions.applyLiveConsumers(settings: settings, history: history)
        }
    }

    // MARK: Rail

    private var rail: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsPaneID.allCases) { pane in
                railRow(pane)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.step2)
        .padding(.vertical, Theme.gutterTight)
        .frame(width: SettingsRail.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebarBackground)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings sections")
    }

    private func railRow(_ pane: SettingsPaneID) -> some View {
        let selected = pane == selection
        return Button {
            selection = pane
        } label: {
            HStack(spacing: Theme.gapInline) {
                IconView(pane.icon, size: Theme.iconChrome)
                    .foregroundColor(selected ? Theme.accentDark : Theme.textSecondary)
                    .frame(width: 16)
                Text(pane.title)
                    .font(selected ? Theme.controlStrong : Theme.control)
                    .foregroundColor(selected ? Theme.accentDark : Theme.textPrimarySoft)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.step2)
            .frame(height: Theme.sidebarGroupRowHeight)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                    .fill(selected ? Theme.accentTint : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(pane.title) settings (\(pane.requirement))")
        .accessibilityLabel(pane.title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: Pane

    @ViewBuilder
    private var pane: some View {
        switch selection {
        case .general: GeneralSettingsPane(settings: settings)
        case .appearance: AppearanceSettingsPane(settings: settings)
        case .query: QuerySettingsPane(settings: settings, history: history)
        case .dataDisplay: DataDisplaySettingsPane(settings: settings)
        case .connections: ConnectionsSettingsPane(settings: settings, profiles: profiles)
        case .safety: SafetySettingsPane(settings: settings, audit: audit)
        case .privacy: PrivacySettingsPane(settings: settings)
        case .shortcuts: ShortcutsSettingsPane()
        case .advanced: AdvancedSettingsPane(settings: settings)
        case .about: AboutSettingsPane()
        }
    }
}

// MARK: - Window

/// Hosts ``KalkiSettingsView`` in a real macOS Settings window and owns the ⌘, command.
///
/// A SwiftUI `Settings` scene is not usable here: it would have to be declared inside
/// `KalkiApp` (T01's file). An `NSWindow` gives the same window class — single instance, titled,
/// non-document — while keeping every line of this feature inside `Features/Settings/`.
@MainActor
final class KalkiSettingsWindow: NSObject, NSWindowDelegate {

    static let shared = KalkiSettingsWindow()

    static let windowIdentifier = "kalki.settings"
    /// visual.html §25: "a separate 720 × 520 window with a rail, the way a Mac app does it".
    static let contentSize = CGSize(width: Theme.settingsWidth, height: Theme.settingsHeight)

    private var window: NSWindow?

    private override init() { super.init() }

    /// Wires ⌘, and brings SET-6 / SET-8 into effect at launch.
    ///
    /// **Integration point.** Call once from `AppDelegate.applicationDidFinishLaunching`:
    /// ```swift
    /// KalkiSettingsWindow.install()
    /// ```
    static func install() {
        KalkiLogging.apply(.shared)
        KalkiCrashReporter.apply(.shared)
        AppActions.shared.register(.settings) { KalkiSettingsWindow.shared.present() }
        // Help ▸ Keyboard Shortcuts is the SET-7 reference, so it opens the pane that renders
        // the KEY table rather than an unrelated window.
        AppActions.shared.register(.shortcutReference) {
            KalkiSettingsWindow.shared.present(pane: .shortcuts)
        }
    }

    /// Opens (or focuses) the Settings window on `pane`.
    func present(pane: SettingsPaneID = .general) {
        if let window {
            // Re-seed the root so a second visit lands on the pane that was asked for; a live
            // `@State` selection would otherwise keep whatever the user last clicked.
            window.contentView = makeContentView(pane: pane)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = makeContentView(pane: pane)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier(Self.windowIdentifier)
        window.title = "Kalki Settings"
        window.contentView = hosting
        window.contentMinSize = Self.contentSize
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }

    /// The hosted settings root, opened on `pane`.
    private func makeContentView(pane: SettingsPaneID) -> NSView {
        NSHostingView(
            rootView: KalkiSettingsView(
                settings: .shared,
                history: .shared,
                profiles: .shared,
                audit: .shared,
                selection: pane
            )
                .toastHost()
                .confirmHost()
        )
    }

    /// `true` while the window is on screen — the smoke step asserts on it.
    var isPresented: Bool { window?.isVisible ?? false }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

#Preview("Settings") {
    KalkiSettingsView(
        settings: SettingsStore(defaults: UserDefaults(suiteName: "com.kalkidb.preview") ?? .standard),
        history: HistoryStore(
            directory: FileManager.default.temporaryDirectory,
            fileName: "preview-history.json"
        ),
        profiles: ProfilesStore(
            directory: FileManager.default.temporaryDirectory,
            fileName: "preview-connections.json",
            purgesKeychainOnRemove: false
        ),
        audit: WriteAuditLog(
            directory: FileManager.default.temporaryDirectory,
            fileName: "preview-write-audit.jsonl",
            isEnabled: { true }
        )
    )
    .frame(width: Theme.settingsWidth, height: Theme.settingsHeight)
}
