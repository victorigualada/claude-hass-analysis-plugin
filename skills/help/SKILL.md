---
name: hass:help
description: Recommend the right /hass: command for analyzing and repairing a Home Assistant installation — correlations, event analysis, health, investigation, remediation, automation generation. Use when "which command", "what should I use", or "how do I".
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
| `/hass:fix` | Act on findings: remove dead devices and orphaned entities, disable looping integrations, patch broken templates, reload/restart, dismiss repairs, assign areas. The agent performs them; one explicit approval per action. |
| `/hass:correlate` | Discover relationships between sensors in an area, several areas, or the whole house. |
| `/hass:when` | Event-anchored question: "what happens when/before/after X?" (door opens, heating starts...). The causality-candidate tool. |
| `/hass:investigate` | Root-cause a concrete occurrence: "why did X happen last night at 3am?" |
| `/hass:automate` | Turn a validated insight into an automation, a routine helper sensor, or a deviation alert — written after explicit approval. |
| `/hass:audit-automations` | Review existing automations: never-triggered, impossible conditions, redundant, conflicting. |
| `/hass:report` | Build/refresh the visual report artifact from this session's findings. |
| `/hass:compound` | Capture a confirmed insight as a searchable doc (routine, quirk, data-quality issue). |
| `/hass:recall` | "Did we already analyze this?" — search past insights before re-analyzing. |

## Routing hints

- Question contains "why did..." → `/hass:investigate`
- "related / correlated / linked / depends on" → `/hass:correlate`
- "what happens when / before / after" → `/hass:when`
- "unavailable / battery / not responding" → `/hass:health`
- "remove / delete / clean up / it's dead / stop the log spam / dismiss this
  repair / fix it" → `/hass:fix` (the agent does it, one approval per action)
- Wants HA to *behave* differently going forward (new rule, helper, alert) →
  `/hass:automate`
- Long multi-area campaign → run `/hass:map` first, then `/hass:correlate` per
  area; capture keepers with `/hass:compound`.
- "what did you change / what was done to my instance / when did that happen"
  → no command needed: read the session ledger,
  `.claude/hass-analysis/audit/<date>-<session>.jsonl` (HA-A17), newest file
  for the current session. It holds every write, approval, refusal and cache
  update with timestamps and outcomes — quote it rather than recalling the
  conversation, and include the failures and the blocked attempts.

## Iron Laws (digest — full text in docs/iron-laws.md)

Nothing changes without a per-action yes — `/hass:automate` authors,
`/hass:fix` remediates, and approvals never escalate between writes,
removals and irreversible actions. Analysis commands mutate nothing.
Compute, never eyeball. Correlation ≠ causation. Data-quality gate first.
Never leak the MCP secret. Every change that does happen is in the session
ledger under `.claude/hass-analysis/audit/`, written by hooks rather than by
the agent that acted.
