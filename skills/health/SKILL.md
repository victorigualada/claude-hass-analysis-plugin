---
name: hass:health
description: Installation health sweep — unavailable entities, low batteries, dead devices, noisy/stuck/gappy sensors, error-log scan. Graded findings, then hands off to /hass:fix to perform them. Use when something "stopped working" or before trusting an analysis.
effort: medium
argument-hint: "[area] [--days 7]"
---

# Installation Health

Two layers: **instance-level** (what HA itself reports) and **data-level**
(what the recorded series reveal). The sweep itself only reads; its findings
are actionable — `/hass:fix` performs them.

## Workflow

### 0. Scope — translate the words before trusting a cached field

"Numeric sensors" means `domain == "sensor" AND kind == "numeric"`, not every
entity whose cached `kind` is numeric: `number.*` setpoints and `climate.*`
targets are numeric-valued CONFIG entities. They are constant by design, they
grade F en masse, and they turn the quality gate into a verdict about your
scope instead of the instance. Resolve the user's words against
`cache/topology.json` explicitly, state the resolved population ("412
sensor.* numeric entities in 6 areas"), and exclude config domains unless the
user asked for them.

Preflight the cache first (freshness table in `docs/data-contract.md`) — on
a health sweep specifically, a stale map manufactures findings: entities
removed in HA still sit in `topology.json` and grade as dead devices.

### 1. Instance level (sequential MCP reads)

- `ha_call_read_tool(name="ha_get_system_health")` — component status.
- `ha_search` with `state_filter="unavailable"` (scoped to the area argument
  if given), then a SECOND call with `state_filter="unknown"` — the filter is
  string-valued; a list silently matches nothing and returns a clean
  `entity_total_matches: 0`. Paginate; respect `partial`.
- **Zero unavailable entities is not a finding until it is confirmed twice.**
  Cross-check against `ha_get_overview` (open repairs, error counts) or the
  error log before writing "clean instance". An implausibly clean result on a
  large instance is a malformed query until proven otherwise (HA-A16).
- `ha_search` with `domain_filter: sensor` + battery device_class — collect
  battery levels; flag < 20%.
- `ha_get_logs` with `source="system"`, `level="ERROR"` — recurring
  integration errors (group by integration; count, don't dump).

### 2. Data level

- Spawn `data-fetcher` for the scope's entities (default `--days 7`, history).
  When it reports back, **verify on disk yourself** before proceeding —
  `uv run ${CLAUDE_PLUGIN_ROOT}/scripts/validate_dataset.py --dataset <dir>
  --expect <resolved entity list>`. Exit 1 ⇒ resume the SAME agent with the
  named gaps; never accept prose as a completion signal.
- Spawn `data-quality-auditor` on the dataset — grades, flapping, stuck,
  gaps, truncation, churn (`cap_exhaustion_h`).

### 3. Report — graded findings

Order by severity, each with the FIX:

- **CRIT** — dead sensors (always_unavailable), integrations erroring in a
  loop, batteries < 10%.
- **WARN** — flapping sensors (recorder bloat; suggest a `filter`/debounce
  helper or integration option), stuck sensors, batteries < 20%, gappy
  coverage, entities that overflow the 1000-row fetch cap in < 3 days
  (`overflows_fetch_cap`, with `cap_exhaustion_h` and `rows_per_hour` from
  the auditor — suggest `history_stats`/statistics instead of raw polling,
  or a recorder `exclude`). Sum `rows_per_hour` across the roster for the
  recorder-ingest picture behind database growth and short retention.
- **INFO** — entities without area, numeric sensors without `state_class`
  (no long-term statistics — this plugin's long-window analysis can't see
  them), entities registered but with ZERO recorder rows — report as
  "unrecorded (possibly `recorder:` filtered)", which is NOT the same as a
  dead sensor (hidden-controllers layer 8).

Close with: which findings block analysis (gate blockers) vs merely caveat it,
then **offer to fix them now** — an AskUserQuestion multiSelect over the
actionable findings, handing the selection to `/hass:fix`, which resolves ids,
shows blast radius and undo, and performs each one under its own approval.
Dead devices, stale config entries, looping integrations, missing areas,
noisy sensors and broken templates are all API-fixable; do not hand the user
a click-path for those. `/hass:compound` for recurring quirks worth
remembering.

Report the gate verdict **against the population it was computed on** — quote
the auditor's `population` block, and its `scope_hint` when present. A
majority-F gate concentrated in one domain is a scoping result, not an
instance result; fix the scope and re-run rather than explaining it away.

Finish inside the turn. If a step is waiting on an agent, wait for the
notification and act on it — a turn ends with work done or an explicit
blocker, never with a promise that something "will fire once the fetch
completes". Nothing fires on its own.

## Iron Laws in play

The sweep never mutates (HA-A1) — it names the fix; `/hass:fix` performs it
under its own approval, and helpers go through `/hass:automate`. Numbers from
scripts only (HA-A2). Skips reported, never silent (HA-A11). Counts measured
from disk; zero-results confirmed twice (HA-A16). The hand-off is an
`AskUserQuestion` menu, not a closing list of suggestions (HA-A18) — a
fixable finding narrated in prose never reaches the HA-A1 gate.
