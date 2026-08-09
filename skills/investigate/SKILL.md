---
name: hass:investigate
description: Root-cause a concrete occurrence — "why did the heating turn on at 3am?" Correlates logbook, automation traces, and history windows into a causal chain with timestamps. Use for why-did questions about the instance.
effort: high
argument-hint: "\"why did X happen\" [--when <time or range>]"
---

# Occurrence Investigation

Not statistics — forensics. One concrete event, one causal chain, timestamps
throughout. Read the evidence literally and check the obvious first.

## Step 1 — Locate the occurrence

Resolve the entity from the question (topology + `ha_search`; ask if
ambiguous). Find the exact state change in `ha_get_logs`
(`source="logbook"`, `entity_id=`, `hours_back` from `--when`, else 24h).
Anchor timestamp = the change itself.

## Step 2 — The obvious first

The logbook entry's context fields decide the first fork:

- **`context_user_id` present** → a person did it (UI/app). Name the user.
  Done unless the question is "why did THEY".
- **Context points at an automation/script** → that automation is the
  proximate cause; go to step 3.
- **No context** → integration/device-initiated (physical switch, schedule
  inside the device, cloud push); go to step 4.

## Step 3 — Automation chain

`ha_get_automation_traces` for the implicated automation around the anchor:
which trigger fired (`trigger.id`), which conditions passed, what ran.
Recurse: if the trigger was another entity's change, that change is the new
anchor (logbook again). Build the chain backwards until a human, a schedule,
or an external event.

## Step 4 — Environmental window

Spawn **`data-fetcher`** for a tight window (anchor ±30–60 min) over the
entity's area + related domains. Read the states directly from the timeline
(no statistics needed for one occurrence). When the occurrence repeats,
optionally run `event_window.py` anchored on it — repeated occurrences
upgrade the investigation to `/hass:when` territory; say so.

## Step 5 — Report the chain

```
03:02:11 sensor.hallway_motion on           (no user context)
03:02:14 automation.night_light triggered   (trigger id: motion)
03:02:14 light.hallway on                   ← the occurrence
Root cause: motion trigger; motion sensor fired with nobody home
→ candidate: pet / sensor fault (12 solo fires this week, see health)
```

Every link cites its evidence (logbook line, trace, series point). Unknowns
stay unknowns — "no recorded cause" is a valid, honest terminus (and often
means a device-local action the recorder cannot see).

Close by offering: `/hass:health` (if a sensor looks faulty),
`/hass:when` (if the occurrence repeats), `/hass:compound` (quirk worth
remembering), `/hass:automate --type alert` (guardian for recurrences).
