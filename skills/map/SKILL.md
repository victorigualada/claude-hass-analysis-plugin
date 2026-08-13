---
name: hass:map
description: Build or refresh the installation inventory — floors, areas, entities, kinds, statistics availability, disabled entities. Dump-worker + deterministic-merge pipeline; caches the topology every other command reuses. Use first in a new project or when scopes look stale.
effort: medium
argument-hint: "[--refresh] [--include-disabled] [--automation-refs] [--areas a,b]"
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

The freshness probe (step 1) is 1–2 calls because it renders one line per
AREA and reads no attributes — an order of magnitude under a rebuild, which
is what makes checking cheaper than assuming.

## Workflow

1. **Cache check** — missing `cache/topology.json`, `partial: true`, or
   `--refresh` ⇒ full build. `--areas a,b` forces a scoped refresh of those
   areas. Otherwise **probe before trusting it** — age alone can't see a
   renamed entity, and a fresh-looking file that resolves entity_ids wrongly
   is worse than no cache:

   ```jinja2
   {% set ns = namespace(a=[]) %}{% for a in areas() if area_entities(a) | count > 0 %}{{ a }}|{{ area_entities(a) | count }}|{{ area_entities(a) | sort | join(',') | md5 }}
   {% set ns.a = ns.a + [a] %}{% endfor %}_areas|{{ ns.a | count }}|{{ ns.a | sort | join(',') | md5 }}
   ```

   ONE `ha_eval_template` call (output is one line per area, not per entity;
   verified at ~1,600 entities / 22 areas, well inside the 20s timeout). The
   `count > 0` filter is load-bearing: `areas()` includes empty registry
   areas that a batched render never emits, and the merge excludes them too —
   drop the filter and the area digest mismatches forever.
   Compare against `digests` in topology.json — the merge writes exactly this
   format, so a mismatch is a real change, never a formatting artifact:

   | Probe vs `digests` | Action |
   |---|---|
   | `_areas` line ≠ `digests.areas` | **full rebuild** — the area list drives the batch plan |
   | some `per_area[a].digest` differ | **scoped refresh** of just those areas |
   | all match, `built` < 30 days | print summary, **stop** |
   | all match, `built` ≥ 30 days | **full refresh** — see the blind spot below |

   The digest covers membership only. Metadata drift — a `state_class` added
   in HA settings, which flips `has_statistics` and with it the HA-A6
   history-vs-statistics routing — leaves every digest identical, and it's
   the change step 10 tells users to go make. That residual is what the age
   bound is for; membership being verified is why 30 days is safe.

   No-area entities need their own render (`{% for s in states if
   area_id(s.entity_id) is none %}`) when the cached `digests.no_area.count`
   is non-zero; a mismatch re-runs **Phase C only**. If `md5` errors on an
   older instance, fall back to the `count` column and treat a match as weak
   evidence — renames and one-in/one-out swaps net to zero. A probe that
   errors or times out ⇒ treat the cache as stale; never infer freshness from
   a failed check.
2. **Clean slate** — full refresh: remove `cache/registry/` contents (stale
   part files poison the merge). Scoped refresh: remove only the target
   areas' `attrs/<area>.txt`, their `batch*.txt` (re-render those batches
   whole), and their `entities/<area>.part*.jsonl` — everything else stays
   and is re-merged as-is.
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
8. **Phase E (opt-in) — automation refs dump**: only if the user asked for it
   (`--automation-refs`). Spawn `topology-mapper` (task `config-dump`) → per-
   config JSON bodies under `registry/configs/{automation,script,scene}/`.
   Verify on disk: `configs/automation/` is non-empty (unless the instance has
   no automations) and read `_progress.txt` for any `non-json`/`empty` notes.
   ~3 MCP calls (one per surface); skip and the base map is unaffected.
9. **Merge (main session, deterministic)**:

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

   Then, **only if Phase E ran**, build the reverse index (independent of the
   topology merge — it reads `configs/`, not `attrs/`):

   ```bash
   uv run ${CLAUDE_PLUGIN_ROOT}/scripts/build_automation_refs.py \
     --configs .claude/hass-analysis/cache/registry/configs \
     --out .claude/hass-analysis/cache/automation_refs.json
   ```

   Report its `unresolved_templates` and any `unparseable` in the summary —
   both bound how complete the index is (see docs/data-contract.md).
10. **Present the inventory** from the MERGE OUTPUT (not agent prose):

   | Floor | Area | Active | numeric | binary | with statistics | inactive |
   |---|---|---|---|---|---|---|

   Plus: no-area actives (invisible to area-scoped analysis — offer
   `/hass:fix` to assign areas via `ha_set_entity(area_id)`, which the agent
   does directly), inactive (disabled) totals when Phase D ran —
   registry entries the state machine doesn't run, excluded from analysis —
   and any `problems` list from the merge.
11. **Analysis-readiness notes** (from topology.json): areas with <2
   analyzable entities; numeric sensors without `state_class` (no long-term
   statistics — fixable per entity in HA settings); the retention note from
   `instance.json`.

## Step 12 — Close with the menu (HA-A18)

`AskUserQuestion`, `multiSelect: true`, max 4 options, built from what this
map actually exposed — never a `·`-separated line of command names. Name the
concrete target in each option (the area, the count), so the user picks
without asking back:

- **Fix the gaps** → `/hass:fix` when the merge produced any — unassigned
  areas (N actives invisible to area-scoped analysis), dead devices, stale
  config entries. First option whenever N > 0: these are mutations, and a
  mutation named in prose never reaches the HA-A1 gate.
- **Check an area** → `/hass:health` on the one that looks worst, named.
- **Start analyzing** → `/hass:correlate` on the best-instrumented area,
  named, with its analyzable-entity count.
- **Initialize** → `/hass:init` — only when `instance.json` is missing, and
  then it is the only option that matters; say so instead of offering a menu
  around a blocker.

Analysis-readiness notes that are not actionable through the plugin (sensors
needing `state_class` set in the HA UI) stay in the report body. They are
findings, not menu items.
