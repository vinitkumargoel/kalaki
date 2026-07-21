# T01 — App shell & design system

Wave: 0 · Status: TODO · Owner: —
Depends on: nothing · Parallel with: T02, T03
PRD: §3.1 tokens, SHELL-5 (menu skeleton), STATE-4, STATE-5, KEY, NFR-2/5
Owns: `Sources/Mango/App/`, `Sources/Mango/UI/`

## Goal

Replace the scaffold `main.swift` with the real app entry, and build the design system + app-wide interaction machinery every other task consumes: theme tokens, shared components, toast system, destructive-confirmation system, menu bar, window scaffolding.

## Build

1. **App entry** (`App/MangoApp.swift`, `AppDelegate.swift`): SwiftUI `@main` App. Windows: `Window("Welcome")`, `Window("Connections")`, `WindowGroup` for workspaces — all `.windowStyle(.hiddenTitleBar)` (traffic lights overlay content per design). Since we run as a SwiftPM executable: `NSApp.setActivationPolicy(.regular)` + activate on launch so the window and menu bar appear from `swift run`. Route: welcome shows at launch (T10 fills its content; until then a Theme-styled placeholder view is acceptable *in this task only* — T10 must delete it).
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

- `swift run Mango` opens a hidden-title-bar window with the menu bar and dock icon.
- Component Gallery demonstrates: all badges, buttons, dots, skeleton, empty state, error banner, 3 toast kinds, destructive confirm (plain / type-to-confirm / prodWeight), unsaved-changes dialog.
- Zero inline hex outside `Theme.swift`. Warning-clean build.
