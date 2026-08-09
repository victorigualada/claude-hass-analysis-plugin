# Actions, mode & restart resilience (AUT-11..24) — worked examples

## AUT-11 — target/data discipline

```yaml
actions:
  - action: light.turn_on            # action:, not service: (AUT-5)
    target:
      entity_id: light.living_room   # entities under target:, never in data:
    data:
      brightness_pct: 40
      color_temp_kelvin: 2700        # never color_temp mireds (AUT-6)
```

`area_id:`/`label_id:` under `target:` are the sanctioned group forms —
`device_id:` never.

## AUT-12/13/14 — waits

```yaml
- wait_for_trigger:
    - trigger: state
      entity_id: binary_sensor.door
      to: "off"
      not_from: ["unknown", "unavailable"]
  timeout: "00:05:00"                # ALWAYS (AUT-12)
  continue_on_timeout: true          # explicit decision, then branch:
- if: "{{ not wait.completed }}"
  then:
    - action: notify.mobile_app
      data:
        message: "Door still open after 5 min"
```

Semantics (AUT-14): `wait_for_trigger` waits for a CHANGE — if the state is
already `off` it blocks until the NEXT transition. `wait_template` returns
immediately when already true. Choose by meaning. `now()` inside a
`wait_template` NEVER re-evaluates (AUT-13) — time-based waits are a
`wait_for_trigger` with a `time` trigger.

## AUT-15 — response variables

```yaml
- action: weather.get_forecasts
  target:
    entity_id: weather.home
  data:
    type: daily
  response_variable: forecast
```

## AUT-18/19/20 — mode by retrigger shape

| Shape | mode | Why |
|---|---|---|
| Motion light with in-action delay/wait for "off after N min" | `restart` | `single` DROPS the retrigger — light dies mid-occupancy (the canonical bug; the official motion_light blueprint ships `restart`) |
| Must-complete sequence (notify → wait → lock) | `single` or `queued` | `restart` kills the in-flight run on retrigger |
| Per-event fan-out (one notification per event) | `parallel` + `max:` | independent runs |
| Sequential device commands (covers, IR) | `queued` + `max:` | device can't take concurrent commands |
| Throttle (at most once, drop extras quietly) | `single` + `max_exceeded: silent` | documented idiom |

`queued`/`parallel` ALWAYS set `max:` — the default 10 silently drops runs
(AUT-20).

## AUT-21/22/23 — the restart-durable delay pattern

Everything in-flight dies on HA restart or automation reload: `delay:`,
`wait_*`, and trigger `for:` (which ALSO resets on any momentary
`unavailable` blip — a multi-hour `for:` may never fire). `{{ now() -
x.last_changed }}` has the same flaw: `last_changed` is re-stamped at startup.

Durable form — timer helper + two automations:

```yaml
# helper (via ha_config_set_helper): timer.laundry_reminder, restore: true

# automation 1 — start/restart the timer on the event
actions:
  - action: timer.start
    target: {entity_id: timer.laundry_reminder}
    data: {duration: "01:30:00"}

# automation 2 — act on expiry
triggers:
  - trigger: timer.finished          # purpose-specific form (AUT-5)
    entity_id: timer.laundry_reminder
    id: expired
  - trigger: homeassistant           # reconciliation: a timer expiring while
    event: start                     # HA is DOWN never fires at startup
    id: boot
conditions:
  - condition: or
    conditions:
      - condition: trigger
        id: expired
      - condition: and
        conditions:
          - condition: trigger
            id: boot
          - condition: state
            entity_id: timer.laundry_reminder
            state: idle
          # + a stamped input_datetime elapsed check for true correctness
```

Alternative for "has X been true ≥ N hours": stamp an `input_datetime` on the
genuine transition and gate on
`{{ as_timestamp(now()) - state_attr('input_datetime.x_since', 'timestamp') > 7200 }}`
— the helper restores across restarts and ignores unavailable blips.

## AUT-24 — startup triggers

Never recompute a user-settable helper on `homeassistant: start` — it wipes
the user's manual override every boot. Helpers restore themselves; startup
triggers are for reconciling DERIVED state only.
