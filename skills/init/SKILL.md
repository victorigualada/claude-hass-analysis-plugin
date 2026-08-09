---
name: hass:init
description: Initialize the plugin in a project — probe the instance (version, timezone, recorder retention, statistics availability), cache it, and install project rules into CLAUDE.md between plugin markers. Use on first run or after the instance changed.
effort: medium
argument-hint: "[--update]"
---

# Initialize

Two jobs: **probe & cache** the instance, and **install rules** into the
project's CLAUDE.md. Probing is Claude-driven (scripts cannot call MCP).

## Iron Laws of this skill

1. NEVER modify CLAUDE.md content outside the plugin markers
   (`<!-- HASS-ANALYSIS-PLUGIN:START -->` / `<!-- HASS-ANALYSIS-PLUGIN:END -->`).
   `--update` regenerates ONLY between them.
2. Probe before writing — the injected section states facts about THIS
   instance, not assumptions.
3. Never persist the MCP URL or location coordinates (HA-A10).

## Probe sequence

1. **Configured?** The SessionStart banner already knows; confirm the
   `home-assistant` MCP server responds: `ha_get_overview`
   (`fields=["system_info"]`) → version, timezone, location NAME only.
   Unreachable ⇒ still install the CLAUDE.md section with
   `instance: offline at init`, skip probes 2–3, and say fixture workflows
   remain available.
2. **Retention**: `ha_get_history` on `sun.sun`, `start_time="30d"`,
   `limit=1`, `order="asc"` → earliest returned timestamp ⇒ inferred
   `purge_keep_days` (round up).
3. **Statistics**: one `state_class` sensor (from topology or `ha_search`)
   via `source="statistics"`, `period="day"`, `limit=1` → available yes/no.
4. Cache to `.claude/hass-analysis/cache/instance.json`:
   `{"version", "timezone", "location_name", "retention_days",
   "statistics_ok", "probed_at"}` — no URL, no coordinates.
5. **Control-plane sources** (feeds the hidden-controller sweeps, HA-A15):
   - Add-ons: `ha_get_addon` list → record which of ESPHome, Node-RED,
     AppDaemon, Pyscript, Zigbee2MQTT are installed.
   - If ESPHome is present (add-on or esphome-platform entities exist), ask
     the user ONCE (AskUserQuestion): "Where do your ESPHome device configs
     live?" (local git checkout / mounted config/esphome/ path / not
     available). A local path lets analyses inspect on-device automations
     and sensor filters; "not available" is recorded and sweeps will report
     on-device logic as UNVERIFIED.
   - Cache to `cache/sources.json`:
     `{"engines": ["node-red", ...], "esphome_config_dir": "<path>|null",
     "zigbee": "z2m|zha|none", "probed_at"}`.

## CLAUDE.md installation

Read `references/injectable-template.md`, fill `{HA_VERSION}`, `{TIMEZONE}`,
`{RETENTION_DAYS}`, `{STATS_AVAILABLE}`, `{DATE}`; insert between markers
(append to the file if absent, create CLAUDE.md if the project has none).
With `--update`: replace marker-inward content only, then report what changed.

## Wrap-up

Report: probe results table, cache path, CLAUDE.md status. Suggest
`/hass:map` as the natural next step (topology cache), then
`/hass:correlate` on the best-instrumented area.
