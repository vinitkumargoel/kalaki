# T20 — Aggregation pipeline builder

Wave: 2 · Status: TODO · Owner: —
Depends on: T14 (results host, BSONEditor), T16 (views) · Parallel with: T21–T27
PRD: AGG-1..5, STATE-2/3/9, design language (no dedicated mock — follow #1a density/tokens)
Owns: `Sources/Mango/Features/Aggregation/`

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
