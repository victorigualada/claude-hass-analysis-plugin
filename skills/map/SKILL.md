---
name: hass:map
description: Build or refresh the installation inventory — floors, areas, entities, kinds, and which sensors have long-term statistics. Caches the topology every other command reuses. Use first in a new project or when scopes look stale.
effort: medium
argument-hint: "[--refresh]"
---

# Installation Map

Builds `.claude/hass-analysis/cache/topology.json` — the shared map of the
installation. Read-only.

## Workflow

1. **Cache check** — if `cache/topology.json` exists, is younger than 7 days,
   and `$ARGUMENTS` does not contain `--refresh`: print the summary from the
   cache and stop. (Areas and entities move rarely; fetching is not free.)
2. **Spawn the `topology-mapper` agent** with the plugin root and cache path.
   It builds the cache; it returns counts only.
3. **Present the inventory** as a compact table:

   | Floor | Area | Entities | numeric | binary | with statistics |
   |---|---|---|---|---|---|

   Plus: entities without an area (candidates for the user to assign in HA —
   area-less entities are invisible to area-scoped analysis), and any
   `partial: true` warning from the mapper (the map is incomplete — say so).
4. **Analysis-readiness notes** (drawn from the cache, no extra fetching):
   - areas with < 2 analyzable entities ("nothing to correlate here yet"),
   - numeric sensors WITHOUT statistics (`state_class` missing — long-window
     analysis unavailable for them; fixable in the entity's settings),
   - the retention note from `cache/instance.json` if `/hass:init` ran.

## Follow-ups to offer

- `/hass:health` for a data-quality sweep of a suspicious area.
- `/hass:correlate <area>` on the best-instrumented area.
- `/hass:init` if `instance.json` is missing (retention/timezone unprobed).
