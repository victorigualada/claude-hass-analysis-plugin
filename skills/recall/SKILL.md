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
- **Not found**: say so and recommend the right command (`/hass:correlate` /
  `/hass:when`), so the result gets captured this time.
