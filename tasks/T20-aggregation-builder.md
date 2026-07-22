# T20 — Aggregation pipeline builder

Wave: 2 · Status: DONE · Owner: T20
Depends on: T14 (results host, BSONEditor), T16 (views) · Parallel with: T21–T27
PRD: AGG-1..5, STATE-2/3/9, design language (no dedicated mock — follow #1a density/tokens)
Owns: `Sources/Kalaki/Features/Aggregation/`

## Build

- Registers `TabKind.aggregation`; opened from CTX-3 / palette / Collection menu.
- **Stage list** (AGG-1): vertical stages; each card: enable checkbox, drag handle (reorder), stage-operator label, mono BSONEditor body, per-stage parse error inline (burnt orange), delete stage. "＋ Add Stage" → searchable operator picker ($match, $group, $sort, $project, $lookup, $unwind, $limit, $skip, $addFields, $count, $facet, $bucket, $sortByCount, $sample, $out, $merge, + free-text any operator) seeding a sensible template body per operator.
- **Per-stage preview** (AGG-2): under each enabled stage, collapsed-by-default preview strip: N sample docs (SET default 10) after running the pipeline **up to that stage** (`$limit` sample wrapper), debounced 600 ms after edits, spinner inline, errors inline; global "Live preview" toggle for heavy pipelines.
- **Raw mode** (AGG-3): toggle swaps to a single BSONEditor containing the full pipeline array; round-trips with stage mode (parse → stages; unparseable → stay in raw with error).
- **Run** (AGG-4): full pipeline through `session.aggregate` with pagination wrapper; results render via the standard Documents view stack (Table/JSON/Tree switcher, same header row, ⌘1–3) in the lower split; execution time; cancel; result-area errors per STATE-3.
- **Persistence & actions** (AGG-5): save named pipelines (HistoryStore-adjacent store, per namespace); load menu; Copy as mongosh; **Create View…** (name prompt → `create` with viewOn+pipeline → appears in sidebar with VIEW badge); `$out`/`$merge` detected → warning dialog before run ("writes to <target>", destructive-styled confirm) and blocked on read-only profiles.
- Unsaved-changes guard on tab close when edited since last save/run (STATE-9).

## Acceptance

- Build the design's implied pipeline live: `$match {status:"pending"}` → `$group` by customer with `$sum` → `$sort` — previews correct at each stage against seed data (cross-check mongosh). Reorder changes results correctly. Raw⇄stage round-trip preserves content. Created view queryable in Documents. $out warning fires; RO profile blocks it.

## Completion note (T20)

Built in `Sources/KalakiKit/Features/Aggregation/` (11 files). Stage cards with drag reorder,
enable checkbox, inline burnt-orange parse errors with a caret jump, a 22-operator searchable
picker with free-text fallback; collapsed-by-default per-stage previews (600 ms debounce, sample
1–50, default 10) that run the prefix pipeline live; raw ⇄ stage round trip that keeps each
stage's verbatim text *and* its id; run/cancel/paging/explain into the shared Table/JSON/Tree
stack; saved pipelines + per-namespace working drafts; Copy as mongosh; Create View…; `$out`/
`$merge` destructive confirmation, "write stage must be last" guard and read-only block.

Verified live against `mongodb://127.0.0.1:27017`: 19/19 self-tests, 35/35 XCTest cases, 34
snapshots. The acceptance pipeline (`$match {status:"pending"}` → `$group` by `customer.email`
with `$sum` → `$sort`) is cross-checked against a hand-issued aggregate and against mongosh
(top group `ava.silva6190@example.com`, total `5947.79`, 4 orders); the seeded `daily_revenue`
view loads its own stages and reproduces its own output.

Not wired by me (integrator-owned): `Registry.selfTests/snapshots/smokeSteps` and
`KalakiModules.installAll()` — symbols listed in the report. `$out`/`$merge` and `create` go
through `AggregationCommandRunner` because `MongoSession.aggregate` always appends a page window
(MongoDB rejects any stage after `$out`) and `CreateCollectionOptions` has no `viewOn`/`pipeline`;
both should collapse into `MongoSession` once T03 exposes them. Also found: `MongoSession`'s find
command always sets `singleBatch: true`, which the server rejects on a **view** whenever
`limit > 1` — every Documents tab opened on a view currently fails. Reported as a handoff.

## Integrator note (wave "Advanced")

Registered `AggregationSelfTests/Snapshots/SmokeSteps.cases` in `Support/Registry.swift` and
`AggregationModule.install()` in `KalakiModules.installAll()`.
Deleted `AggregationCommandRunner.swift`: `MongoSession` now exposes `runWritePipeline(db:coll:pipeline:destination:)`
and `createView(db:name:viewOn:pipeline:)`, so AGG-5 goes through the pooled session and its
read-only enforcement instead of a short-lived cluster.
AGG-2's sample size is now a real setting (`SettingsStore.aggregationPreviewSampleSize`, default 10,
Settings ▸ Query), read at tab init and written back on change.
STATE-9 is closed: `TabActionHub.registerCloseGuard(for:guard:)` is the new seam and
`WorkspaceModel.closeTab(id:)` presents `ConfirmCenter.unsavedChanges` on the tab's own close button.
