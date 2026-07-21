# T02 — Models, persistence, Keychain, URI bridge, settings store

Wave: 0 · Status: TODO · Owner: —
Depends on: nothing · Parallel with: T01, T03
PRD: CONN-1, CONN-6, CONN-9, QRY-6 (stores), IMPEX-4/5, SET-* (store only), NFR-4
Owns: `Sources/Mango/Models/`

## Goal

All non-server state: connection profiles + secure secrets, the URI⇄form bridge, query history / saved queries persistence, and the settings store.

## Build

1. **`ConnectionProfile`** (CONN-1): Codable struct, `id: UUID`. Fields: name, environment enum (`none/dev/staging/prod`), colorTag (enum of the 6 design row-bar colors), group: String?, isFavorite, isReadOnly, uri components via `MongoURI` (store the redacted string + srv flag), authMethod enum (`none/scramUserPass/x509/ldap/kerberos/awsIAM`), authDatabase, mechanism enum, TLS config (enabled, caPath, certPath, keyPath, allowInvalid), SSH config (enabled, host, port, user, auth: password|keyPath), advanced (replicaSet, readPreference enum, defaultDatabase, connectTimeoutMS, socketTimeoutMS, appName, extraOptions [String:String]), lastUsedAt: Date?.
2. **`MongoURI`** per README contract: hand-rolled parser/builder for `mongodb://` and `mongodb+srv://` — userinfo (percent-decoding), **multi-host comma lists with ports**, path database, ordered query options. `string` rebuilds losslessly; `redactedString` masks the password as `••••••••`. Throws positioned parse errors for inline display (QRY-3 style). Validate behavior against `MongoCore.ConnectionSettings` in unit checks. This type is the engine of the 2d string⇄form sync — round-trip fidelity is the acceptance bar.
3. **`KeychainVault`**: SecItem-backed generic passwords, service `"app.mango.secrets"`, account `"<profileID>.<field>"` (password, sshPassword, keyPassphrase). Set/get/delete + `deleteAll`. Errors surfaced, never fatal.
4. **`ProfilesStore`** per contract: JSON at `~/Library/Application Support/Mango/connections.json`, atomic writes, `@Published` list, ordered; upsert/remove (removing also purges Keychain secrets, CONN-6); groups derived from profiles + explicit group list for empty groups; touch(lastUsedAt:). **Import/export** (IMPEX-4/5): Mango JSON format `{version, profiles:[…]}` with secrets stripped; import merges by id (new UUID on collision), returns count; best-effort Compass favorites import (map name/uri/color; unknown fields skipped, report skipped count).
5. **`HistoryStore`**: per-collection query history entries (filter+options text, ts, durationMS, resultCount) capped by Settings retention; saved queries (id, name, collection namespace or global, spec). JSON persistence, `@Published`.
6. **`SettingsStore`** per contract: one `@Published` property per PRD SET-1…SET-8 setting with the PRD defaults, UserDefaults-backed (write-through, read-at-init), plus `resetAll()`. No UI here (T26 builds the window).
7. **Unit tests** (`Tests/MangoTests/`): MongoURI round-trips (srv, multi-host, options order, percent-encoded passwords, bad input positions), profile codable stability, Compass import mapping, history cap behavior. Add a `.testTarget` to Package.swift.

## Wire-up checklist

- Profiles survive relaunch; corrupt JSON on disk → backed up aside + empty store + sticky error toast (never crash, STATE-3).
- Keychain denial (user clicks Deny) degrades to session-only secret with a warning toast.

## Acceptance

- `swift test` green with the suite above. Store files appear under Application Support with correct contents; export file contains no secret material (grep-verified in a test).
