# T12 — Connection edit sheet + test states (design 2d / 2e)

Wave: 1 · Status: DONE · Owner: T12
Depends on: T01, T02, T03 · Parallel with: T10, T11, T13–T18
PRD: CONN-4, CONN-5, CONN-6, STATE-3/9
Design: #2d (sheet, Authentication tab shown), #2e (all four test states) — pixel-faithful
Owns: `Sources/Kalaki/Features/Connections/Editor/`

## Build

- macOS sheet (~720 pt wide) presentable from Welcome, Manager, and Workspace (＋ New / Edit everywhere routes here). Header: "New Connection"/"Edit Connection", env color dot + env badge live-reflecting the General tab, right-aligned `⌘W to cancel` hint.
- **Connection string field** (mono, subtly syntax-tinted: username purple, password masked dots, option values umber): editable; parse on change through `MongoURI`; **two-way sync** with all form fields below (edit form → string rebuilds; edit string → form repopulates). Parse failure: field gets burnt-orange border + inline positioned message; form keeps last-good state; Save disabled. Caption per design: "CONNECTION STRING — stays in sync with the form below".
- **Tabs** (segmented underline style per design): General · Authentication · TLS/SSL · SSH Tunnel · Advanced — every field from CONN-4, right-aligned labels, 280 pt controls, grid per design. Auth tab matches #2d exactly (method popup, username, password + "Stored in the macOS Keychain" caption, auth database placeholder `admin`, mechanism radios). Method/TLS/SSH toggles show/hide their dependent fields. File pickers via NSOpenPanel storing bookmarks/paths. Fields not expressible in a URI (SSH, cert paths, name, env, color, group, RO) simply don't round-trip through the string — they live beside it.
- **Test Connection** row above the footer: exact #2e states — idle button → testing (spinner + live phase text from `session.test()` phases + Cancel) → success pill (`✓ MongoDB 8.0.4 · rs0 (3 members) · 42 ms` from real probe data) → failure panel (burnt orange, bold classified headline, secondary cause line, `Details ⌄` disclosure with raw error text, selectable/copyable). Testing uses current sheet values (not saved state).
- Footer: Cancel + accent `Save ⌘S` (enabled only when valid + dirty). Save: upsert profile via ProfilesStore, write password/passphrases to KeychainVault, dismiss, success toast. Attempting to close dirty (⌘W / Cancel / Esc) → `ConfirmCenter.unsavedChanges` (STATE-9).

## Acceptance

- Pixel-match #2d (Auth tab) and all four #2e states. String⇄form sync round-trips: srv URI with options, multi-host URI, percent-encoded password. Test states triggered for real: success (Docker up), auth failure (wrong password vs `mongo:8 --auth`), network (container stopped), timeout (unroutable IP e.g. 10.255.255.1), each with distinct copy. Saved profile appears everywhere instantly; password is in Keychain, not in connections.json (verify both).

## Completion note (T12)

Shipped in `Sources/KalakiKit/Features/Connections/Edit/` (8 files). The `MongoURI` *is* the storage —
every typed control is a computed property over its order-preserving option list — so the string ⇄ form
sync is byte-lossless for SRV, multi-host, percent-encoded-password and unknown-option URIs (11 fixtures,
asserted both ways). Passwords live only in the Keychain; `connections.json` never sees them.
Test Connection runs a real phased probe against all four ORCHESTRATION §5 servers and renders each CONN-5
outcome: success (replica set reports `rs0 (3 members)`), auth, timeout, DNS/refused and TLS, each with its
own copy. MongoKitten reports an unreachable host and a rejected TLS handshake identically, so the runner
re-labels the latter using its own phase-2 TCP result rather than guessing in the view layer.
Verified: `swift build` clean, `swift test --filter "ConnectionEdit|ConnectionForm|ConnectionStringSyntax|ConnectionTestCopy"`
= 31/31 pass, all 20 `connection-edit` self-tests PASS, 21 snapshots written to `.artifacts/snapshots/`.
Integrator: add `+ ConnectionEditSelfTests.cases` and `+ ConnectionEditSnapshots.cases` to `Support/Registry.swift`,
and attach `.connectionEditSheet()` to each window root (open via `ConnectionEditorPresenter.shared`).
