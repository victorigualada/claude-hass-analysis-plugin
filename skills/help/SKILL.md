---
name: hass:help
description: Recommend the right /hass: command for analyzing a Home Assistant installation — correlations, event analysis, health, investigation, automation generation. Use when "which command", "what should I use", or "how do I".
effort: low
argument-hint: "[description of what you want to do]"
---

# Command Advisor

Match the user's goal to the right `/hass:` command. If `$ARGUMENTS` is empty,
show the catalogue. Never execute the recommended command yourself — recommend
it and stop.

## Catalogue

| Command | Use when |
|---|---|
| `/hass:init` | First run in a project, or after the instance changed. Probes version/timezone/retention, installs project rules into CLAUDE.md. |
| `/hass:map` | You need the floor→area→entity inventory, or other commands complain the topology cache is stale. |
| `/hass:health` | "What's broken/noisy/unavailable?", battery sweep, recorder bloat suspects. |
| `/hass:correlate` | Discover relationships between sensors in an area, several areas, or the whole house. |
| `/hass:when` | Event-anchored question: "what happens when/before/after X?" (door opens, heating starts...). The causality-candidate tool. |
| `/hass:investigate` | Root-cause a concrete occurrence: "why did X happen last night at 3am?" |
| `/hass:automate` | Turn a validated insight into an automation, a routine helper sensor, or a deviation alert. The ONLY command that writes to the instance — with explicit approval. |
| `/hass:audit-automations` | Review existing automations: never-triggered, impossible conditions, redundant, conflicting. |
| `/hass:report` | Build/refresh the visual report artifact from this session's findings. |
| `/hass:compound` | Capture a confirmed insight as a searchable doc (routine, quirk, data-quality issue). |
| `/hass:recall` | "Did we already analyze this?" — search past insights before re-analyzing. |

## Routing hints

- Question contains "why did..." → `/hass:investigate`
- "related / correlated / linked / depends on" → `/hass:correlate`
- "what happens when / before / after" → `/hass:when`
- "unavailable / battery / not responding" → `/hass:health`
- Wants HA to *do* something about a finding → `/hass:automate`
- Long multi-area campaign → run `/hass:map` first, then `/hass:correlate` per
  area; capture keepers with `/hass:compound`.

## Iron Laws (digest — full text in docs/iron-laws.md)

Read-only by default (writes only via `/hass:automate` approval). Compute,
never eyeball. Correlation ≠ causation. Data-quality gate first. Never leak
the MCP secret.
