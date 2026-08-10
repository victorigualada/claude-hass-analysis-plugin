---
name: hass:report
description: Build or refresh the session's visual report artifact from accumulated findings, insights, and charts — consistent template, real computed charts, routine-framed narrative. Use to consolidate a session or re-publish after new findings.
effort: medium
argument-hint: "[dataset-id | session]"
---

# Visual Report

The consolidated, shareable output of analysis work. `hass:correlate` /
`hass:when` publish incrementally; this command rebuilds/aggregates —
"session" (default) collates everything recent, a dataset id scopes to one
analysis.

## Workflow

1. Collect: results JSONs under `reports/` (scoped per `$ARGUMENTS`),
   verified findings + verdicts from this session, labels/routines from
   `cache/semantics.json`, quality gate outputs, insight docs touched today,
   and — when the session changed anything — the ledger rows from
   `.claude/hass-analysis/audit/` (HA-A17), which become a "Changes made"
   section: timestamp, action, target, outcome. Read them; do not reconstruct
   the list from the conversation.
2. Spawn **`report-generator`** with all of it plus the report file path
   (`.claude/hass-analysis/reports/session-report.html` — stable, so the
   artifact URL survives updates). It assembles the template + chart
   snippets; unlabeled findings get an explicit "label me" invitation;
   ready-to-paste dashboard-card YAML for labeled routines goes in an
   appendix — and the agent can install it directly through the surgical
   dashboard flow in `/hass:fix` (backup → patch that card only → diff →
   approval → readback).
3. Publish with the Artifact tool: same file path on every update (same URL),
   stable favicon (📊), title from the analysis scope. The artifact starts
   private — sharing is the user's call.
4. Reply with the artifact link and a 3-line text summary (findings count by
   verdict, the headline finding, what's still unlabeled).
5. Offer the action menu: `/hass:fix` for the report's actionable defects,
   `/hass:automate` for its automatable routines.

Never in the report: the MCP URL, coordinates, raw series dumps. Always in
the report: the method callout, per-finding stat tiles, and the "Limits of
this reading" footer (HA-A3/A4 made visible).
