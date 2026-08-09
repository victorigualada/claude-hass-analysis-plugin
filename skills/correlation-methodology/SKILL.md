---
name: correlation-methodology
description: The statistical doctrine for HA sensor analysis — resampling semantics, method selection by kind pair, FDR, minimum-sample gates, confounders, and effect-size language. Auto-loaded into analysis agents.
user-invocable: false
---

# Correlation Methodology

The doctrine behind `correlate.py` / `event_window.py`. You run the scripts and
interpret; you never compute statistics yourself (Iron Law HA-A2).

## Series semantics (HA-A12)

HA series are **event-based, not sampled**: a state is valid until the next
change. Alignment is forward-fill (state-carry) onto a regular grid — 5 min for
history, the native period (hourly `mean`) for statistics — with the carry
**capped at `--max-carry` (2h default)**. Beyond the cap the value is NaN:
carrying a reading across a recorder gap or a dead sensor fabricates data.
An `unavailable` observation *breaks* the carry. Binary/categorical states are
never interpolated.

Consequence you must interpret correctly: **coverage < 1.0 is normal**. A pair
with coverage [0.95, 0.30] is a claim about the 30% overlap, and you must say
so.

## Method selection by kind pair

| Pair | Method | Effect | Never |
|---|---|---|---|
| numeric × numeric | Pearson AND Spearman on the grid; lagged cross-correlation | `pearson_r` (+ `spearman_r`) | trust Pearson alone when `disagreement: true` (nonlinearity/outliers — lead with Spearman) |
| binary × numeric | point-biserial on the grid | `pb_r` | — |
| binary × binary | windowed event co-occurrence: Jaccard, lift, Fisher exact | `jaccard` + `lift` | **Pearson on state-carried 0/1 series** — autocorrelation inflates it wildly |
| categorical × * | skipped in v1, counted | — | invent an encoding |

Event extraction debounces flapping (5 s default) and never counts
`unavailable → on` as an event (the analysis cousin of automation law AUT-3).

## Multiple comparisons (HA-A5)

Scanning an area tests dozens–hundreds of pairs; at p<0.05, 1 in 20 null pairs
"passes" by luck. The scripts apply **Benjamini–Hochberg FDR across every test
in the run**; you report and rank by `q`, threshold q ≤ 0.05. Never quote a raw
p as if it survived.

## Minimum samples (HA-A11)

n < 30 aligned points (numeric) or < 10 events (event methods) ⇒ the pair is
skipped WITH a reason, and you report the skip counts. "We couldn't test X
(only 6 events in the window — widen it)" is a finding; silence is a lie.

## Lead/lag and causality language

- `best_lag_s` / `median_offset_s` measure temporal precedence. Negative
  offset in event analysis = the responder PRECEDES the anchor.
- Precedence + consistency + plausible mechanism ⇒ at most
  **CAUSALITY-CANDIDATE**. Everything else is "associated with".
- The word "causes" without those three ingredients is an Iron Law violation
  (HA-A4). Reports carry effect + n + lag + confounders on every claim.

## Confounder checklist (run it against EVERY candidate)

1. **Time of day / routine** — do both series just follow the daily cycle?
   Check: does the effect survive within a single time band?
2. **Occupancy** — presence drives half the house. Is a presence/person entity
   correlated with both?
3. **Season / weather** — outdoor temperature and sun elevation are the
   grandparents of most home correlations in long windows.
4. **A shared automation** — the classic common cause: an automation triggering
   both A and B produces a perfect A~B correlation. Cross-check
   `ha_search`/automation configs for rules touching both entities.
5. **Known routines** — `cache/semantics.json` patterns the user already
   labeled: if A and B are members of the same routine, the routine is the
   cause until shown otherwise.
6. **Physical adjacency** — same room ⇒ shared environment; name it.
7. **Derivation** — B computed from A (template/helper, same-device member,
   integration-derived like feels-like): a definition, not a finding. The
   provenance pack detects it; r > 0.97 within one device is derivation
   until shown otherwise.
8. **Hidden controllers** — on-device logic (ESPHome `on_...`/filters),
   external engines (Node-RED/AppDaemon), vendor-cloud schedules
   (Alexa/Google routines, thermostat apps), Zigbee direct bindings. The
   full catalogue and checks live in the `hidden-controllers` skill; no
   verdict without its sweep (HA-A15).
9. **Timing artifacts** — polling cadence quantizes lags (lags below the
   scan interval are unresolvable); MQTT retained replays and reconnect
   dumps cluster fake events at HA restarts; ESPHome throttle/delta filters
   reshape event density. Say which of these applies before trusting a lag.

## Data-quality gate (HA-A3)

`data_quality.py` runs FIRST. `gate.ok: false` ⇒ do not compute correlations
as-is; report the blockers. F-graded series are excluded; B/C grades become
explicit caveats in findings.

## Effect-size language

| effect | numeric r | wording |
|---|---|---|
| weak | 0.1–0.3 | "weakly associated" |
| moderate | 0.3–0.6 | "moderately associated" |
| strong | > 0.6 | "strongly associated" |

For lift: state it plainly ("motion is 14× more likely within 10 min of the
door opening than at baseline"). Always with n and q.
