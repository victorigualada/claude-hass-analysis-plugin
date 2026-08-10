---
name: hass:map
description: Build or refresh the installation inventory — floors, areas, entities, kinds, statistics availability, disabled entities. Dump-worker + deterministic-merge pipeline; caches the topology every other command reuses. Use first in a new project or when scopes look stale.
effort: medium
argument-hint: "[--refresh]"
---

# Installation Map

Builds `.claude/hass-analysis/cache/topology.json` via the
**dump-then-merge pipeline**: subagents cannot reliably serialize a large
merged JSON, so workers dump pages to disk and the main session merges
deterministically. Read-only.

## Orchestration rules

- **ONE worker talking to ha-mcp at a time.** Never run two MCP-touching
  agents in parallel — concurrent bursts produce spurious failures that look
  like an offline instance. Parallelism lives INSIDE a worker's checklist,
  not across workers.
- **Verify on disk after EVERY worker notification** — never trust the
  agent's prose. `ls`/`wc -l` the expected files, diff against the checklist,
  and read `_progress.txt`. Workers can stop mid-checklist without saying so:
  resume the SAME agent (SendMessage) with the explicit remaining list
  ("Still missing: entrada, jardin, paellero").
- **Bounded checklists**: ≤10 areas per worker run.
- If a worker reports "instance offline", verify independently with ONE
  `ha_get_overview(detail_level="minimal", fields=["system_info"])` before
  believing it — template input errors masquerade as connectivity failures.

## Workflow

1. **Cache check** — `cache/topology.json` younger than 7 days, `partial:
   false`, and no `--refresh` ⇒ print its summary and stop.
2. **Clean slate** on refresh: remove `cache/registry/` contents (stale part
   files poison the merge).
3. **Phase F — floors**: spawn `topology-mapper` (task `floors`). Verify
   `registry/floors.json` exists; extract the area list — it drives every
   checklist and the final `--expected-areas`.
4. **Phase A — attrs dumps** (authoritative membership + metadata): spawn
   `topology-mapper` (task `attrs-dump`) with ≤10 areas; verify
   `wc -l registry/attrs/<area>.txt` per area; resume for missing areas;
   repeat with the next batch until every area has a file.
5. **Phase B — search dumps** (registry membership incl. disabled): same
   batching, task `search-dump`, verify `entities/<area>.part*.jsonl`.
6. **Phase C — no-area dumps**: task `no-area-dump` with the domain
   checklist; verify `attrs/_no_area.<domain>.txt` per domain.
7. **Merge (main session, deterministic)**:

   ```bash
   uv run ${CLAUDE_PLUGIN_ROOT}/scripts/merge_topology.py \
     --registry .claude/hass-analysis/cache/registry \
     --out .claude/hass-analysis/cache/topology.json \
     --instance .claude/hass-analysis/cache/instance.json \
     --expected-areas <comma-list-from-floors.json>
   ```

   Exit 1 ⇒ the reconciliation JSON names what's missing (TRUNCATED renders,
   missing areas, dupes) — fix by resuming the right worker phase, re-merge.
   Never hand-edit topology.json.
8. **Present the inventory** from the MERGE OUTPUT (not agent prose):

   | Floor | Area | Active | numeric | binary | with statistics | inactive |
   |---|---|---|---|---|---|---|

   Plus: no-area actives (invisible to area-scoped analysis — suggest
   assigning areas in HA), inactive (disabled) totals — registry entries the
   state machine doesn't run, excluded from analysis — and any `problems`
   list from the merge.
9. **Analysis-readiness notes** (from topology.json): areas with <2
   analyzable entities; numeric sensors without `state_class` (no long-term
   statistics — fixable per entity in HA settings); the retention note from
   `instance.json`.

## Follow-ups to offer

`/hass:health` on a suspicious area · `/hass:correlate` on the
best-instrumented area · `/hass:init` if `instance.json` is missing.
