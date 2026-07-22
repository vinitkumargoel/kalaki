# T30 — States, interaction & safety audit (whole app)

Wave: 3 · Status: DONE · Owner: T30-integrator (closed out; dimensions 1/4/5/6/7/8 + CTX/KEY merged)
PRD: STATE-1..10 (all), CTX-1..9 (all), KEY (all), CONN-8, NFR-2
Owns: fixes may touch any file (waves are merged; coordinate is over)

## Goal

Adversarial pass over the assembled app. You are not building features — you are hunting every dead control, missing state, silent failure, and safety gap, then fixing them. Work from checklists; record each finding → fix in the completion note.

## Method

1. **STATE matrix**: build the full trigger table from PRD STATE-1..10 (every empty/loading/error/success/warning surface × every screen). Physically trigger each one (docker stop/start, `--auth` wrong creds, unroutable IP, `mongosh` mutations mid-flight, 0-doc collections, 10M-doc collection, permission-restricted user, broken import files, Keychain deny). Any state that is missing, unstyled (raw error text, default alert), red-instead-of-burnt-orange, or unreachable is a defect.
2. **CTX sweep**: open every context menu in every location (CTX-1..9); click every item on live data. Items must act correctly, or be disabled with a truthful tooltip. No menu may be missing items its PRD list requires.
3. **KEY sweep**: every shortcut in the PRD KEY table, in every relevant focus context; hints shown in UI must match actual bindings (spot-test each rendered KeyHint).
4. **Read-only sweep** (CONN-8): flip a profile to RO; walk EVERY mutating surface (toolbar, menus, context menus, sheets, palette, inline edit, drag interactions) — all disabled with tooltip AND service-layer throw verified for at least one path per feature.
5. **Destructive sweep** (STATE-4): every destructive action fires the right dialog variant (plain / count / type-to-confirm / prodWeight with delay); Cancel always safe; confirm labels name the object (`Drop "orders"`, `Delete 3 Documents`).
6. **Toast/banner audit** (STATE-5/6): every async success/warning/error lands in exactly one surface (no double-reporting, no silent paths). Grep for error paths that only log.
7. **Accessibility pass** (NFR-2): keyboard-only full session (connect → query → edit → drop); VoiceOver labels on all icon-only buttons; Reduce Motion honored (toasts/flash effects).
8. **Copy pass**: sentence case, no placeholder strings, no "TODO"/"coming soon" anywhere (`grep -ri "todo\|coming soon\|placeholder\|lorem" Sources/` must be clean of user-facing hits).

## Acceptance

- Completion note contains the full matrix with ✓ per cell and a findings→fixes list. Zero dead controls remain. A hostile 15-minute session (unplugged network, prod-flagged RO profile, garbage input in every editor) produces only designed states — no crashes, no raw NSAlert, no red non-destructive errors, no console-only failures.

## Completion note — T30 dimension 7/8 (accessibility, copy, design fidelity · NFR-2, NFR-5, PRD §3.1)

Shipped: keyboard reachability for the three mouse-only surfaces (database-overview table ↑/↓/↩,
schema outline ↑/↓/←/→, JSON block list ↑/↓/space); `Theme.motion(_:reduced:)` plus the five
unguarded animations now honour Reduce Motion; `.isButton`/`.isSelected` traits on every
tap-driven row; decorative icons hidden from VoiceOver; truthful `.help()` on the previously
silent disabled buttons (save-pipeline, save-query, create-view, create-index, shared workspace
sheet frame); British/American copy split normalised (Favourite→Favorite, Colour→Color,
analysing/analysed→analyzing/analyzed, organise/summarise→organize/summarize); "Create view"
title-cased to match its menu twin; grouped-count sample text in Appearance switched to the
design's comma separators. All 43 PRD §3.1 colour tokens verified byte-exact against the table.
Registration: `AccessibilitySelfTests.cases` (area `a11y`, 6 cases) — wired into `Registry.selfTests`.

## Completion note — T30 dimension 4/5 (safety: read-only enforcement + destructive flows · CONN-8, STATE-4)

Swept every mutating surface with a read-only profile (toolbar, menu bar, all context menus,
sheets, palette, inline cell edit, drag interactions) and every destructive dialog variant against
the live servers, including the `reader`/`reader-pw` server user on `:27021`.
Four fixes: (1) `MongoSession.aggregate`/`explainAggregate` now refuse a `$out`/`$merge` pipeline on
a read-only profile — previously only the appended `$limit` stopped the write, and the command still
travelled to the server; (2) sidebar **Drop Collection…** now applies the same >10k type-to-confirm
gate the overview table applies to the same object, counting live when the sidebar cache cannot
answer; (3) `ConfirmHost` presents on `isPresented` with a per-request `.id`, so resolving a dialog
with another queued behind it can no longer silently cancel the unseen one or carry its typed text /
served PROD beat over; (4) `⌫ Delete Selection…` is handed back to the field editor when the key
window is editing text, so Backspace in the query bar can never raise a delete-documents dialog.
Registration: extends `MongoSelfTests` `read-only-blocks-every-mutation` (22 guarded methods) and
adds `shell-confirm-prod-type-to-confirm` to `AppShellSnapshots`; new
`Tests/KalakiKitTests/SafetyAuditTests.swift` (9 tests, live).
Not fixed (reported): destructive confirm labels read "Drop Collection"/"Drop Database" rather than
naming the object — the object is named in the title, message and type-to-confirm field, and
changing it would desync five sibling snapshot fixtures.

## Completion note — T30 dimension 1/6 (states matrix + toast/banner single-surface audit · STATE-1..10)

Built the STATE-1..10 × screen matrix from the 378 rendered snapshots and drove the gaps against
the live servers (`playground.empty_collection`, deep `skip` on 1.2 M `shop.orders`, and a
throwaway `mongod` this suite forks and SIGKILLs so the shared 27017–27021 servers stay up).
Seven findings, all fixed: (1) `DocumentsModel.installPreviewState` never updated `spec`, so every
zero-row snapshot rendered the empty-collection state — STATE-1 "query returned 0 / Clear filter"
had no picture at all; (2) the empty-collection and past-last-page states had no snapshot and no
live case; (3) STATE-1 "no saved queries" was missing entirely (the Saved section just vanished);
(4) the sidebar's zero-databases and zero-collections rows had no CTA; (5) Settings › Connections
auto-reconnect toggle + stepper were dead — `mongoTarget` hard-coded 5 attempts, so STATE-6 ignored
the preference; (6) STATE-8's "long ops (>10 s) get a cancel affordance" did not exist — the status
bar spun with no way out; (7) cancelling shell/overview work raised a bogus error toast
(`CancellationError` fell into the generic catch). Also removed the duplicate error toast that
shadowed the validation-save and index-mutation banners (STATE-5 single surface), and stopped the
`mongosh` self-test helper folding Node's stderr warning into its stdout comparison, which was
failing four document-crud cases under `swift test` only.
Registration: `StateAuditSelfTests.cases` (area `states`, 4 live cases) — wired into
`Registry.selfTests`. New snapshots: `documents-empty-collection`,
`documents-empty-collection-read-only`, `documents-past-last-page`,
`workspace-sidebar-no-databases`, `workspace-statusbar-long-running`.

## Completion note — dimension: context menus + shortcuts (CTX-1…9, KEY)

Swept every context menu and every KEY binding against the live dev server. Fixes:
1. **⌫ fired while typing.** `.deleteSelection` was a modifier-free *menu* key equivalent; AppKit
   matches those in `NSMenu.performKeyEquivalent(with:)` before the first responder, so Backspace
   in the filter editor raised the delete-documents dialog. Now `menuBound: false`, with real
   `.onKeyPress(.delete)` handlers on the table, JSON and tree views.
2. **Cross-window shortcut theft.** `AppActions` claims are app-wide; a background connection
   manager or second workspace window kept ⌘F/⌘↩/⌘E. `AppActionModifier` now also requires
   `controlActiveState != .inactive`.
3. **Help ▸ Keyboard Shortcuts opened the component gallery.** It now opens Settings ▸ Shortcuts
   (SET-7), and `present(pane:)` re-seeds the pane on an already-open window.
4. Disabled-without-tooltip items: table header sort items, Close Others / Close Tabs to the
   Right, Clear Filter, Kill Operation… (also given `role: .destructive`, as was Drop Index…).
5. CTX-1…CTX-4 rebuilt on a `SidebarMenuItem` descriptor (`SidebarMenus`), so the live menu, the
   snapshots and the self-tests all read the same list — a menu can no longer lose a PRD item
   silently, and every disabled item is forced to carry its reason.

Registration symbols: `InteractionAuditSelfTests.cases` (area `interaction`, 16 cases) and
`ContextMenuSnapshots.cases` (8 new PNGs: `ctx-connection-menu`, `-read-only`, `ctx-database-menu`,
`-read-only`, `ctx-collection-menu`, `-read-only`, `ctx-view-menu`, `ctx-tab-menu`) — both wired
into `Registry`. Unit tests: `Tests/KalakiKitTests/ShortcutAuditTests.swift`.

## Completion note — T30 close-out (audit integrator)

Took the eight auditor dimensions' open findings, fixed them, and re-ran the whole gate.
Nothing is left open that a fix would not have made riskier than the defect.

**Findings → fixes**

1. **Destructive confirm buttons did not name their object (STATE-4, step 5).** Every drop path
   rendered a generic `Drop Collection` / `Drop Database` / `Drop View` / `Drop Index`; the object
   was only in the title, message and type-to-confirm field. New
   `ConfirmRequest.dropLabel(_:)` / `truncatedObjectName(_:limit:)` (22-char middle-ellipsis cap,
   sized so the button still clears `Cancel` and the PROD countdown on the 520 pt dialog) now back
   `WorkspaceModel.dropDatabase`/`dropCollection`, `DatabaseOverviewModel.drop` and
   `IndexesModel.requestDrop` → `Drop "orders"`. The same pass gave the other destructive labels
   their object: `Delete 1,248,003 Documents` (both Delete-All-Documents paths),
   `Kill 141142`, `Remove "acme-prod"`. The five sibling-owned snapshot fixtures that the previous
   auditor could not touch mid-run (WorkspaceSnapshots, OverviewSnapshots, IndexesSnapshots,
   MonitoringSnapshots, ConnectionManagerSnapshots) were updated in the same commit, so the
   rendered PNGs and the shipping copy agree again.
2. **`BulkDeleteModel` dropped the strongest gate exactly when it mattered.** `typeToConfirm`
   returned `nil` for an unknown count, so a delete-everything on a collection too big to count
   in 5 s fell back to a plain confirm. An uncountable match set is now treated as the dangerous
   case and demands the typed collection name.
3. **The workspace sidebar tree was the one list a keyboard could not walk (NFR-2).** Added
   `WorkspaceSidebarModel.visibleRows(profiles:)` — the tree flattened to exactly the rows the
   view draws — plus `move(_:profiles:)` for ↑/↓/←/→ (→ opens a closed node or steps into the
   first child, ← closes it or steps out to the parent, ↑/↓ clamp rather than wrap), wired into
   `WorkspaceSidebarView` with `.focusable()` / `.onMoveCommand` / `.onKeyPress(.return)` and an
   accessibility label and hint on the tree.
4. **Swift 6 concurrency warning in `WorkspaceSidebarModel` (NFR: warning-clean build).** The
   `settings: SettingsStore = .shared` default argument referenced a main-actor static from a
   nonisolated context. The default is gone; a two-argument convenience initialiser supplies
   `.shared` from a main-actor body. `swift build` is now warning-free from a clean module.
5. **Locale-dependent counts in shipped copy.** `Int.formatted()` follows the machine locale, so
   the past-last-page empty state read `document 9,00,000` on this `en_IN` host and the JSON
   truncation notice was likewise wrong. Both now use the locale-independent `GroupedCount`.
6. **`SMOKE FAIL:` did not say which step failed.** With the server down it printed a bare driver
   string. The failing step's name is now prefixed to the reason.
7. **Left deliberately: the literal `Color(red:green:blue:)` in `SnapshotRunner.swift`
   (HarnessSelfCheckView).** It is the snapshot harness's canary — it has to be a non-token,
   high-chroma image so a successful render is distinguishable from a blank canvas by pixel
   statistics, and it never ships in the UI. Replacing it with a token would defeat the check.
8. **Left deliberately: STATE-3 permission-denied copy quotes the server** (`not authorized on
   shop to execute command find`) rather than naming the required role. Inventing a role would
   need an inference table the driver does not expose; the server's own words are truthful.

**Hostile pass** (real, this session). Servers stopped with `Scripts/mongo-up.sh down` and brought
back: the app still boots and renders (`SMOKE STEP OK harness/window-visible`), the full snapshot
render still wrote 378/378 with nothing listening, and every server-dependent self-test failed with
classified STATE-3 copy (`Server unreachable. Connection refused — nothing is listening on that
host and port.`) — no crash, no raw NSAlert, no console-only failure. Ten garbage filters
(unbalanced braces, bare `null`, an array, NUL bytes, 200-deep nesting, `$where` with an infinite
loop) plus negative limit / non-numeric skip / unparseable sort each landed in a designed state;
the semantically-hostile-but-parseable filters reached the server and came back as classified
errors with non-empty headlines. A read-only PROD profile was refused at all four service entry
points tried, and 60 rounds of rapid tab open/close left no orphan tabs and no dangling active tab.
That session is kept as `Tests/KalakiKitTests/HostilePassTests.swift` (3 live tests).

**Registration**: `AccessibilitySelfTests.cases` grows `a11y/sidebar-tree-is-keyboard-navigable`
(live, area already wired into `Registry.selfTests` — no registry change needed). New unit tests:
`HostilePassTests` (3) and three `ConfirmRequest.dropLabel` / unknown-count-gate cases in
`SafetyAuditTests.swift`.

**Gate** (all re-run after the last edit, on the live servers):
`swift build` — clean module rebuild, 0 warnings · `swift test` — 848 tests, 1 skipped, 0 failures ·
`swift run Kalaki --selftest all` — 376 passed, 0 failed · `swift run Kalaki --snapshot` — 378
written, 0 failed · `KALAKI_SMOKE=1 swift run Kalaki` — SMOKE OK.
