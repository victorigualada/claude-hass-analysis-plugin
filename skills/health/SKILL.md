---
name: hass:health
description: Installation health sweep — unavailable entities, low batteries, dead devices, noisy/stuck/gappy sensors, error-log scan. Graded findings with fixes. Use when something "stopped working" or before trusting an analysis.
effort: medium
argument-hint: "[area] [--days 7]"
---

# Installation Health

Two layers: **instance-level** (what HA itself reports) and **data-level**
(what the recorded series reveal). Read-only.

## Workflow

### 1. Instance level (sequential MCP reads)

- `ha_call_read_tool(name="ha_get_system_health")` — component status.
- `ha_search` with `state_filter: ["unavailable", "unknown"]` (scoped to the
  area argument if given) — the unavailable roster. Paginate; respect
  `partial`.
- `ha_search` with `domain_filter: sensor` + battery device_class — collect
  battery levels; flag < 20%.
- `ha_get_logs` with `source="system"`, `level="ERROR"` — recurring
  integration errors (group by integration; count, don't dump).

### 2. Data level

- Spawn `data-fetcher` for the scope's entities (default `--days 7`, history).
- Spawn `data-quality-auditor` on the dataset — grades, flapping, stuck,
  gaps, truncation.

### 3. Report — graded findings

Order by severity, each with the FIX:

- **CRIT** — dead sensors (always_unavailable), integrations erroring in a
  loop, batteries < 10%.
- **WARN** — flapping sensors (recorder bloat; suggest a `filter`/debounce
  helper or integration option), stuck sensors, batteries < 20%, gappy
  coverage, entities that overflow the 1000-row fetch cap in < 3 days
  (suggest `history_stats`/statistics instead of raw polling).
- **INFO** — entities without area, numeric sensors without `state_class`
  (no long-term statistics — this plugin's long-window analysis can't see
  them), entities registered but with ZERO recorder rows — report as
  "unrecorded (possibly `recorder:` filtered)", which is NOT the same as a
  dead sensor (hidden-controllers layer 8).

Close with: which findings block analysis (gate blockers) vs merely caveat it,
and offer `/hass:compound` for recurring instance quirks worth remembering.

## Iron Laws in play

Read-only (HA-A1) — propose fixes, never apply them; fixes that need HA
changes go through the user or `/hass:automate` (helpers). Numbers from
scripts only (HA-A2). Skips reported, never silent (HA-A11).
