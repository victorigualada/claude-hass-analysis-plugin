---
name: hass:map
description: Build or refresh the installation inventory — floors, areas, entities, kinds, statistics availability, disabled entities. Dump-worker + deterministic-merge pipeline; caches the topology every other command reuses. Use first in a new project or when scopes look stale.
effort: medium
argument-hint: "[--refresh] [--include-disabled] [--areas a,b]"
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
- **A completion claim that is not a structured count is a STOP, not a
  success** (HA-A16). "All 10 calls succeeded, let me process them" is a
  sentence an agent stopped in the middle of; only the on-disk diff decides.
  Wait for each worker inside the turn and act on the result — never end a
  turn on work that "will run next".
- **Bounded checklists**: ≤10 areas per worker run.
- If a worker reports "instance offline", verify independently with ONE
  `ha_get_overview(detail_level="minimal", fields=["system_info"])` before
  believing it — template input errors masquerade as connectivity failures.

## Call budget (why the pipeline is shaped like this)

Wall-clock is dominated by MCP-call count × the agent's think loop per call
— not by HA. The template phase already yields membership AND metadata, so
search dumps add nothing to the active map (they only reveal DISABLED
registry entries) and are opt-in. Batched renders put several areas (or
domains) into one call. Target for a ~2,700-entity / ~20-area instance:
**~15–25 MCP calls, ONE worker, ~10 min** — floors (1) + area batches (~5–8)
+ no-area batches (~4–8), everything else is merge-script work.

## Workflow

1. **Cache check** — `cache/topology.json` younger than 7 days, `partial:
   false`, and no `--refresh` ⇒ print its summary and stop. `--areas a,b`
   scopes a refresh to those areas only (re-render just their batches, keep
   the rest of the registry files, re-merge) — the cheap path when one room
   changed.
2. **Clean slate** on refresh: remove `cache/registry/` contents (stale part
   files poison the merge).
3. **Phase F — floors**: spawn `topology-mapper` (task `floors`). Verify
   `registry/floors.json` exists; extract the area list — it drives the
   batches and the final `--expected-areas`.
4. **Plan the batches** (main session, from floors.json): group areas into
   render batches of ≤5 areas (big/unknown-size areas solo; if a previous
   topology exists, use its per-area counts to keep batches ≲300 entities —
   the render engine spends ~3s per 100 entities against a 20s timeout).
   Group no-area domains likewise: sensor and device_tracker solo, the rest
   in 2–3 combined batches.
5. **Phase A — attrs dumps** (authoritative membership + metadata): spawn ONE
   `topology-mapper` (task `attrs-dump`) with the full batch list (it's only
   ~5–8 calls). Verify on disk: every area appears in some
   `attrs/batch*.txt` or `attrs/<area>.txt` (grep the area column), read
   `_progress.txt`; resume the same agent with the missing batches.
6. **Phase C — no-area dumps**: same worker pattern, task `no-area-dump`
   with the domain batches; verify `attrs/_no_area.*.txt` files exist and
   are TRUNCATED-free.
7. **Phase D (opt-in) — disabled inventory**: only if the user asked for it
   (`--include-disabled`): task `search-dump` per area
   (`include_hidden: true`, `limit: 500`) → `entities/*.jsonl`; the merge
   then reports `inactive_entities`. Skipping this phase skips ~28 calls on
   a large instance; the active map is complete without it.
8. **Merge (main session, deterministic)**:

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
9. **Present the inventory** from the MERGE OUTPUT (not agent prose):

   | Floor | Area | Active | numeric | binary | with statistics | inactive |
   |---|---|---|---|---|---|---|

   Plus: no-area actives (invisible to area-scoped analysis — offer
   `/hass:fix` to assign areas via `ha_set_entity(area_id)`, which the agent
   does directly), inactive (disabled) totals when Phase D ran —
   registry entries the state machine doesn't run, excluded from analysis —
   and any `problems` list from the merge.
10. **Analysis-readiness notes** (from topology.json): areas with <2
   analyzable entities; numeric sensors without `state_class` (no long-term
   statistics — fixable per entity in HA settings); the retention note from
   `instance.json`.

## Follow-ups to offer

`/hass:health` on a suspicious area · `/hass:fix` for the gaps this map
exposed (unassigned areas, dead devices) · `/hass:correlate` on the
best-instrumented area · `/hass:init` if `instance.json` is missing.
