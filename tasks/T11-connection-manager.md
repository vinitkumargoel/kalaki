# T11 — Connection manager window (design 2c)

Wave: 1 · Status: TODO · Owner: —
Depends on: T01, T02, T03 · Parallel with: T10, T12–T18
PRD: CONN-3, CONN-9, IMPEX-4/5, CTX-8, STATE-1/4
Design: #2c — pixel-faithful
Owns: `Sources/Mango/Features/Connections/Manager/`

## Build

- Window (~880×580, resizable with sensible min): toolbar row — traffic lights, "Connections" title, live search field (⌘F focuses; filters name/URI/group as you type), accent `＋ New ⌘N` (opens T12 sheet).
- Left rail (176 pt): `All (n)`, `★ Favorites (n)`, GROUPS header + one row per group with counts, selection = accent tint; bottom `Import / Export…` opening a small menu (Import…, Export All…, Export Selected…) → NSOpen/SavePanel → ProfilesStore import/export; import result toast (count + skipped).
- Row list per design: 3 pt color bar (colorTag), star toggle (persists instantly), name, env badge, READ-ONLY badge, live `connected` dot+label when SessionHub has an open session, mono summary `redactedURI · replicaSet · authMethod` (only present parts), relative last-used right-aligned; hover/selection shows `Edit` + accent `Open ↩`. Double-click opens. ↑↓ + ↩ keyboard flow. Selected row + Delete key = remove flow.
- Open = same connect flow as T10 (reuse SessionHub entry API; spinner on row, classified error chip on failure).
- **CTX-8 context menu** (all functional): Open · Edit… · Duplicate (T02 duplicate, "name copy") · Favorite toggle · Move to Group ▸ (existing groups + New Group… prompt) · Export This Connection… · Remove… (ConfirmCenter destructive; prodWeight when profile env is prod; removes Keychain secrets per CONN-6).
- Footer bar: Keychain/export notice line per design.
- Empty states: no profiles (mini version of 2b with New CTA); search with zero hits ("No connections match 'x'" + Clear).

## Acceptance

- Pixel-match against #2c with 6 profiles across 2 groups. Search, rail filters, favorites, groups, duplicate, remove (with secret purge — verify in Keychain Access), import/export round-trip all work live. Connected indicator reflects a real open session and updates when it drops.
