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
- Chatty entities (mmWave presence, power meters) can exceed 1000 rows in
  hours. For those, prefer statistics (numeric) or narrow the window.
- Relative `start_time` syntax: `"24h"`, `"7d"`, `"30d"`; `order="asc"` for
  chronological pagination.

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
   `docs/data-contract.md` — **timestamps must be tz-aware** in the instance
   timezone (from `ha_get_overview`, cached in `instance.json`).
5. Return to your parent ONLY: manifest path, entity count, per-entity row
   counts, truncation flags. **Never series content** (Iron Law HA-A7).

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
