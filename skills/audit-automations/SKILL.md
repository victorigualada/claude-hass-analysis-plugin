---
name: hass:audit-automations
description: Audit existing automations — never-triggered, impossible conditions, redundant, conflicting, device_id usage, wrong mode. Read-only; fixes route through /hass:automate. Use for "why doesn't this automation work" or periodic cleanups.
effort: high
argument-hint: "[automation id | all]"
---

# Automation Audit

Read-only sweep of the instance's existing automations against the AUT law
body. Findings, not fixes — every fix is a proposal for `/hass:automate`
(HA-A14: modifications need a shown diff and approval).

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
4. Offer per finding: hand off to `/hass:automate` (drafts the corrected
   YAML, shows the diff, approval flow), or `/hass:compound` for quirks worth
   remembering. Deletions are always the user's, in the HA UI (HA-A1).
