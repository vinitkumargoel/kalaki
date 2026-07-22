# T01 — App shell & design system

Wave: 0 · Status: DONE · Owner: T01
Depends on: nothing · Parallel with: T02, T03
PRD: §3.1 tokens, SHELL-5 (menu skeleton), STATE-4, STATE-5, KEY, NFR-2/5
Owns: `Sources/Kalaki/App/`, `Sources/Kalaki/UI/`

## Goal

Replace the scaffold `main.swift` with the real app entry, and build the design system + app-wide interaction machinery every other task consumes: theme tokens, shared components, toast system, destructive-confirmation system, menu bar, window scaffolding.

## Build

1. **App entry** (`App/KalakiApp.swift`, `AppDelegate.swift`): SwiftUI `@main` App. Windows: `Window("Welcome")`, `Window("Connections")`, `WindowGroup` for workspaces — all `.windowStyle(.hiddenTitleBar)` (traffic lights overlay content per design). Since we run as a SwiftPM executable: `NSApp.setActivationPolicy(.regular)` + activate on launch so the window and menu bar appear from `swift run`. Route: welcome shows at launch (T10 fills its content; until then a Theme-styled placeholder view is acceptable *in this task only* — T10 must delete it).
2. **`UI/Theme.swift`**: every token from PRD §3.1 as `static let` (Colors from hex, Fonts: `.system(size:)` + `.monospaced` variants, metrics: rowHeight28, sidebarRow24, radii, etc.). BSON color set as an enum-keyed accessor. Accent must read from `SettingsStore` when it exists (T02) — code it as a computed token with a temporary constant fallback.
3. **Components** (`UI/Components/`): `EnvBadge(env)` (PROD/STG/DEV per tokens) · `ROBadge` · `ViewBadge` · `KeyHint("⌘N")` (mono 10 gray) · `AccentButton`/`SecondaryButton` (design's pill styles, with optional KeyHint inside) · `StatusDot(state)` · `EmptyStateView(icon:title:message:cta:)` · `SkeletonRows(shape:)` (shimmering table-shaped placeholder rows) · `ErrorBanner(text:detail:retry:)` (burnt-orange tone) · `MonoText` helper enforcing middle truncation (`.truncationMode(.middle)`).
4. **`ToastCenter`** per README contract: top-right stack inside each window (overlay via a `ToastHost` view modifier applied at window root), success/warning auto-dismiss 4 s, error sticky with ×, optional action button ("Reveal"), max 3 visible + collapse counter, slide/fade animation honoring Reduce Motion.
5. **`ConfirmCenter`** per contract: sheet-based destructive dialog — red confirm button, message, optional live count line, `typeToConfirm` text field gate, `prodWeight` variant (PROD banner strip + 1.5 s enable delay), Cancel default. Plus `unsavedChanges` triad dialog. Async API returning the choice.
6. **Menu bar** (`App/MenuCommands.swift`): full menu skeleton per SHELL-5 with every KEY shortcut registered, dispatching through a `FocusedValue`/notification-based `AppActions` registry so later tasks attach real handlers without touching this file's structure. Items with no handler yet auto-disable.
7. **App icon**: programmatic NSImage "M on evergreen rounded square" set as `NSApp.applicationIconImage` (design 2a brand mark).

## Wire-up checklist

- Toasts and confirms are demonstrable from a hidden debug menu item (Help ▸ "Component Gallery") that shows every component in every state — this replaces mock screens elsewhere and stays in the app (it's a real gallery, not mock data).
- Menu shortcuts don't collide; disabled items render disabled, not missing.
- All components render correctly at 1× and 2× and in the 680–1440 pt window range.

## Acceptance

- `swift run Kalaki` opens a hidden-title-bar window with the menu bar and dock icon.
- Component Gallery demonstrates: all badges, buttons, dots, skeleton, empty state, error banner, 3 toast kinds, destructive confirm (plain / type-to-confirm / prodWeight), unsaved-changes dialog.
- Zero inline hex outside `Theme.swift`. Warning-clean build.

## Completion note (T01)

Shipped `Sources/KalakiKit/App/` (KalakiApp four scenes hidden-title-bar, AppDelegate launch/dock/menu surgery, AppActions handler registry, MenuCommands SHELL-5 menu bar, Shortcuts = the single KEY registry, AppIcon, KalakiWindow, WindowChrome) and `Sources/KalakiKit/UI/` (Theme with every PRD §3.1 token incl. amber warning tone and all six BSON colours, Components: badges, buttons, fields, KeyHint, MonoText, StatusDot, Skeleton, EmptyState, Banners, ToastCenter, ConfirmCenter with all four destructive variants, Component Gallery). PRD IDs: §3.1 tokens, SHELL-5, STATE-1…STATE-10, KEY (all 24 bindings), NFR-2/NFR-5.

Verified: `swift build` warning-clean over all 28 owned files · `swift test --filter AppShell` 36/36 · `swift run Kalaki --selftest shell` 17/17 (live `mongodb://127.0.0.1:27017`) · 34 shell snapshots rendered · `KALAKI_SMOKE=1 swift run Kalaki` → SMOKE OK.

Bug found and fixed by the smoke harness: Save / Close Tab / Close Window were declared in `CommandGroup(replacing: .saveItem)`, a document-app placement that never materialises here — the items and their ⌘S / ⌘W / ⌘⇧W bindings were silently absent from the menu bar. They now live in the `.newItem` group.

Registration symbols for the integrator: `AppShellSelfTests.cases`, `AppShellSnapshots.cases`, `AppShellSmokeSteps.cases` (Registry.swift left untouched).

### Wave-0 integration note (integrator)

- `AppShellSelfTests/Snapshots/SmokeSteps.cases` are now wired into `Support/Registry.swift`;
  `--selftest shell` runs 17 cases and the 35 shell snapshots render.
- `ThemeSettings.dataFontSize` default corrected 11.5 → 12 to agree with
  `SettingsStore.Defaults.dataFontSize` and PRD §3.1 ("12px mono data").
- New `UI/AppearanceBridge.swift` mirrors SET-2 (accent, UI text size, row density, data font +
  size) from `SettingsStore` into `ThemeSettings` at launch and on every change; started from
  `AppDelegate.applicationDidFinishLaunching`. T26 needs no extra wiring for those five items.
- `Theme.color(for: ConnectionColorTag)` added so views never call `Color(kalakiHex:)` directly.
