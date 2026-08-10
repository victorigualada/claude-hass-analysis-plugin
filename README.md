# hass-analysis — Claude Code plugin

Analyze a **running Home Assistant installation**: discover correlations
between sensors, test event-anchored causality candidates ("what happens when
the front door opens?"), audit instance health, turn validated insights into
automations, and **fix what it finds** — with statistical rigor and
per-action, tiered approval before anything is written to your instance.

HA has the data; it lacks the meaning. This plugin computes the relationships
with bundled Python (pandas/scipy via `uv`), asks *you* what they mean
("someone going to bed"?), persists that semantic layer, and can materialize
it back into HA as automations and routine sensors.

Structurally ported from the
[elixir-phoenix](https://github.com/oliver-kriska/claude-elixir-phoenix)
plugin architecture (skills-as-commands, specialist agents, Iron Laws, hooks) —
see [docs/conversion-guide.md](docs/conversion-guide.md).

## Requirements

- The [ha-mcp](https://pypi.org/project/ha-mcp/) MCP server configured as
  `home-assistant` (this is how the plugin reads your instance — no tokens on
  disk, no direct DB access).
- [`uv`](https://docs.astral.sh/uv/) for the bundled analysis scripts.

## Install

```bash
claude plugin marketplace add victorigualada/claude-hass-analysis-plugin
claude plugin install hass-analysis
```

Then, inside your project: `/hass:init`.

## Commands

| Command | What it does |
|---|---|
| `/hass:init` | Probe the instance (version, timezone, recorder retention) and install project rules |
| `/hass:map` | Floor → area → entity inventory, cached for every other command |
| `/hass:health` | Unavailable entities, low batteries, noisy/stuck sensors, log errors |
| `/hass:correlate [area\|entities\|--all]` | Correlation discovery with FDR correction, quality gates, and adversarial verification |
| `/hass:when "<event>"` | Event-anchored before/after analysis with lead/lag direction — the causality-candidate tool |
| `/hass:investigate "why did X"` | Root-cause a concrete occurrence from logbook + traces + history |
| `/hass:automate` | Insight → automation / routine helper / deviation alert, written after explicit approval |
| `/hass:fix [finding]` | Act on findings — remove dead devices and orphaned entities, patch broken templates, disable looping integrations, reload/restart, dismiss repairs. Performed via the API, one approval per action |
| `/hass:audit-automations` | Never-triggered, impossible, redundant, conflicting automations |
| `/hass:report` | Visual report artifact (consistent template, real charts) |
| `/hass:compound` / `/hass:recall` | Persist and retrieve confirmed insights |
| `/hass:help` | Command advisor |

## How it stays honest

- **Nothing changes without your yes** — every instance mutation is
  hook-blocked until you approved that exact action, in one of three tiers:
  **write** (reversible — config, registry, service calls, reload/restart),
  **destructive** (removals — dead devices, orphaned entities, stale config
  entries, broken automations; per target, with the blast radius and the undo
  shown first) and **irreversible** (recorder purge, backup restore — never
  proposed by the plugin, only executed if you ask, after being told exactly
  what is destroyed). Approvals are single-shot and never escalate across
  tiers: a write yes can never delete anything. Analysis commands mutate
  nothing at all.
- **Everything it changes is written down** — every instance write, every
  approval you granted, every action the gate refused, and every cache update
  is appended by the hooks to a per-session ledger
  (`.claude/hass-analysis/audit/<date>-<session>.jsonl`), with outcomes and
  measured facts rather than the agent's account of its own work. The
  end-of-session summaries are read back from it, so "what did you do to my
  instance?" has an answer that does not depend on the conversation still
  being in context. Reads are never logged, and neither are config blobs or
  URLs — the file is safe to paste into an issue.
- **It records its own failures, and publishes none of them** — tool errors,
  retry loops, rejected proposals and prompts that look like you correcting it
  are appended locally to `.claude/hass-analysis/incidents/` (gitignored,
  scrubbed of URLs and tokens), so the plugin can be improved from evidence
  rather than from recollection. Nothing is sent anywhere: turning that into a
  bug report is a command you run, the report is anonymized at birth — no
  entity, area, device or automation names, no measured values, no event times
  — and filing it requires seeing the exact text first and saying yes. Set
  `HASS_POSTMORTEM_PROMPT=0` to never be asked about it.
- **It fixes, it doesn't lecture** — the default is to perform the repair via
  the API; sending you to click through the UI is reserved for what the API
  genuinely cannot do (reauth prompts, Zigbee pairing, vendor apps, physical
  actions), and every such punt names the limitation.
- **Surgical edits, never blob rewrites** — an existing dashboard or
  automation is backed up verbatim, patched in exactly one field, shown as a
  diff, and read back against the backup; an unexpected difference is a
  failed fix that gets restored.
- **Compute, never eyeball** — every correlation, p/q value, and lag comes from
  the bundled scripts; the LLM interprets, it does not estimate.
- **Correlation ≠ causation** — findings carry effect size, n, lag, and
  confounders; an adversarial verifier tries to kill every candidate before
  you see it.
- **Measured, not self-reported** — fetched datasets are validated against the
  contract on disk (recounted rows, measured empty series, expected-vs-actual
  entity diff) before anything is computed from them, because the dangerous
  failure is the one that looks like success: a manifest asserting counts its
  files don't have, an agent stopping mid-checklist, a rate that is really the
  row cap divided by the window.
- **Provenance before verdict** — every finding is swept against the
  hidden-controller catalogue first: who acted (user vs automation vs
  contextless), which automations/scripts touch the entities, derived
  entities (same-device/template pairs are definitions, not discoveries),
  ESPHome on-device logic (your device YAMLs are inspected when available),
  external engines (Node-RED/AppDaemon), vendor-cloud schedules, Zigbee
  bindings, and MQTT/restart artifacts. Unknown layers are reported as
  UNVERIFIED, never silently passed.
- **Generated automations obey 40 automation laws** (entity_id never
  device_id, unavailable-guards, restart-resilient waits, explicit mode, ...)
  sourced from the vendored best-practices skill, official docs, and community
  consensus — see [docs/automation-laws.md](docs/automation-laws.md).

Full law text: [docs/iron-laws.md](docs/iron-laws.md).

## License

MIT
