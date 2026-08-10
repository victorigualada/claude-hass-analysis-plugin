---
name: hass:audit-automations
description: Audit existing automations — never-triggered, impossible conditions, redundant, conflicting, device_id usage, wrong mode. Findings are actionable: patches, disables and removals run through /hass:fix. Use for "why doesn't this automation work" or periodic cleanups.
effort: high
argument-hint: "[automation id | all]"
---

# Automation Audit

Sweep of the instance's existing automations against the AUT law body. The
sweep reads; the findings are actionable — `/hass:fix` patches, disables or
removes them (HA-A14: a modification shows a full diff first, a removal takes
its own per-target approval).

## Workflow

1. Spawn **`automation-auditor`** with the scope (`$ARGUMENTS` or all). It
   fetches configs + traces and returns graded findings.
2. Present findings grouped by check, each with the affected automation,
   evidence, and the proposed fix:

   | Check | Evidence source |
   |---|---|
   | **Never triggered** | no traces + no logbook entries over the trace/retention window — dead rule or impossible trigger |
   | **Impossible conditions** | references to nonexistent/permanently-unavailable entities (cross-check topology + unavailable roster); contradictory numeric bounds; one-sided time windows that anchor at midnight (AUT-9) |
   | **Unavailable-trap triggers** | numeric_state/state triggers without guards (AUT-3) — false fires on every restart |
   | **Mode traps** | delay/wait + re-firable trigger + `mode: single` (AUT-19); missing `max:` on queued/parallel (AUT-20) |
   | **Restart-fragile** | long `for:`/`delay:`/`wait` (AUT-21) |
   | **device_id usage** | AUT-1 — will break on re-pairing |
   | **Legacy/removed keys** | AUT-5/6 version table |
   | **Redundant** | same trigger+action shape across automations — blueprint candidates (AUT-40) |
   | **Conflicting** | opposing service calls on the same entity with overlapping triggers/windows |

3. For never-triggered rules, distinguish honestly: "condition impossible"
   (provable) vs "situation never occurred" (absence of evidence) — check
   trace retention before claiming death.
4. Offer per finding (AskUserQuestion, multiSelect): **fix now** →
   `/hass:fix` — a surgical patch of the offending key with a diff
   (`device_id` → `entity_id`, missing unavailable-guard, wrong `mode`, dead
   entity reference are all API-patchable), a disable, or a removal for a
   rule proven impossible; **redesign** → `/hass:automate` when the rule
   needs rewriting from an insight; **remember** → `/hass:compound`. Never
   answer a fixable finding with a click-path.
