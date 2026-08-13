---
name: hass:recall
description: Search past insights, routines, and dead ends before re-analyzing — "did we already look at this?". Use at the start of any analysis touching previously-studied entities or questions.
effort: medium
argument-hint: "<question about past analyses>"
---

# Recall

Cheapest evidence first; stop as soon as the question is answered.

## Layers (in order)

1. **Insights** — grep `.claude/hass-analysis/insights/` frontmatter
   (`entities:`, `areas:`, `title:`, `category:`, `label:`) for the entities/
   areas/terms in `$ARGUMENTS`; read matching docs. `status: invalidated`
   docs answer "yes we tried, it didn't hold — here's why".
2. **Semantics** — `cache/semantics.json` patterns: is this already a labeled
   routine?
3. **Scratchpad** — the **Dead ends** and **Open hypotheses** sections.
4. **Reports** — `reports/*/` results JSONs for the entities (a pair may have
   been computed but never promoted to an insight; check its q there).

## Answer format

- **Found**: the insight (title, verdict, effect, date, label), its current
  status, and whether the data window has grown enough since `date:` to make
  a re-run informative.
- **Found-negative**: the dead end and why it failed — recommend against
  repeating unless something changed (more data, new sensor, wider window).
- **Not found**: say so, then offer the run — this is a decision, not a
  recommendation (HA-A18).

## Close with the menu (HA-A18)

Recall always ends in a fork: run something, or stop. Ask it with
`AskUserQuestion` (single-select — these are exclusive routes), options built
from what the search returned:

- **Found, still valid** → *"Use the existing insight"* (nothing to run) vs
  *"Re-run anyway"* — offer the re-run ONLY when the data window has grown
  enough since `date:` to change the answer, and say by how much. Re-running
  an insight nothing has changed for is the waste this command exists to
  prevent.
- **Found-negative** → *"Re-run with the changed condition"* named
  explicitly (more data / new sensor / wider window) vs *"Leave it"*. Never
  offer a bare repeat of a known dead end.
- **Not found** → the command that would capture it, with its concrete
  arguments filled in (`/hass:correlate <area>`, `/hass:when <event>`), so
  picking it is one click rather than a re-typed question.
