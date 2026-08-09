# Triggers & conditions (AUT-1..10) — worked examples

## AUT-1/2/3 — the canonical safe state trigger

```yaml
triggers:
  - trigger: state
    entity_id: binary_sensor.front_door        # entity_id, NEVER device_id
    to: "on"                                   # pin intent (AUT-2)
    not_from: ["unknown", "unavailable"]       # unavailable-guard (AUT-3)
    id: door_open                              # readable id (AUT-4)
```

Why each line: without `to:` the trigger also fires on attribute-only changes
(`last_seen` spam); without `not_from:` every integration reload produces a
fake `unavailable → on` event; `device_id` dies when the device is re-paired.

Numeric variant — the guard moves to a condition (numeric_state has no
`not_from`):

```yaml
triggers:
  - trigger: numeric_state
    entity_id: sensor.washer_power
    below: 5
    for: "00:02:00"
conditions:
  - condition: template
    value_template: "{{ trigger.from_state.state not in ['unknown', 'unavailable'] }}"
```

(That template condition is the ONE sanctioned template here — no native
construct expresses it.)

## AUT-1 allowlist — entity-less remotes

```yaml
triggers:
  - trigger: event
    event_type: zha_event
    event_data:
      device_ieee: "00:15:8d:00:02:ab:cd:ef"   # persistent across re-pairing
      command: "single"
```

Never `device_id` even here — `device_ieee` survives re-adds.

## AUT-4 — multi-trigger branching

```yaml
triggers:
  - trigger: state
    entity_id: binary_sensor.front_door
    to: "on"
    not_from: ["unknown", "unavailable"]
    id: opened
  - trigger: state
    entity_id: binary_sensor.front_door
    to: "off"
    not_from: ["unknown", "unavailable"]
    id: closed
actions:
  - choose:
      - conditions: [{condition: trigger, id: opened}]
        sequence: [...]
      - conditions: [{condition: trigger, id: closed}]
        sequence: [...]
    default:                                    # unhandled-id fallthrough is silent
      - stop: "unexpected trigger id"
```

## AUT-8 — native over Jinja (substitution table)

| Never | Always |
|---|---|
| `{{ states('sensor.t') \| float(0) > 21 }}` | `condition: numeric_state`, `above: 21` |
| `{{ is_state('light.x', 'on') }}` | `condition: state` |
| `{{ now().hour >= 22 }}` | `condition: time`, `after: "22:00:00"` |
| `{{ is_state('sun.sun', 'below_horizon') }}` | `condition: sun`, `after: sunset` |
| `is_state(a) and is_state(b)` in one template | `condition: and` with two native subs |

## AUT-9 — time windows

```yaml
# NIGHT window (22:00–07:00) — ONE condition spans midnight natively:
- condition: time
  after: "22:00:00"
  before: "07:00:00"
```

Traps: `before: "21:00"` ALONE is true from midnight (a one-sided window
anchors at 00:00). Two separate AND'ed sun conditions "after sunset" +
"before sunrise" are NEVER true on the same calendar day — darkness is
`condition: or` of the two, or the single cross-midnight time condition, or a
sun-elevation check (`{{ state_attr('sun.sun', 'elevation') < -6 }}`) where
precision matters.

`after` is inclusive, `before` exclusive — paired automations sharing a
boundary must use one of each or they gap/overlap.

## AUT-10 — explicit wrappers

Generated conditions always state the logic:

```yaml
conditions:
  - condition: and
    conditions:
      - condition: state
        entity_id: binary_sensor.routine_going_to_bed
        state: "on"
      - condition: time
        after: "21:00:00"
        before: "02:00:00"
```
