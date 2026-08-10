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
ambiguous). Cache staleness is self-correcting here — the logbook read that
follows hits the live instance, so a wrong entity_id fails loudly rather than
producing a plausible answer; no preflight needed. Find the exact state
change in `ha_get_logs`
(`source="logbook"`, `entity_id=`, `hours_back` from `--when`, else 24h).
Anchor timestamp = the change itself.

## Step 2 — The obvious first (actor fork)

The logbook entry's context fields decide the first fork:

- **`context_user_id` present** → a person did it (UI/app/voice-through-HA).
  Name the user. Done unless the question is "why did THEY".
- **Context points at an automation/script** → the proximate cause; go to
  step 3 (and mind `context_parent_id` chains — an automation triggered by
  another automation's output).
- **No context** → something below HA acted. Go to step 2b, THEN step 4.

## Step 2b — Contextless: the hidden-controller sweep

Spawn **`provenance-scout`** on the entity (it loads the `hidden-controllers`
catalogue). The usual suspects for contextless changes, in order:

1. **On-device logic** — ESPHome `on_...`/`interval:`/on-device `climate:`,
   Shelly schedules/detached mode, Tasmota rules. The pack greps the device
   YAML when `sources.json.esphome_config_dir` is set; otherwise it reports
   UNVERIFIED and you say so.
2. **External engine** — Node-RED/AppDaemon/Pyscript flows (presence from
   `sources.json.engines`; flows not MCP-inspectable — name the engine for
   the user to check).
3. **Vendor-cloud schedule** — thermostat/vacuum/heater schedules, Tuya
   scenes, Alexa/Google routines. Signal: rigid clock regularity across past
   occurrences (pull the entity's logbook history of the same change).
4. **Zigbee direct binding** — switch bound straight to the light; check for
   a paired Zigbee remote event <1s before, direct the user to Z2M's Bind tab.
5. **Physical control / power cycling** — wall switch patterns
   (unavailable → on), button on the device.
6. **Integration artifact** — MQTT retained replay or reconnect dump: does
   the timestamp coincide with an HA restart or an unavailability gap?

## Step 3 — Automation chain

`ha_get_automation_traces` for the implicated automation around the anchor:
which trigger fired (`trigger.id`), which conditions passed, what ran.
Recurse: if the trigger was another entity's change, that change is the new
anchor (logbook again). Build the chain backwards until a human, a schedule,
or an external event.

## Step 4 — Environmental window

Spawn **`data-fetcher`** for a tight window (anchor ±30–60 min) over the
entity's area + related domains, then validate on disk before reading
anything into the chain (`validate_dataset.py --dataset <dir> --expect <ids>`,
HA-A16) — on a tight window an entity with zero rows and a "fetched" claim is
easy to mistake for "nothing happened". Read the states directly from the
timeline (no statistics needed for one occurrence). When the occurrence repeats,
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

Close by offering, in this order: **`/hass:fix`** when the root cause is
repairable now — a faulty or flapping sensor, a dead automation, a
misconfigured trigger, an integration replaying retained state, a stale
config entry — the agent performs it under a per-action approval rather than
handing back a click-path; `/hass:health` for a wider sweep if the fault
looks systemic; `/hass:when` if the occurrence repeats; `/hass:compound` for
the quirk; `/hass:automate --type alert` as a guardian for recurrences.
