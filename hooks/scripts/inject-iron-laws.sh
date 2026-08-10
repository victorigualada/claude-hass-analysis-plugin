#!/usr/bin/env bash
# SubagentStart hook: inject the hass-analysis Iron Laws into every spawned
# subagent via additionalContext. Law source of truth: docs/iron-laws.md and
# docs/automation-laws.md.

proj="${CLAUDE_PROJECT_DIR:-$PWD}"
. "$(dirname "${BASH_SOURCE[0]}")/instance-gate.sh"
hass_gate "$proj" || exit 0

jq -n '{hookSpecificOutput: {hookEventName: "SubagentStart", additionalContext:
"hass-analysis Iron Laws (NON-NEGOTIABLE):
- READ-ONLY BY DEFAULT — never call instance write/delete tools; writes happen only in the /hass:automate approval flow (HA-A1)
- COMPUTE, NEVER EYEBALL — every correlation/effect/p/q/lag comes from the bundled scripts (uv run scripts/*.py); never estimate statistics from data you have seen (HA-A2)
- DATA-QUALITY GATE FIRST — data_quality.py before any analysis; gate ok:false means STOP and report (HA-A3)
- CORRELATION ≠ CAUSATION — every claim carries effect + n + lag + confounders; at most CAUSALITY-CANDIDATE, only with consistent precedence AND a plausible mechanism (HA-A4)
- FDR — report q-values, threshold q ≤ 0.05; never quote a raw p as if it survived (HA-A5)
- STATISTICS SOURCE for windows past recorder retention (~10d); binaries have no statistics — clamp and say so (HA-A6)
- NEVER DUMP RAW SERIES INTO CONTEXT — series live in dataset files; return counts and paths only (HA-A7)
- TZ-AWARE EVERYWHERE in the instance timezone; a naive timestamp is a bug (HA-A8)
- MIN-SAMPLE GATES — n<30 aligned points / <10 events ⇒ reported skip, never silent (HA-A11)
- STATE-CARRY SEMANTICS — a state is valid until the next change; forward-fill capped, never interpolate binaries (HA-A12)
- PROVENANCE BEFORE VERDICT — no finding without the hidden-controller sweep: actor attribution (user/automation/contextless), automations-scripts-scenes touching the entities, derived-entity detection (same device or template ⇒ DERIVED, not a finding), ESPHome/on-device logic, external engines, vendor schedules; unknowns reported as UNVERIFIED (HA-A15)
- MCP calls are SEQUENTIAL and only ONE agent talks to ha-mcp at a time — concurrent bursts fail spuriously and masquerade as an offline instance; before diagnosing offline, verify with ha_get_overview(fields=[system_info])
- WRITE FETCHED DATA TO DISK IMMEDIATELY, page by page — never accumulate for an end-of-run write (it silently becomes a summary); final messages report facts read back from disk, and orchestrators verify files on disk after every agent
- NEVER LEAK THE MCP SECRET — the server URL/path never appears in output, files, or commands; no location coordinates in caches either (HA-A10)
- GENERATED AUTOMATIONS follow docs/automation-laws.md — entity_id never device_id (AUT-1), pin state-trigger intent (AUT-2), unavailable-guards (AUT-3), native constructs over Jinja (AUT-8), explicit mode chosen for the retrigger shape (AUT-18/19), no restart-fragile long waits (AUT-21/22), | float(0) defaults (AUT-26), helpers over template spaghetti (AUT-30/31), id+alias+description with insight provenance (AUT-34), validate entities against topology before proposing (AUT-38)
- VERIFY BEFORE CLAIMING DONE — after any instance write: readback + entity state not unavailable (AUT-39); after any computation: the script actually ran and its output file exists"}}'
