---
name: hass:when
description: Event-anchored analysis — what changes before and after a concrete event ("when the front door opens"). Lead/lag direction makes it the causality-candidate tool. Use for "what happens when/before/after X" questions.
effort: high
argument-hint: "\"<event phrase>\" [--before 30m] [--after 30m] [--days 14]"
---

# Event-Anchored Analysis

`$ARGUMENTS` describes an event in plain language. Pipeline: **resolve anchor →
fetch → gate → event_window.py → verify → elicit → report → actions.** The
lead/lag histogram is what elevates findings toward causality: a responder that
consistently PRECEDES the anchor is a candidate cause; one that follows is a
candidate effect (HA-A4 still applies — candidate, never "proof").

## Step 1 — Resolve the anchor

Parse the phrase → entity + state onset. Use `cache/topology.json`
(preflight it — freshness table in `docs/data-contract.md`) + `ha_search`
(e.g. "front door opens" → `binary_sensor.front_door` → `on`).
v1 anchors must be binary entities. If several entities match, ask the user
(AskUserQuestion) — a wrong anchor invalidates the whole run.

## Step 2 — Candidate responders

Default: all analyzable entities in the anchor's area + physically adjacent
areas (same floor) + whole-house presence/person entities. The user can widen
("whole house") or narrow.

## Step 3 — Fetch + gate

Spawn **`data-fetcher`** (history source — event analysis needs raw
timestamps; `--days` default 14, clamped to retention with a notice). Validate
its output on disk before going further (HA-A16):
`uv run ${CLAUDE_PLUGIN_ROOT}/scripts/validate_dataset.py --dataset <dir>
--expect <anchor + responders>` — exit 0, or resume the same agent with the
gaps it names. A missing anchor series is fatal; missing responders silently
shrink the analysis.

Then **`data-quality-auditor`**; stop on `gate.ok: false`, and read the
verdict against the `population` it reports.

## Step 4 — Compute

Spawn **`correlation-analyst`** to run:

```
uv run scripts/event_window.py --dataset <dir> --anchor <entity> \
  --anchor-state <state> --before <b> --after <a> --window 10min
```

Exit 3 (`insufficient_anchor_events`) ⇒ report the count honestly and offer a
wider `--days` refetch; do NOT silently lower `--min-events` (HA-A11 — only
the user may consciously lower it).

## Step 5 — Interpret direction

From the analyst's summary, split significant responders (q ≤ 0.05) into:
- **Leads** (median_offset < 0): candidate CAUSES or precursors of the anchor.
- **Lags** (median_offset > 0): candidate EFFECTS.
- **Numeric deltas**: environment shifts after the event (mean_delta,
  Cohen's d).

## Step 6 — Provenance, verify, elicit, report, act

Same as `/hass:correlate` steps 5–9, with event-specific emphasis:

- **`provenance-scout`** on the anchor AND top responders, passing the anchor
  event timestamps (from the results file). The anchor's own actor mix is
  decisive: door opened by an automation is a different question than door
  opened by a person. Anchor-time dispersion < ~2 min across days =
  schedule-shaped ⇒ the "precedence" is a clock, not a cause.
- **`hypothesis-verifier`** with the packs (extra scrutiny on lead/lag: a
  shared automation or Zigbee binding can fake precedence; an ESPHome
  `on_...` handler produces machine-fast contextless reactions — sub-second
  offsets on an esphome-platform responder are on-device logic candidates,
  check the device YAML via the pack).
- Context elicitation with time-of-day framing ("motion in the hall precedes
  the front door opening by ~3 min, mornings only — leaving-home routine?"),
  `semantics.json` + insights persistence, report artifact via
  **`report-generator`** (the lead/lag chart — `render_charts.py --chart
  leadlag` — is the centerpiece), and the action menu: `/hass:automate` for
  automation/helper/alert, `/hass:fix` when the lead/lag exposed a defect (an
  ESPHome handler fighting an HA rule, a duplicated template sensor, a
  polling-quantized sensor worth reconfiguring).
