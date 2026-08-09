<!-- HASS-ANALYSIS-PLUGIN:START -->
# hass-analysis — project rules (installed {DATE})

Instance: HA {HA_VERSION} · timezone {TIMEZONE} · raw-history retention
~{RETENTION_DAYS} days · long-term statistics: {STATS_AVAILABLE}.
Instance facts cached in `.claude/hass-analysis/cache/instance.json`; topology
in `cache/topology.json` (refresh with `/hass:map --refresh`).

## Iron Laws (full text: plugin docs/iron-laws.md + docs/automation-laws.md)

1. **READ-ONLY BY DEFAULT** — instance writes only via the `/hass:automate`
   approval flow (sentinel-gated, hook-enforced). Deletes never.
2. **COMPUTE, NEVER EYEBALL** — correlations/p/q/lags come from
   `uv run <plugin>/scripts/*.py`, not estimation.
3. **QUALITY GATE FIRST** — `data_quality.py` before any analysis.
4. **CORRELATION ≠ CAUSATION** — effect + n + lag + confounders on every
   claim; at most CAUSALITY-CANDIDATE.
5. **FDR** q ≤ 0.05; skips reported, never silent.
6. **Data-source rule**: windows ≤ {RETENTION_DAYS}d → history (5-min grid);
   longer → statistics (hourly, numeric only; binaries clamp to retention).
7. **No raw series in context** — datasets live in
   `.claude/hass-analysis/data/<id>/` per the plugin's docs/data-contract.md.
8. **Never leak the MCP secret URL** or home coordinates into files/output.
8b. **Provenance before verdict** — no finding without the hidden-controller
   sweep (actor attribution, touching automations, derived entities, ESPHome
   on-device logic, external engines, vendor schedules); unknowns reported
   as UNVERIFIED. Control-plane sources cached in `cache/sources.json`.
9. Generated automations follow the AUT law body (entity_id never device_id,
   unavailable-guards, deliberate `mode:`, no restart-fragile waits,
   `| float(0)`, helper-first, id+alias+provenance description).

## Commands

| | |
|---|---|
| `/hass:map` · `/hass:health` | inventory · instance health |
| `/hass:correlate` · `/hass:when` | correlation discovery · event-anchored analysis |
| `/hass:investigate` | root-cause a concrete occurrence |
| `/hass:automate` · `/hass:audit-automations` | insight → automation/helper/alert · audit existing |
| `/hass:report` · `/hass:compound` · `/hass:recall` | visual report · capture insight · search insights |

## Session habits

- `/hass:recall` before re-analyzing anything; the scratchpad
  (`.claude/hass-analysis/scratchpad.md`) records dead ends.
- Confirmed findings → `/hass:compound`; user-labeled routines accumulate in
  `cache/semantics.json` and improve future verification.
<!-- HASS-ANALYSIS-PLUGIN:END -->
