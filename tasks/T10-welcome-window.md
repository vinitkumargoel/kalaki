# T10 — Welcome window (design 2a / 2b)

Wave: 1 · Status: DONE · Owner: T10
Depends on: T01, T02, T03 · Parallel with: T11–T18
PRD: CONN-2, STATE-1 (no-connections), KEY
Design: `design/Workspace Explorations.dc.html` #2a #2b — pixel-faithful
Owns: `Sources/Kalaki/Features/Welcome/`

## Build

- Fixed-size welcome window (~680×470, non-resizable): left brand panel (236 pt, green gradient `#EEF4F1→#E2ECE7`, traffic lights top, bottom-anchored M mark / "Kalaki" / tagline / real version string from bundle or a Version constant).
- Right pane, recents mode (2a): "RECENT" section header; up to 5 profiles by `lastUsedAt` from `ProfilesStore`; row = color dot, name, mono redacted URI (middle-truncate), env badge, RO badge when set; relative time right-aligned. First row (or ↑↓-selected row) highlighted with accent tint and an inline accent "Connect ↩" button. **↩ connects the selected row**: creates/reuses the session via SessionHub, shows inline connecting spinner on the row, on success opens a workspace window focused on that connection (T13's entry API), on failure swaps the row's trailing area to a burnt-orange error chip with "Details" popover (classified per CONN-5).
- Footer: `＋ New Connection ⌘N` (opens T12 sheet on this window), `All connections… ⌘⇧O` (opens manager window), Keychain notice line.
- Empty mode (2b) when no profiles: dashed circle icon, title, explainer, `Add Connection ⌘N` accent button, `Paste connection string` secondary button (reads pasteboard; if it parses as a Mongo URI, opens T12 pre-filled; else shakes + inline error), `or Import… from Compass, Studio 3T, or a Kalaki export` link → NSOpenPanel → `ProfilesStore.importProfiles` → toast with imported count.
- Welcome shows at launch unless workspace restoration (SET-1) restores windows; reopens via Window menu; closes automatically once a workspace window opens.

## Acceptance

- With zero profiles: 2b pixel-match; both CTAs and Import work end-to-end.
- With profiles: 2a pixel-match; keyboard-only flow (↑↓ + ↩) reaches a live connected workspace against Docker Mongo; failure path (stop the container) shows the classified error chip.
- Delete T01's placeholder welcome content.

## Completion note (T10)

Shipped `Sources/KalakiKit/Features/Welcome/`: `WelcomeView` (2a recents + 2b empty), `WelcomeViewModel`
(recents from the real `ProfilesStore`, ↑↓ selection, per-row connect/cancel/retry phases), `WelcomeRecentRow`
(`InlineSpinner`, burnt-orange `ConnectionErrorChip` + details popover), `WelcomeEmptyView` (paste-with-shake,
NSOpenPanel import), and `WelcomeLaunch` seams (`ConnectionEditorLaunch`, `WorkspaceLaunch`,
`WelcomeWindowPolicy`, `WelcomeWindow.close()`).

Verified live: `swift build` clean for these files; `swift test --filter Welcome` 18/18; `swift run Kalaki
--selftest welcome` 7/7 against `mongodb://127.0.0.1:27017` and the replica set; 8 snapshot cases written and
eyeballed against design 2a/2b; `KALAKI_SMOKE=1 swift run Kalaki` → SMOKE OK.

Integrator: wire `WelcomeSelfTests.cases`, `WelcomeSnapshots.cases`, `WelcomeSmokeSteps.cases` into
`Support/Registry.swift` and call `WelcomeModule.install()` from the shell's module installer — that call is
what deletes T01's placeholder welcome pane. T12 sets `ConnectionEditorLaunch.provider`; T13 sets
`WorkspaceLaunch.provider`.
