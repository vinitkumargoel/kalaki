# T30 — States, interaction & safety audit (whole app)

Wave: 3 · Status: TODO · Owner: — · **Serial: run after all Wave 1–2 tasks are DONE**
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
