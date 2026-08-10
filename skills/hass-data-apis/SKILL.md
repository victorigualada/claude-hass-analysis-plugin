---
name: hass-data-apis
description: How to read data out of a Home Assistant instance via the ha-mcp server — history vs statistics semantics, the 1000-row cap, pagination, sequential proxies, and the dataset contract. Auto-loaded into fetching agents.
user-invocable: false
---

# Home Assistant Data APIs (ha-mcp)

Everything an agent needs to fetch instance data correctly. The live surface is
the `home-assistant` MCP server (ha-mcp). There is no token on disk: **MCP is
the only live path**, and Python scripts can never call it — you fetch, files
hold data, scripts compute.

## The two data sources (`ha_get_history`)

| | `source="history"` (default) | `source="statistics"` |
|---|---|---|
| What | Raw state changes, event-based | Pre-aggregated rows (mean/min/max/sum) |
| Retention | ~10 days (recorder purge) | Permanent |
| Requires | nothing | `state_class` on the entity |
| Resolution | every change | `period`: 5minute/hour/day/week/month/year |
| Binary/categorical | yes | **no — numeric only** |

**Iron Law HA-A6**: any window longer than the instance retention (probe cached
in `cache/instance.json`, default assumption 10 days) MUST use
`source="statistics"`. Binary entities have no statistics — long-window claims
about them are scoped honestly to the retention window.

## The 1000-row cap and pagination

- `limit` max is **1000, PER ENTITY, per call**.
- `offset > 0` requires a **single** entity_id. Paginate one entity at a time.
- Use `has_more` / `next_offset` from the response; record `truncated: true` in
  the manifest when you stop before exhausting.
- **`total_count` in the response is the row count for the WHOLE window**,
  independent of your `limit` — record it as `rows_available` in the manifest.
  It makes truncation exact (`rows < rows_available`) and is the only honest
  churn figure for a series you cannot fetch completely: a 10-second-interval
  power sensor answers `total_count: 8640` for 24h — 360 rows/hour, a full
  1000-row page every 2.8 hours.
- Chatty entities (mmWave presence, power meters) can exceed 1000 rows in
  hours. For those, prefer statistics (numeric) or narrow the window.
- Relative `start_time` syntax: `"24h"`, `"7d"`, `"30d"`. `order` defaults to
  **`desc`** — pass `order="asc"` or your pagination walks backwards.
  `significant_changes_only` defaults to **`true`**, so row counts are
  change counts, not poll counts; say which one a claim is about.

## Proxy discipline

Read tools are called via `ha_call_read_tool(name=..., arguments=...)` (two
top-level params, never nested). **Proxy calls must be SEQUENTIAL — never
parallel — and only ONE agent may talk to ha-mcp at any time.** Concurrent
bursts from sibling agents produce spurious failures that look exactly like
an offline instance. Orchestrators: parallelism goes INSIDE one worker's
checklist, never across MCP-touching workers.

Concurrency belongs SERVER-SIDE: the ha-mcp server parallelizes internally
within a single call, so the way to go faster is more work per call — batched
template renders, multi-entity `ha_get_history`, bulk state tools — never
more simultaneous calls. Registering the MCP server twice does NOT help:
every bridge lands on the same server process, whose Home Assistant
WebSocket is a per-credential singleton with a global failure domain (one
hiccup fails every in-flight call at once).

## `ha_search` filters: string-valued, one value per call

`state_filter` takes a **STRING**, not a list. Passed a list, this ha-mcp
version raises no validation error, matches nothing, and returns
`entities: [], entity_total_matches: 0, partial: false, errors: []` — a clean
all-clear that is indistinguishable from a healthy instance. Query one state
per call and union the results yourself:

```
ha_search(query="", state_filter="unavailable", limit=200)   # then "unknown"
```

Same discipline for the other scalar filters (`domain_filter`, `area_filter`):
one value per call unless the schema documents a list.

## Zero results are a claim, not a finding

An empty result set is the shape both "nothing matches" and "the query was
silently malformed" take. Before reporting any all-clear — no unavailable
entities, no errors, no matching automations — confirm it with a **second,
differently shaped query**: a different filter, a broader scope, or a
cross-check against another surface (`ha_get_overview` repairs/error counts,
the logbook, the topology cache). Two independent zeros are a finding; one
zero is an unverified assumption. Implausibility is a signal: a large instance
with open repairs does not have zero unavailable entities.

Never guess a parameter or a field-projection name. `ha_get_overview(fields=…)`
silently returns nothing for invented field names, and script flags are in
`--help`. Read the schema; a guessed call is a wasted call.

## Bounding result size

`ha_search` with `search_config_bodies` returns full YAML/JSON config bodies —
dashboard configs alone run to 100 KB+ and blow the tool-result budget in one
call. Scope every config-body search: one config surface at a time
(automations, scripts, scenes, helpers, dashboards), narrowest first, exclude
dashboards unless they are the target, and delegate the wide sweeps to a
subagent whose context is disposable (HA-A7).

## False "offline" diagnoses

Tool-INPUT errors (bad template syntax → `SERVICE_CALL_FAILED: Command
failed: {}`) are indistinguishable from connectivity failures at the error
level, and three in a row trip the offline critic. Before concluding the
instance is down, verify with ONE cheap call:
`ha_get_overview(detail_level="minimal", fields=["system_info"])` →
`state: RUNNING` means the instance is fine and YOUR INPUT is the problem.

## ha_search metadata gap + the template recipe

`ha_search` entity results carry **no device_class/unit/state_class** —
kind classification and statistics availability are NOT derivable from
search output. Search = registry membership (with `include_hidden: true` it
also returns DISABLED entities — the live state machine is a subset; model
registry-minus-live as `inactive_entities`, not data loss). Metadata comes
from the template engine, one render per area:

```jinja2
{% for eid in area_entities('AREA_ID') -%}
{{ eid }}|{{ state_attr(eid,'device_class') or '' }}|{{ state_attr(eid,'unit_of_measurement') or '' }}|{{ state_attr(eid,'state_class') or '' }}
{% endfor %}
```

Template rules:
- **`state_attr(eid,'x') or ''` ALWAYS** — attribute-style access
  (`s.attributes.x`) raises on missing attributes and the render dies with
  an opaque SERVICE_CALL_FAILED.
- **Whole-instance loops truncate** — chunk per domain
  (`{% for s in states.sensor if ... %}`), alphabetical split for big
  domains; `timeout: 10-20`.
- Statistics availability = `state_class` set (there is no
  list_statistic_ids tool in ha-mcp) — never probe with per-entity
  statistics fetches.

## The fetch recipe (dataset contract)

1. Resolve scope: entities from `cache/topology.json` (or `ha_search` with
   `area_filter`/`domain_filter`).
2. For each entity, decide source (table above) and infer `kind`:
   binary_sensor/switch/lock/input_boolean/cover → binary; person/
   device_tracker (home/not_home) → binary; parseable-float states → numeric;
   else categorical.
3. Call `ha_get_history` sequentially, one entity per call, paginating.
4. Write `series/<entity_id>.json` and `manifest.json` per
   `docs/data-contract.md` — contract v1 shape, **timestamps tz-aware** in the
   instance timezone (from `ha_get_overview`, cached in `instance.json`), and
   every `rows` count read back from the written file, never taken from the
   response envelope.
5. **Validate on disk before reporting done** (Iron Law HA-A16):
   `uv run ${CLAUDE_PLUGIN_ROOT}/scripts/validate_dataset.py --dataset <dir>
   --expect <requested entity_ids>`. Exit 0 or you are not done. It re-reads
   every file, recounts every row, measures `zero_rows`, and diffs the entity
   list against what was asked for.
6. Return to your parent ONLY: manifest path, entity count, per-entity row
   counts, truncation flags — all from the validator's `measured` block.
   **Never series content** (Iron Law HA-A7).

## Other read surfaces

- `ha_list_floors_areas` — floor → area → entity topology (the "rooms").
- `ha_search` — entities by name/domain/area/state + config-body search.
  `partial: true` means the search FAILED partway — never treat as complete.
- `ha_get_logs` — `source="logbook"` (state-change log with context ids —
  `context_user_id` reveals manual actions), `"system"`, `"error_log"`.
- `ha_get_automation_traces` — per-run trigger/condition outcomes.
- `ha_eval_template` — one-shot Jinja aggregates ("mean of these 5 sensors
  now"); cheaper than fetching series when only a current-state answer is
  needed. Never use it to reconstruct history.
- `ha_get_overview` — HA version, timezone, location name, domain counts.
  Never persist coordinates (privacy) or the server URL (HA-A10).

## Failure handling

MCP calls failing repeatedly ⇒ the instance is probably offline. Do not retry
in a loop: report it, fall back to existing datasets under
`.claude/hass-analysis/data/`, or stop and tell the user.
