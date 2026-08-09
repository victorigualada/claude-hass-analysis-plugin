# hass-analysis — Claude Code plugin

Analyze a **running Home Assistant installation**: discover correlations
between sensors, test event-anchored causality candidates ("what happens when
the front door opens?"), audit instance health, and turn validated insights
into automations — with statistical rigor and a read-only-by-default posture.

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
| `/hass:automate` | Insight → automation / routine helper / deviation alert. The only write path, gated on explicit approval |
| `/hass:audit-automations` | Never-triggered, impossible, redundant, conflicting automations |
| `/hass:report` | Visual report artifact (consistent template, real charts) |
| `/hass:compound` / `/hass:recall` | Persist and retrieve confirmed insights |
| `/hass:help` | Command advisor |

## How it stays honest

- **Read-only by default** — instance writes are hook-blocked unless the
  `/hass:automate` approval flow issued a single-shot sentinel. Deletes are
  never allowed.
- **Compute, never eyeball** — every correlation, p/q value, and lag comes from
  the bundled scripts; the LLM interprets, it does not estimate.
- **Correlation ≠ causation** — findings carry effect size, n, lag, and
  confounders; an adversarial verifier tries to kill every candidate before
  you see it.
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
