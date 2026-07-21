# T26 — Settings window (comprehensive)

Wave: 2 · Status: TODO · Owner: — (can start right after Wave 0)
Depends on: T01, T02 · Parallel with: everything
PRD: SET-1..9, STATE-4, KEY (⌘,)
Design: design language — macOS Settings window, light, tokens throughout
Owns: `Sources/Mango/Features/Settings/`

## Build

- SwiftUI `Settings` scene (⌘, from the app menu), tabbed toolbar style, one pane per PRD section — every control bound live to `SettingsStore` (no Apply buttons; changes take effect immediately in open windows — verify each consumer observes):
- **General** (SET-1): default limit picker, default sort, restore-workspace toggle, double-click action, confirm-quit-with-connections toggle.
- **Appearance** (SET-2): accent swatch row (Evergreen default + 5 alternates generated as full token sets — selection re-tints the whole app live), UI text size S/M/L, data font popup (SF Mono/Menlo + monospaced installed fonts), data size stepper 11–14, row density segmented (compact/default/relaxed) — density and fonts must visibly change T15's grid live.
- **Query** (SET-3): default maxTimeMS, autocomplete toggle, history retention picker (with "Clear history now…" destructive-confirm button), count strategy radio.
- **Data display** (SET-4): date format (ISO UTC/local/relative with live example line), number precision, ObjectId display, extended JSON flavor, binary display, cell preview cap, tree auto-expand depth — each with a live mono example under the control.
- **Connections** (SET-5): default timeouts, default read preference, auto-reconnect + max retries, "Forget all Keychain secrets…" (ConfirmCenter destructive, then toast), Import/Export buttons (reuse T11 flows).
- **Privacy** (SET-6): static local-only statement, crash-reports opt-in toggle (default off; if no crash reporter is integrated, the toggle gates a stub hook — say so in a caption honestly: "takes effect in a future update" is NOT allowed; instead only show the toggle once a minimal crash-log-to-file handler exists — implement `NSSetUncaughtExceptionHandler` + signal handler writing to Logs folder, gated by this toggle).
- **Shortcuts** (SET-7): grouped scrollable reference generated from the single KEY source of truth (T01's registry — do not hand-copy strings).
- **Advanced** (SET-8): log level popup (swift-log level for the MongoKitten logger), Open Logs Folder button, Reset All Settings (destructive confirm → `resetAll()` → toast).
- **About** (SET-9): app icon, version/build, MongoKitten version (read from Package.resolved at build time or a constant updated by CI note), repo link, acknowledgements list.

## Acceptance

- Every single control demonstrably changes live behavior (spot-check: density → grid rows change without restart; date format → table dates re-render; accent → buttons/badges/selection re-tint; maxTimeMS → slow query errors accordingly; forget-secrets → next connect prompts for password). Settings survive relaunch. Reset restores exact PRD defaults.
