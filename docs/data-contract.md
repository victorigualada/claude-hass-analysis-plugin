# Dataset contract (v1)

The single source of truth for how fetched Home Assistant data is laid out on
disk. Producers: the `data-fetcher` agent (live MCP fetches) and
`scripts/fixture_export.py` (recorder SQLite exports). Consumers: every script
in `scripts/` and every analysis skill.

Design thesis: **Claude fetches (MCP) → JSON files → scripts compute → compact
summary → Claude interprets.** Scripts never call MCP (no token on disk); the
main context never reads raw series (Iron Law HA-A7).

## Runtime state layout

```
.claude/hass-analysis/
├── cache/          # instance.json, topology.json, semantics.json, sources.json, automation_refs.json
├── data/<dataset_id>/     # fetched series (below)
├── reports/<dataset_id>/  # script outputs + charts
├── insights/       # compound docs
├── proposals/      # generated YAML awaiting approval
├── plans/          # <YYYYMMDD-HHMM>-fix-plan.jsonl — remediation-planner output
├── backups/        # pre-patch config blobs
├── audit/          # <YYYYMMDD>-<session_id>.jsonl — the session ledger
├── incidents/      # <YYYYMMDD>-<session_id>.jsonl — the plugin's own failures
├── postmortems/    # <YYYYMMDD-HHMM>-postmortem.md — anonymized defect reports
├── scratchpad.md
└── .apply          # single-shot approval sentinel (HA-A1), never committed
```

`backups/` holds the untouched blob of every surgically patched config
(`<kind>-<id>-<YYYYMMDD-HHMMSS>.json`, kind = dashboard | automation | helper
| scene | script). Written *before* the sentinel is issued — no backup on
disk, no patch — verbatim as read back, since the post-write comparison is
byte-level. HA-A10 applies: dashboard blobs routinely carry coordinates,
webhook URLs and tokens, so backups stay local, are gitignored, and are never
quoted into reports or insights (the user sees the diff, not the blob).

## The session ledger (`audit/`, Iron Law HA-A17)

One append-only JSONL file per session, `audit/<YYYYMMDD>-<session_id>.jsonl`,
written by hooks (`audit-log.sh` for outcomes, `block-instance-writes.sh` for
denials) — never by the agent that performed the action. One event per line:

| `event` | Emitted when | Key fields |
|---|---|---|
| `approval` | the `.apply` sentinel is minted | `tier`, `token` |
| `instance_write` | any HA MCP call the gate does not classify as a read returns | `tool`, `op` (effective, proxies unwrapped), `tier`, `targets[]`, `action`, `result`, `note` |
| `denied` | the gate refuses a mutation | `tool`, `op`, `targets[]`, `reason` (`no-approval` \| `tier-mismatch` \| `target-mismatch` \| `blocked`) |
| `cache_write` | a `cache/` artifact is written or removed | `tool`, `path`, `bytes`, plus `built`/`areas`/`entities`/`partial` for `topology.json` |

Every line also carries `ts` (tz-aware, HA-A8) and `session`.

```json
{"ts":"2026-08-10T18:41:07+02:00","session":"a1b2","event":"instance_write","tool":"mcp__home-assistant__ha_call_delete_tool","op":"ha_remove_device","tier":"destructive","targets":["e4b06322b60c"],"result":"ok"}
```

Rules that make it usable:

- **Outcomes, not intentions.** Records are written after the call, with its
  result; cache facts are measured from the file on disk, not taken from the
  command that claimed to write it (HA-A16). A Bash command merely *naming* a
  cache file logs nothing.
- **Identifying fields only** (HA-A10): `entity_id`, `device_id`, `entry_id`,
  alias, title, path. Never a config blob, never a URL — URL-shaped text in an
  error is redacted before it lands.
- `cache/registry/` is excluded: those are per-area worker part files
  superseded by the merge, and the merge's `topology.json` write *is* logged.
  Datasets under `data/` are not logged either — they are reads.
- Consumers (`/hass:fix`, `/hass:automate`, `/hass:report`, any "what did you
  change" question) read this file instead of recalling the session, and quote
  failures and denials alongside successes.

## The incident stream (`incidents/`)

The ledger answers "what did the plugin change on my instance". This answers a
different question — where did the **plugin itself** behave badly — and has a
different consumer: the postmortem command, which triages these lines against
the plugin's own source and emits an anonymized defect report to
`postmortems/`. Same file convention, same append-only JSONL, written by hooks
(`incident-log.sh`, `error-critic.sh`, `automation-yaml-verifier.sh`) and never
by the agent that failed — the incidents worth having are the ones it did not
notice (HA-A16).

| `kind` | Emitted when | Key fields |
|---|---|---|
| `tool_failure` | any matched tool call fails | `tool`, `key`, `error`, plus `op`/`targets[]` (HA MCP), `command` (Bash) or `path` (editors) |
| `user_correction` | a prompt matches a correction shape | `signal` (`rejection` \| `challenge` \| `repetition` \| `contradiction` \| `prohibition`), `prompt` |
| `retry_loop` | the error critic's 2nd+ consecutive strike on one key | `key`, `tool`, `strike` |
| `law_violation` | the YAML verifier rejects a proposal | `laws[]`, `path` |

Every line also carries `ts` (tz-aware, HA-A8) and `session`.

```json
{"ts":"2026-08-10T18:41:07+02:00","session":"a1b2","kind":"retry_loop","key":"mcp-input","tool":"mcp__home-assistant__ha_call_read_tool","strike":3}
```

Rules:

- **Gate refusals are not duplicated.** A blocked call is already a `denied`
  line in the ledger, with the gate's own reason; the failure echo is dropped
  here. A postmortem joins the two streams rather than counting one twice.
- **Capped at 500 lines per session.** A loop that fires a thousand identical
  failures is one defect, and a file nobody can read is not evidence.
- **Scrubbed harder than the ledger** (HA-A10): URLs *and* secret-shaped
  tokens, capped at 400 chars per field. User prompts land in this file, and
  what is built from it is meant to leave the machine.
- **Correction detection is a heuristic**, deliberately: a false positive costs
  one line, a miss costs a lesson. The triage step re-reads context before
  calling anything a defect.
- **Nothing here is published automatically.** The reports in `postmortems/`
  are anonymized at birth (no entity, area, device or automation names, no
  values, no event times); filing one as an issue requires the exact body shown
  and an explicit yes, per HA-A9.

## Cache freshness (every consumer of `cache/topology.json`)

A cache that looks fine and resolves entity_ids wrongly is worse than no
cache: the run completes, the numbers are real, and they describe the wrong
entities. So **any command that resolves scope against `topology.json`
preflights it** — cheap, local, no MCP call:

| Condition | Meaning | Action |
|---|---|---|
| file missing | never mapped | run `/hass:map` first |
| `partial: true` | the merge itself flagged gaps (`problems[]` says which) | `/hass:map --refresh`; proceeding is only OK if the target areas are outside `problems` — say so |
| `built` older than 30 days | membership unverified since | say so in one line, offer `/hass:map`, continue if the user is fine with it |
| a named area absent from `areas` | renamed, emptied, or never dumped | do NOT silently fall back to a fuzzy match — ask |

Freshness beyond this is `/hass:map`'s job: it re-derives the live membership
digests (`digests`) with one template render and refreshes only the level
that moved. Consumers never probe the instance to validate the cache — that
would put an MCP call in front of every analysis to re-check what one command
already owns.

`instance.json` has no TTL by design: `retention_days` drives HA-A6
history-vs-statistics routing, so a stale value silently changes analysis
windows. Re-probe with `/hass:init` after a recorder config change.

The `language` field (a plain language name in English, e.g. `"English"`,
`"Spanish"`)
is a user preference, not a probed fact: `/hass:init` sets it once, and
`--update` carries it forward unless the user changes it. It is the source of
truth for the injected "Response language" rule in CLAUDE.md and the
SubagentStart language directive — every `/hass:` command replies in it.

## `automation_refs.json` — the entity→controllers reverse index

HA links automations to entities by *parsing config*, not by any stored table:
each automation computes its `referenced_entities`/`referenced_devices`/
`referenced_areas` in memory, and the `search` integration inverts them on
demand (that is what the device page's "automations that use this device"
shows). ha-mcp exposes none of that, so `/hass:map` reconstructs it —
`build_automation_refs.py` parses dumped automation/script/scene bodies into
three reverse maps mirroring HA's own `automations_with_entity` /
`automations_with_device` / `automations_with_area` helpers:

```
by_entity:  { "<entity_id>": [ {ref, roles[], via} ] }   # via: direct | template-static
by_device:  { "<device_id>": [ {ref, roles[]} ] }
by_area:    { "<area_id>":   [ {ref, roles[]} ] }
by_label:   { "<label_id>":  [ {ref, roles[]} ] }
refs:       { "<ref>": {kind, id?, alias?} }              # ref = the config filename stem
```

`roles` ⊆ {`trigger`, `condition`, `action`} — the causal-direction signal:
an entity in a `trigger` is read, one in an `action` is (usually) actuated. A
correlated pair with A in a trigger and B in an action of ONE `ref` is
A-drives-B, a mechanical link, not a finding (hidden-controllers
COMMON-CAUSE-AUTOMATION). Granularity is the top-level section only — a read
inside an action-block condition still shows `action`; consumers re-read the
body for exact role.

**Consumers union the three buckets themselves.** topology.json carries no
`device_id`, so the builder cannot fold device/area references into
`by_entity`. For entity X with device D and area A, the controllers touching X
are `by_entity[X] + by_device[D] + by_area[A]` (+ `by_label` per label). The
provenance-scout already fetches D (`ha_get_entity`) and has A (topology).

`unresolved_templates` (int) is the honesty marker: templates that select
entity_ids dynamically (`expand()` over a variable, `states[...]`,
`trigger.entity_id`, string concatenation) resolve to targets NOT in
`by_entity`. **Absence of an entity from this index is therefore not proof no
automation touches it** — a consumer that finds nothing must say so when
`unresolved_templates > 0`, per the plugin's UNVERIFIED-not-silence rule.
`unparseable[]` lists config files that failed to load (never fatal). Scope is
automations/scripts/scenes only — template/threshold *helpers* (Layer-3
derivation) are searched live by the provenance-scout, not indexed here.

Freshness: rebuilt by `/hass:map` alongside `topology.json`; stale the same
way (a renamed/deleted automation lingers). A consumer that reads it treats a
missing file as "not yet mapped" and falls back to a live `ha_search`
config-body search — the index is an optimization and an honesty aid, never a
correctness dependency.

## Dataset layout

```
.claude/hass-analysis/data/<dataset_id>/
├── manifest.json
└── series/<entity_id>.json        # entity_id kept verbatim, dots included
```

`dataset_id` convention: `<YYYYMMDD-HHMM>_<scope-slug>_<window>` — e.g.
`20260810-0930_living-room_7d`. Human-readable, sortable, unique enough.

## manifest.json

```json
{
  "contract": 1,
  "dataset_id": "20260810-0930_living-room_7d",
  "created": "2026-08-10T09:30:00+02:00",
  "source": "history",
  "period": null,
  "start_time": "2026-08-03T00:00:00+02:00",
  "end_time": "2026-08-10T09:00:00+02:00",
  "timezone": "Europe/Madrid",
  "entities": [
    {
      "entity_id": "sensor.living_room_temperature",
      "domain": "sensor",
      "device_class": "temperature",
      "unit": "°C",
      "kind": "numeric",
      "area": "living_room",
      "rows": 843,
      "truncated": false,
      "file": "series/sensor.living_room_temperature.json"
    }
  ]
}
```

Field rules:

- `contract` — schema version, currently `1`. Scripts refuse unknown versions.
- `source` — `"history"` (raw state changes, ~10-day retention) or
  `"statistics"` (permanent aggregates; requires `state_class`). One source per
  dataset — never mix.
- `period` — statistics only: `"5minute" | "hour" | "day" | "week" | "month" | "year"`.
  `null` for history.
- `timezone` — IANA name from `ha_get_overview`. Every timestamp in the dataset
  is interpreted in (and should be serialized with) this zone. Naive
  timestamps are rejected by the scripts (HA-A8).
- `kind` — `numeric | binary | categorical`, inferred at fetch time:
  - binary: `binary_sensor.*`, `switch.*`, `lock.*`, `input_boolean.*`,
    `cover.*` (open/closed), `person.*`/`device_tracker.*` (home/not_home)
  - numeric: states parse as floats
  - categorical: everything else
- `rows_available` — optional; `total_count` from the `ha_get_history`
  response: how many rows exist in the window regardless of the fetch `limit`.
  Recording it makes truncation exact (`rows < rows_available`) and gives
  `data_quality.py` a true churn rate for series too truncated to measure one
  from — the number behind recorder growth and short retention. Absent for
  producers that cannot know it (e.g. `fixture_export.py` reads the DB
  directly and its counts are already complete).
- `truncated` — `true` when the 1000-row-per-call cap was hit and pagination
  was not exhausted. Scripts surface this in summaries.

## Series files

HA states are **strings**; history files keep them verbatim and scripts parse
(`unavailable`/`unknown`/`none`/`""` → NaN).

`source: "history"`:

```json
{
  "entity_id": "sensor.living_room_temperature",
  "kind": "numeric",
  "unit": "°C",
  "points": [
    ["2026-08-03T00:03:11+02:00", "21.4"],
    ["2026-08-03T00:41:02+02:00", "unavailable"],
    ["2026-08-03T00:44:19+02:00", "21.2"]
  ]
}
```

`source: "statistics"` (per-period aggregate rows; numeric entities only):

```json
{
  "entity_id": "sensor.living_room_temperature",
  "kind": "numeric",
  "unit": "°C",
  "stats": [
    {"start": "2026-08-03T00:00:00+02:00", "mean": 21.3, "min": 20.9, "max": 21.8, "sum": null, "state": null}
  ]
}
```

## Fetcher rules (enforced by the `hass-data-apis` skill)

- Window > 10 days ⇒ `source="statistics"` (Iron Law HA-A6). Binary and
  categorical entities have no statistics ⇒ always history, and long-window
  claims about them are scoped to the retention window.
- One entity per `ha_get_history` call, `limit=1000`, offset pagination
  (offset > 0 requires a single entity_id). Proxy calls are sequential.
- The fetcher returns to its parent ONLY: manifest path, entity count, and
  per-entity row counts. Never series content (HA-A7).
- Every `rows` value is **counted by re-reading the written file**. A count
  taken from the API response envelope cannot detect rows the producer failed
  to write, which makes silent data loss look like a complete fetch.

## Validation — the contract is checked, not assumed (HA-A16)

A producer that has not validated its output has not finished:

```bash
uv run scripts/validate_dataset.py --dataset <dataset_dir> \
  --expect <comma-separated entity_ids that were requested>
```

Exit 0 means every consumer can load this dataset. Exit 1 names each problem:

| Error | Meaning |
|---|---|
| `contract` | manifest version/timezone/source/window is wrong — the dataset is unreadable |
| `off_contract_payload` | series file has no `points`/`stats` (a producer invented a schema) |
| `unparsable_series` / `malformed_rows` | naive timestamps (HA-A8), bad point shapes |
| `row_count_mismatch` | the manifest asserts a count the file does not have |
| `zero_rows` | measured, never asserted: the file is empty |
| `missing_file` | manifest references a file that was never written |
| `missing_entities` | requested entities absent — the producer stopped early |

Warnings (non-blocking): `duplicate_timestamps`, `out_of_window`,
`orphan_series_files`, `unexpected_entities`. `--fix-counts` repairs count
drift by rewriting `rows` from the measured values; it never invents rows, and
everything else still has to be fixed at the source.

## Results layout

Scripts write full results next to the data:

```
.claude/hass-analysis/reports/<dataset_id>/
├── correlate.json       # full per-pair detail
├── event_window.json
├── data_quality.json
└── charts/*.svg         # render_charts.py output
```

stdout carries only the compact summary (≤8 KB, top-K + skip counters).
