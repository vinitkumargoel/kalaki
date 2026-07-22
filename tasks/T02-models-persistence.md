# T02 — Models, persistence, Keychain, URI bridge, settings store

Wave: 0 · Status: DONE · Owner: T02
Depends on: nothing · Parallel with: T01, T03
PRD: CONN-1, CONN-6, CONN-9, QRY-6 (stores), IMPEX-4/5, SET-* (store only), NFR-4
Owns: `Sources/Kalaki/Models/`

## Goal

All non-server state: connection profiles + secure secrets, the URI⇄form bridge, query history / saved queries persistence, and the settings store.

## Build

1. **`ConnectionProfile`** (CONN-1): Codable struct, `id: UUID`. Fields: name, environment enum (`none/dev/staging/prod`), colorTag (enum of the 6 design row-bar colors), group: String?, isFavorite, isReadOnly, uri components via `MongoURI` (store the redacted string + srv flag), authMethod enum (`none/scramUserPass/x509/ldap/kerberos/awsIAM`), authDatabase, mechanism enum, TLS config (enabled, caPath, certPath, keyPath, allowInvalid), SSH config (enabled, host, port, user, auth: password|keyPath), advanced (replicaSet, readPreference enum, defaultDatabase, connectTimeoutMS, socketTimeoutMS, appName, extraOptions [String:String]), lastUsedAt: Date?.
2. **`MongoURI`** per README contract: hand-rolled parser/builder for `mongodb://` and `mongodb+srv://` — userinfo (percent-decoding), **multi-host comma lists with ports**, path database, ordered query options. `string` rebuilds losslessly; `redactedString` masks the password as `••••••••`. Throws positioned parse errors for inline display (QRY-3 style). Validate behavior against `MongoCore.ConnectionSettings` in unit checks. This type is the engine of the 2d string⇄form sync — round-trip fidelity is the acceptance bar.
3. **`KeychainVault`**: SecItem-backed generic passwords, service `"app.kalaki.secrets"`, account `"<profileID>.<field>"` (password, sshPassword, keyPassphrase). Set/get/delete + `deleteAll`. Errors surfaced, never fatal.
4. **`ProfilesStore`** per contract: JSON at `~/Library/Application Support/Kalaki/connections.json`, atomic writes, `@Published` list, ordered; upsert/remove (removing also purges Keychain secrets, CONN-6); groups derived from profiles + explicit group list for empty groups; touch(lastUsedAt:). **Import/export** (IMPEX-4/5): Kalaki JSON format `{version, profiles:[…]}` with secrets stripped; import merges by id (new UUID on collision), returns count; best-effort Compass favorites import (map name/uri/color; unknown fields skipped, report skipped count).
5. **`HistoryStore`**: per-collection query history entries (filter+options text, ts, durationMS, resultCount) capped by Settings retention; saved queries (id, name, collection namespace or global, spec). JSON persistence, `@Published`.
6. **`SettingsStore`** per contract: one `@Published` property per PRD SET-1…SET-8 setting with the PRD defaults, UserDefaults-backed (write-through, read-at-init), plus `resetAll()`. No UI here (T26 builds the window).
7. **Unit tests** (`Tests/KalakiTests/`): MongoURI round-trips (srv, multi-host, options order, percent-encoded passwords, bad input positions), profile codable stability, Compass import mapping, history cap behavior. Add a `.testTarget` to Package.swift.

## Wire-up checklist

- Profiles survive relaunch; corrupt JSON on disk → backed up aside + empty store + sticky error toast (never crash, STATE-3).
- Keychain denial (user clicks Deny) degrades to session-only secret with a warning toast.

## Acceptance

- `swift test` green with the suite above. Store files appear under Application Support with correct contents; export file contains no secret material (grep-verified in a test).

## Completion note (T02)

Shipped in `Sources/KalakiKit/Models/`: `ConnectionProfile` (+ environment / colour-tag / auth /
TLS / SSH / advanced types), round-trippable `MongoURI` with ordered options and positioned parse
errors, `KeychainVault` (real `SecItem`), `SecretsStore` (Keychain with a session-only fallback when
the user denies access), `ProfilesStore` (atomic JSON, corrupt-file quarantine, groups, Kalaki +
Compass import/export), `HistoryStore` (history, retention, saved queries), `SettingsStore`
(every SET-1…SET-8 item, UserDefaults-backed, `resetAll()`), plus `ModelsSelfTests`,
`ModelsSnapshots`, `ModelsSmokeSteps`.
PRD IDs: CONN-1, CONN-6, CONN-9, QRY-6, IMPEX-4, IMPEX-5, SET-1…SET-8 (store only), NFR-4.
Verified: `swift build` clean · 59 tests green (`ModelsTests.swift`) · 9 live self-tests green
against `mongodb://127.0.0.1:27017`, `…:27018-20/?replicaSet=rs0` and the auth server · 7 snapshots
written to `.artifacts/snapshots/models-*.png`.
Integrator: add `+ ModelsSelfTests.cases`, `+ ModelsSnapshots.cases`, `+ ModelsSmokeSteps.cases`
to `Support/Registry.swift` — until then `swift run Kalaki --selftest models` reports no matching
area (the same cases run in-process via `ModelsSelfTestSuiteTests`).
Handoffs: `MongoURI.options` is an order-preserving `OrderedOptions` (dictionary subscript, same
call sites) rather than `[String: String]`; T26/integrator should mirror
`SettingsStore.accentColor / rowDensity / uiTextSize` into `ThemeSettings` (raw values match
`AccentOption` / `RowDensity` / `UITextSize` 1:1); `ProfilesStore.lastError` /
`HistoryStore.lastError` / `SecretsStore.lastWarning` are published for the UI to surface as
STATE-3 toasts (Models deliberately does not import `ToastCenter`).

### Wave-0 integration note (integrator)

- `ModelsSelfTests/Snapshots/SmokeSteps.cases` wired into `Support/Registry.swift`
  (`--selftest models` = 9 cases, 7 model snapshots).
- SET-2 → `Theme` bridging shipped as `UI/AppearanceBridge.swift`; `HistoryStore.applyRetention()`
  is now called at launch as well as from Settings.
- `tasks/README.md` §Shared contracts updated: `MongoURI.options` is documented as `OrderedOptions`,
  matching the implementation and CONN-4's order-preservation requirement.
