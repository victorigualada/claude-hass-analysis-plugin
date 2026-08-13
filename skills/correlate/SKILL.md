---
name: hass:correlate
description: Discover correlations between sensors of an area, several areas, or the whole house — computed with FDR correction and quality gates, adversarially verified, then labeled with the user's context. Use for "what's related to what" questions.
effort: high
argument-hint: "[area | entity list | --all] [--days 7] [--source auto|history|statistics]"
---

# Correlation Discovery

The flagship. Pipeline: **scope → fetch → quality gate → compute → provenance
→ verify → elicit context → report → offer actions.** Every number from a
script (HA-A2); every claim with effect + n + lag + confounders (HA-A4); no
verdict without the hidden-controller sweep (HA-A15).

## Step 1 — Scope

Preflight `cache/topology.json` per the freshness table in
`docs/data-contract.md` (missing / `partial: true` / `built` > 30d / named
area absent) — a stale map means the whole pipeline computes real numbers
about the wrong entities. Then resolve `$ARGUMENTS` against it. An area name
→ its analyzable entities (numeric +
binary, categorical excluded-and-said); `--all` → whole house, but warn about
pair-count explosion and prefer per-area passes over one giant matrix.
Confirm the resolved entity list with the user if ambiguous (wrong scope =
wasted fetch).

## Step 2 — Fetch

Spawn **`data-fetcher`**: window from `--days` (default 7), source auto
(≤ retention → history 5-min grid; longer → statistics hourly for numerics,
binaries clamped to retention — tell the user about the clamp). Dataset lands
in `data/<dataset_id>/`; you receive counts only. Only ONE MCP-touching agent
runs at a time (spurious failures otherwise).

**Verify on disk before proceeding** — never trust agent prose (HA-A16):

```bash
uv run ${CLAUDE_PLUGIN_ROOT}/scripts/validate_dataset.py \
  --dataset .claude/hass-analysis/data/<dataset_id> \
  --expect <the entity list you asked for>
```

Exit 0 or the fetch is not done. `missing_entities` ⇒ resume the SAME agent
(SendMessage) with the explicit missing list; `zero_rows` /
`row_count_mismatch` ⇒ refetch those entities; `off_contract_payload` ⇒ the
agent invented a shape, have it rewrite the files. Wait for the resumed agent
and re-validate inside this turn — never end a turn on "will continue once
the fetcher finishes".

## Step 3 — Quality gate (HA-A3)

Spawn **`data-quality-auditor`**. `gate.ok: false` ⇒ STOP: report blockers and
fetch advice; offer to refetch with the advised changes. Otherwise carry the
warnings forward as caveats.

## Step 4 — Compute + interpret

Spawn **`correlation-analyst`** with the dataset dir and gate exclusions. It
runs `correlate.py` and returns the interpreted top findings (≤10) with the
skip accounting.

## Step 5 — Provenance sweep (HA-A15)

Spawn **`provenance-scout`** on the entities of the top ≤5 candidate pairs.
It returns one provenance pack per entity (actor mix, HA controllers,
derived-entity detection, on-device logic, engines, vendor-schedule signals,
artifacts) plus the cross-pair flags. Instant consequences you apply before
verification:
- **DERIVED-candidate** pairs (same device, template-computed, feels-like
  patterns) drop out of the candidate list — note them once.
- **COMMON-CAUSE-AUTOMATION** pairs become "mechanical link via automation X"
  — a different, still-useful report line.

## Step 6 — Adversarial verification

Spawn **`hypothesis-verifier`** on the surviving candidates WITH their
provenance packs. Only findings it returns as CONFIRMED-ASSOCIATION or
CAUSALITY-CANDIDATE go forward; DERIVED and REJECTED ones are listed briefly
with the kill reason (rejections teach the user too).

## Step 7 — Context elicitation (the layer HA is missing)

Group surviving findings into patterns (pairs sharing entities + time band =
one pattern). For each pattern, present the full interpretive context —
friendly names, area, time-of-day distribution, weekday, direction, lag,
frequency — then ask with AskUserQuestion (you are in the main thread; agents
can't ask): 2–3 candidate interpretations you generate ("going-to-bed
routine", "night ventilation", ...) + Other. multiSelect when several patterns.

Persist each answer twice:
- a compound doc in `insights/` (schema from the `compound-docs` skill,
  category `routine` or fitting), and
- `cache/semantics.json`: append to `patterns[]`
  `{name, entities[], time_band, areas[], source_dataset}`.

Recognize before asking: if a pattern matches an existing `semantics.json`
entry (≥ half the entities + overlapping time band), NAME it instead of
re-asking. Elicitation is optional — on skip, store the finding with
`unlabeled: true` and move on.

The actor mix from the provenance packs feeds the elicitation framing:
"these transitions are 78% manual (you), evenings" invites a routine label;
"91% automation.night_mode" is not a habit to label but a mechanism to show.

## Step 8 — Report artifact

Spawn **`report-generator`** with: dataset id, verified findings + verdicts,
elicited labels, gate caveats. It builds/updates the session's report from
`templates/artifact-report.html` + `render_charts.py` snippets and publishes
it (stable file path ⇒ stable URL on updates).

## Step 9 — Action menu

For each labeled pattern, offer (AskUserQuestion, multiSelect):
1. **Automation** → hand off to `/hass:automate` with the insight.
2. **Routine sensor** → `/hass:automate --type helper` (materialize the label
   as a `binary_sensor` the rest of HA can use).
3. **Deviation alert** → `/hass:automate --type alert`.
4. **Fix the cause** → `/hass:fix` when the pattern exposed a defect rather
   than a habit: a DERIVED pair pointing at a duplicated template sensor, a
   flapping sensor inflating the correlation, an entity with no area
   distorting the scope, an automation fighting a device.
5. **Knowledge only** → already persisted; done.

## Iron Laws in play

The analysis mutates nothing; acting on findings goes through
`/hass:automate` (new artifacts) or `/hass:fix` (repairs and removals), each
under its own approval (HA-A1). HA-A2/A3/A4
as wired above. FDR q≤0.05 (HA-A5). Statistics source past retention (HA-A6).
No raw series in context (HA-A7). Skips reported (HA-A11). Provenance before
verdict (HA-A15). Dataset validated on disk before it is trusted, gate verdict
read against its population (HA-A16). Both the label elicitation and the
step-9 action menu are `AskUserQuestion` calls from the main thread, never
closing paragraphs (HA-A18).
