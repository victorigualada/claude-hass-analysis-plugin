---
name: compound-docs
description: Schema and conventions for hass-analysis insight documents — searchable records of confirmed findings, routines, quirks, and data-quality issues. Auto-loaded where insights are written or searched.
user-invocable: false
---

# Insight Document Schema

Insight docs live in `.claude/hass-analysis/insights/`, one file per insight,
named `<category>--<slug>.md`. They are the searchable memory `/hass:recall`
greps — frontmatter first, prose second.

## Frontmatter

```yaml
---
category: correlation-finding | causality-candidate | routine |
          data-quality-issue | automation-pattern | instance-quirk
title: Bathroom humidity tracks shower use (lift 9.4)
entities: [sensor.bathroom_humidity, sensor.water_heater_power]
areas: [bathroom]
time_band: "07:00-09:00"          # when the pattern lives, if applicable
dataset: 20260810-0930_bathroom_14d
effect: "lift 9.4, n=41 events, q=0.002, responder lags anchor ~4min"
verdict: CONFIRMED-ASSOCIATION     # or CAUSALITY-CANDIDATE / n-a
label: "morning shower"            # the user's words, verbatim
date: 2026-08-10
status: active                     # active | superseded | invalidated
---
```

## Body sections

- **Finding** — one paragraph, plain language, numbers included.
- **Evidence** — dataset id, script, key stats; how the verifier tested it
  (which confounders were attacked and survived).
- **Context (user)** — what the user said it means, verbatim-ish.
- **Uses** — automations/helpers created from it (entity ids), reports citing
  it.
- **Limits** — window, seasonality, coverage caveats (from HA-A4/A3).

## Rules

- Routines mirrored into `cache/semantics.json` get `category: routine` here;
  the json is for machines (verifier, scripts), the doc is for humans and
  recall.
- An insight contradicted by later data is NOT deleted: `status: invalidated`
  plus a line on what invalidated it — negative knowledge prevents re-runs.
- One insight per file; cross-reference by filename.
